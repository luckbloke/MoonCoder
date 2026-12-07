// The agent loop: talk to the provider, execute tool calls, iterate.

let system_prompt : String =
  #|你是 mooncoder，一个运行在用户 Windows 机器上的编码 agent。
  #|环境事实：操作系统是 Windows，shell 是 cmd.exe（用 dir 而非 ls/pwd，路径用反斜杠）；输出编码已自动处理。
  #|你可以调用工具读取、写入文件，列目录，检查路径和执行命令。谨慎执行破坏性命令；回答使用用户的语言。
  #|优先用工具获取事实而不是猜测；如果某个命令失败，换用 Windows 语法重试，不要反复尝试 Unix 命令。

/// Offline smoke test of the tool layer (no API key required).
pub fn selftest() -> Unit {
  let key_state = match env_get("DEEPSEEK_API_KEY") {
    Some(_) => "<set>"
    None => "<unset>"
  }
  println("[selftest] env_get(DEEPSEEK_API_KEY) = " + key_state)
  println("[selftest] path_exists(moon.mod) = " + (if js_path_exists("moon.mod") { "true" } else { "false" }))
  println("[selftest] read_file(moon.mod) 前 80 字符:")
  println("  " + js_read_file("moon.mod").replace(old="\n", new=" | ").substring(start=0, end=80))
  println("[selftest] list_dir(.) 前 3 行:")
  let listing = js_list_dir(".")
  let mut n = 0
  for line in listing.split("\n") {
    if n >= 3 {
      break
    }
    println("  " + line.to_owned())
    n = n + 1
  }
  println("[selftest] run_command(echo hello): " + js_run_command("echo hello").trim().to_owned())
  let ok = execute_tool(ToolCall::make("t1", "path_exists", "{\"path\":\"moon.mod\"}"))
  println("[selftest] execute_tool(path_exists moon.mod) = " + ok)
  println("[selftest] 全部通过")
}

/// One request → possibly several tool rounds → final answer (async native HTTP,
/// streaming with incremental output).
pub async fn run_once_async(cfg : Config, user_input : String) -> Result[String, String] {
  let messages = [Msg::System(system_prompt), Msg::User(user_input)]
  agent_loop_native(cfg, messages)
}

/// Streaming variant: content deltas are printed as they arrive.
pub async fn run_once_stream(cfg : Config, user_input : String) -> Result[String, String] {
  let messages = [Msg::System(system_prompt), Msg::User(user_input)]
  agent_loop_stream(cfg, messages)
}

/// One request → final answer (sync curl transport; used by the gpui loop).
pub fn run_once_sync(cfg : Config, user_input : String) -> Result[String, String] {
  let messages = [Msg::System(system_prompt), Msg::User(user_input)]
  agent_loop_sync(cfg, messages)
}

/// Streaming single-turn with callbacks, for GUI callers: `on_delta` fires for
/// each content fragment as it arrives; `on_tool` / `on_tool_result` fire per
/// tool round (pass `_ => ()` to silence); `on_done` fires exactly once at the
/// end with the final reply or an error. Safe to call from any async task.
pub async fn run_once_stream_with_callback(
  cfg : Config,
  prompt : String,
  on_delta~ : (String) -> Unit,
  on_reasoning~ : (String) -> Unit = _ => (),
  on_tool~ : (String, String) -> Unit = default_on_tool,
  on_tool_result~ : (String) -> Unit = default_on_tool_result,
  on_done~ : (Result[String, String]) -> Unit,
  confirm~ : async (String, String) -> Bool = async fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
) -> Unit {
  log_append("=== 提交: model=\{cfg.model} prompt \{prompt.length()} 字符 ===")
  let messages : Array[Msg] = [Msg::System(system_prompt), Msg::User(prompt)]
  let working : Array[Msg] = messages.copy()
  let mut round = 0
  let mut result : Result[String, String] = Err("达到最大工具轮次仍未得到最终回答")
  let mut finished = false
  while !finished && round < 16 {
    round = round + 1
    log_append("round \{round} 开始 (working=\{working.length()} 条消息)")
    let resp_text = try native_http_post_stream(cfg, encode_request(cfg, working), on_delta~, on_reasoning~) catch {
      e => {
        // 网络类瞬时故障（如 DNS "No such host is known"）自动重试一次
        log_append("round \{round} 网络错误(首次): \{e}")
        @async.sleep(1000)
        try native_http_post_stream(cfg, encode_request(cfg, working), on_delta~, on_reasoning~) catch {
          e2 => {
            log_append("round \{round} 网络错误(重试仍失败): \{e2}")
            result = Err("网络错误: \{e2}")
            finished = true
            ""
          }
        }
      }
    }
    log_append("round \{round} 响应字节=\{resp_text.length()}")
    if !finished {
      let step = try agent_step_async(
        cfg,
        working,
        resp_text,
        on_tool~,
        on_tool_result~,
        confirm~,
        dangerous~,
      ) catch {
        e => {
          log_append("round \{round} 工具执行异常: \{e}")
          Err("工具执行错误: \{e}")
        }
      }
      match step {
        Err(e) => {
          log_append("round \{round} agent_step 错误: \{e}")
          result = Err(e)
          finished = true
        }
        Ok(Final(reply)) => {
          log_append("round \{round} 最终回答 (\{reply.length()} 字符)")
          result = Ok(reply)
          finished = true
        }
        Ok(Continue) => log_append("round \{round} 工具轮完成，继续")
      }
    }
  }
  let done_desc = match result {
    Ok(r) => "成功(\{r.length()} 字符)"
    Err(e) => "失败: \{e}"
  }
  log_append("=== on_done: \{done_desc} ===")
  on_done(result)
}

/// Async variant of agent_step: tools run without blocking the event loop,
/// and the assistant turn is echoed back with its tool_calls (as required by
/// OpenAI-compatible providers for follow-up tool results).
async fn agent_step_async(
  cfg : Config,
  working : Array[Msg],
  resp_text : String,
  on_tool~ : (String, String) -> Unit = default_on_tool,
  on_tool_result~ : (String) -> Unit = default_on_tool_result,
  confirm~ : async (String, String) -> Bool = async fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
) -> Result[StepResult, String] raise {
  let parsed = parse_json_or(resp_text)
  match err_message(parsed) {
    Some(msg) => return Err("API 错误: " + msg)
    None => ()
  }
  let choice = first_choice_message(parsed)
  let content = choice_string(choice, "content")
  let tool_calls = choice_tool_calls(choice)
  if tool_calls.length() == 0 {
    return Ok(Final(content))
  }
  working.push(Msg::AssistantTools(content, tool_calls))
  for tc in tool_calls {
    on_tool(tc.name, tc.arguments)
    log_append("工具执行中: \{tc.name}")
    let result = execute_tool_async(tc, confirm~, dangerous~)
    log_append("工具结果: \{tc.name} (\{result.length()} 字符)")
    on_tool_result(result)
    working.push(Msg::ToolResult(tc.id, tc.name, result))
  }
  Ok(Continue)
}

/// Interactive REPL (async native HTTP).
pub async fn run_repl_async(cfg : Config) -> Unit {
  println("mooncoder v0.1.0 (MoonBit 重写的 DeepSeek Harness)")
  println("输入消息与 agent 对话，/exit 退出。")
  let history : Array[Msg] = [Msg::System(system_prompt)]
  let mut empty_reads = 0
  while true {
    println("\n你> ")
    let line = read_line_trim()
    if line == "" {
      // EOF (stdin closed) or blank line: exit after two consecutive empties
      empty_reads = empty_reads + 1
      if empty_reads >= 2 {
        println("(stdin 已关闭，退出)")
        return
      }
      continue
    }
    empty_reads = 0
    if line == "/exit" || line == "/quit" {
      println("再见。")
      return
    }
    history.push(Msg::User(line))
    match agent_loop_stream(cfg, history) {
      Ok(_reply) => {
        // content was already printed live by the streaming deltas
        history.push(Msg::Assistant(""))
        println("")
      }
      Err(e) => println("\n[错误] " + e)
    }
  }
}

/// Result of processing one provider response.
enum StepResult {
  /// tool calls executed; continue the loop
  Continue
  Final(String)
}

/// Parse one provider response, execute tool calls, update `working`.
/// Returns `Final(reply)` when no tool calls were issued.
fn agent_step(
  cfg : Config,
  working : Array[Msg],
  resp_text : String,
  on_tool~ : (String, String) -> Unit = default_on_tool,
  on_tool_result~ : (String) -> Unit = default_on_tool_result,
) -> Result[StepResult, String] {
  let parsed = parse_json_or(resp_text)
  match err_message(parsed) {
    Some(msg) => return Err("API 错误: " + msg)
    None => ()
  }
  let choice = first_choice_message(parsed)
  let content = choice_string(choice, "content")
  let tool_calls = choice_tool_calls(choice)
  if tool_calls.length() == 0 {
    return Ok(Final(content))
  }
  working.push(Msg::Assistant(content))
  for tc in tool_calls {
    on_tool(tc.name, tc.arguments)
    let result = execute_tool(tc)
    on_tool_result(result)
    working.push(Msg::ToolResult(tc.id, tc.name, result))
  }
  Ok(Continue)
}

/// Default console notifier for tool activity.
fn default_on_tool(name : String, args : String) -> Unit {
  println("[工具] " + name + " " + args)
}

fn default_on_tool_result(result : String) -> Unit {
  let shown : String =
    if result.length() > 2000 {
      substr_by_code(result, 0, 2000) + "\n...(截断)"
    } else {
      result
    }
  let preview : String =
    if shown.length() > 300 {
      substr_by_code(shown, 0, 300)
    } else {
      shown
    }
  println("[结果] " + preview.replace(old="\n", new=" "))
}

async fn agent_loop_native(
  cfg : Config,
  messages : Array[Msg],
) -> Result[String, String] {
  let working : Array[Msg] = messages.copy()
  let mut round = 0
  let max_rounds = 16
  while round < max_rounds {
    round = round + 1
    let resp_text = try native_http_post(cfg, encode_request(cfg, working)) catch {
      e => {
        // 网络类瞬时故障自动重试一次（间隔 1s）
        @async.sleep(1000)
        try native_http_post(cfg, encode_request(cfg, working)) catch {
          e2 => return Err("网络错误: \{e2}")
        }
      }
    }
    match agent_step(cfg, working, resp_text) {
      Err(e) => return Err(e)
      Ok(Final(reply)) => return Ok(reply)
      Ok(Continue) => ()
    }
  }
  Err("达到最大工具轮次仍未得到最终回答")
}

/// Streaming loop: content deltas print live; tool rounds print as usual.
async fn agent_loop_stream(
  cfg : Config,
  messages : Array[Msg],
) -> Result[String, String] {
  let working : Array[Msg] = messages.copy()
  let mut round = 0
  let max_rounds = 16
  while round < max_rounds {
    round = round + 1
    let resp_text = try native_http_post_stream(cfg, encode_request(cfg, working), on_delta=fn(s) {
      print_str(s)
    }) catch {
      e => return Err("网络错误: \{e}")
    }
    println("")
    match agent_step(cfg, working, resp_text) {
      Err(e) => return Err(e)
      Ok(Final(reply)) => return Ok(reply)
      Ok(Continue) => ()
    }
  }
  Err("达到最大工具轮次仍未得到最终回答")
}

fn agent_loop_sync(cfg : Config, messages : Array[Msg]) -> Result[String, String] {
  let working : Array[Msg] = messages.copy()
  let mut round = 0
  let max_rounds = 16
  while round < max_rounds {
    round = round + 1
    let resp_text = curl_post(cfg, encode_request(cfg, working))
    match agent_step(cfg, working, resp_text) {
      Err(e) => return Err(e)
      Ok(Final(reply)) => return Ok(reply)
      Ok(Continue) => ()
    }
  }
  Err("达到最大工具轮次仍未得到最终回答")
}

fn encode_request(cfg : Config, messages : Array[Msg]) -> String {
  let cwd = tool_cwd()
  let env_content =
    "运行环境: Windows；shell 为 cmd.exe（请使用 Windows 命令，如 dir 而非 ls/pwd）；当前工作目录: " +
    (if cwd == "" { "（进程默认）" } else { cwd }) +
    "；read_file/write_file/list_dir 基于该目录。"
  "{\"model\":\"" + cfg.model + "\",\"messages\":[" +
  "{\"role\":\"system\",\"content\":" + json_escape(system_prompt) + "}," +
  "{\"role\":\"system\",\"content\":" + json_escape(env_content) + "}," +
  encode_message_items(messages) +
  "],\"tools\":" + encode_tools(builtin_tools()) + "}"
}

/// Encode conversation messages WITHOUT the surrounding brackets (the caller
/// assembles the final array and prepends system entries).
fn encode_message_items(messages : Array[Msg]) -> String {
  let buf = StringBuilder()
  var first = true
  for m in messages {
    if m is Msg::System(_) {
      continue
    }
    if !first {
      buf.write_string(",")
    }
    first = false
    buf.write_string(match m {
      Msg::System(_) => ""
      Msg::User(s) => "{\"role\":\"user\",\"content\":" + json_escape(s) + "}"
      Msg::Assistant(s) => "{\"role\":\"assistant\",\"content\":" + json_escape(s) + "}"
      Msg::AssistantTools(s, calls) => {
        let tb = StringBuilder()
        tb.write_string("{\"role\":\"assistant\",\"content\":" + json_escape(s) + ",\"tool_calls\":[")
        for i2, tc in calls {
          if i2 > 0 {
            tb.write_string(",")
          }
          tb.write_string(
            "{\"id\":" + json_escape(tc.id) +
            ",\"type\":\"function\",\"function\":{\"name\":" + json_escape(tc.name) +
            ",\"arguments\":" + json_escape(tc.arguments) + "}}",
          )
        }
        tb.write_string("]}")
        tb.to_string()
      }
      Msg::ToolResult(id, name, content) =>
        "{\"role\":\"tool\",\"tool_call_id\":" + json_escape(id) +
        ",\"name\":" + json_escape(name) +
        ",\"content\":" + json_escape(content) + "}"
    })
  }
  buf.to_string()
}

// ---- JSON response access helpers ----

fn parse_json_or(s : String) -> @json.Json {
  try @json.parse(s) catch {
    _ => @json.null
  }
}

fn err_message(v : @json.Json) -> Option[String] {
  match v {
    @json.Object(map) =>
      match map.get("error") {
        Some(@json.Object(em)) =>
          match em.get("message") {
            Some(@json.String(s)) => Some(s)
            _ => None
          }
        _ => None
      }
    _ => None
  }
}

fn first_choice_message(v : @json.Json) -> @json.Json {
  match v {
    @json.Object(map) =>
      match map.get("choices") {
        Some(@json.Array(arr)) =>
          if arr.length() > 0 {
            match arr[0] {
              @json.Object(c) =>
                match c.get("message") {
                  Some(m) => m
                  None => @json.null
                }
              _ => @json.null
            }
          } else {
            @json.null
          }
        _ => @json.null
      }
    _ => @json.null
  }
}

fn choice_string(msg : @json.Json, key : String) -> String {
  match msg {
    @json.Object(m) =>
      match m.get(key) {
        Some(@json.String(s)) => s
        _ => ""
      }
    _ => ""
  }
}

fn choice_tool_calls(msg : @json.Json) -> Array[ToolCall] {
  let out : Array[ToolCall] = []
  match msg {
    @json.Object(m) =>
      match m.get("tool_calls") {
        Some(@json.Array(arr)) =>
          for tc in arr {
            match tc {
              @json.Object(o) => {
                let id = strip_wrap_quotes(str_field(o, "id"))
                let fn_obj : Map[String, @json.Json] = match o.get("function") {
                  Some(@json.Object(f)) => f
                  _ => Map([])
                }
                let name = str_field(fn_obj, "name")
                let arguments = str_field(fn_obj, "arguments")
                if name != "" {
                  out.push(ToolCall::make(id, name, arguments))
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  out
}

fn str_field(o : Map[String, @json.Json], key : String) -> String {
  match o.get(key) {
    Some(@json.String(s)) => s
    _ => ""
  }
}

///|
/// Strip wrapping double quotes from a (possibly double-encoded) string.
fn strip_wrap_quotes(s : String) -> String {
  let mut t = s.trim().to_owned()
  while t.length() >= 2 && t.has_prefix("\"") && t.has_suffix("\"") {
    t = t.substring(start=1, end=t.length() - 1).trim().to_owned()
  }
  t
}
