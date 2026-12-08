// Built-in tools for the agent harness.

/// A tool the agent can call.
pub struct Tool {
  /// function name exposed to the model
  name : String
  description : String
  /// JSON-schema string for the `parameters` object
  parameters_schema : String
}

pub fn Tool::make(
  name : String,
  description : String,
  parameters_schema : String,
) -> Tool {
  { name, description, parameters_schema }
}

pub fn builtin_tools() -> Array[Tool] {
  let tools : Array[Tool] = [
    Tool::make(
      "read_file",
      "读取一个文本文件的内容。参数: path (string)",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}",
    ),
    Tool::make(
      "write_file",
      "写入文本文件（整文件覆盖）。参数: path (string), content (string)",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"content\":{\"type\":\"string\"}},\"required\":[\"path\",\"content\"]}",
    ),
    Tool::make(
      "list_dir",
      "列出目录内容。参数: path (string)",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}",
    ),
    Tool::make(
      "path_exists",
      "检查路径是否存在。参数: path (string)",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}",
    ),
    Tool::make(
      "run_command",
      "在工作目录执行 shell 命令并返回输出。参数: command (string)",
      "{\"type\":\"object\",\"properties\":{\"command\":{\"type\":\"string\"}},\"required\":[\"command\"]}",
    ),
  ]
  // 用户插件注入的额外工具（来自 plugin/ 子包发现后的 runtime 注册）
  for d in plugin_tool_defs() {
    tools.push(Tool::make(d.name, d.description, d.parameters_schema))
  }
  tools
}

/// JSON `tools` array sent to the API.
pub fn encode_tools(tools : Array[Tool]) -> String {
  let buf = StringBuilder()
  buf.write_string("[")
  for i, t in tools {
    if i > 0 {
      buf.write_string(",")
    }
    buf.write_string(
      "{\"type\":\"function\",\"function\":{\"name\":" + json_escape(t.name) +
      ",\"description\":" + json_escape(t.description) +
      ",\"parameters\":" + t.parameters_schema + "}}",
    )
  }
  buf.write_string("]")
  buf.to_string()
}

pub struct ToolCall {
  id : String
  name : String
  arguments : String
}

pub fn ToolCall::make(id : String, name : String, arguments : String) -> ToolCall {
  { id, name, arguments }
}

/// Execute a tool call, returning the textual result (sync libc path, CLI).
/// Plugin tools are dispatched first; unknown names fall through to builtins.
pub fn execute_tool(call : ToolCall) -> String {
  match find_plugin_tool(call.name) {
    Some(def) => execute_plugin_tool(def, call.arguments)
    None => execute_builtin_tool(call)
  }
}

///|
fn execute_builtin_tool(call : ToolCall) -> String {
  let args = parse_args(call.arguments)
  match call.name {
    "read_file" =>
      match string_arg(args, "path") {
        Some(p) => read_file_safe(p)
        None => "ERROR: 缺少参数 path"
      }
    "write_file" =>
      match (string_arg(args, "path"), string_arg(args, "content")) {
        (Some(p), Some(c)) => {
          js_write_file(p, c)
          if js_path_exists(p) {
            "OK: 已写入 " + p
          } else {
            "OK: 已创建 " + p
          }
        }
        _ => "ERROR: 缺少参数 path/content"
      }
    "list_dir" =>
      match string_arg(args, "path") {
        Some(p) =>
          if js_path_exists(p) {
            js_list_dir(p)
          } else {
            "ERROR: 目录不存在: " + p
          }
        None => "ERROR: 缺少参数 path"
      }
    "path_exists" =>
      match string_arg(args, "path") {
        Some(p) => if js_path_exists(p) { "true" } else { "false" }
        None => "ERROR: 缺少参数 path"
      }
    "run_command" =>
      match string_arg(args, "command") {
        Some(c) => js_run_command(c)
        None => "ERROR: 缺少参数 command"
      }
    other => "ERROR: 未知工具 " + other
  }
}

fn read_file_safe(path : String) -> String {
  if js_path_exists(path) {
    js_read_file(path)
  } else {
    "ERROR: 文件不存在: " + path
  }
}

///|
/// Async tool execution (desktop path): `run_command` and `list_dir` run via
/// core/async `process` so they never block the UI/event-loop thread; file
/// tools stay on the fast sync FFI. CLI keeps using the sync `execute_tool`.
///
/// Dangerous tools (per `dangerous~`) first ask the caller via `confirm~`
/// (an async closure so a GUI can show a dialog and let the user decide;
/// the async default simply allows everything). Returning false yields a
/// refusal result the model can see and adapt to.
pub async fn execute_tool_async(
  call : ToolCall,
  confirm~ : async (String, String) -> Bool = async fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
) -> String raise {
  let mut is_dangerous = false
  for d in dangerous {
    if call.name == d {
      is_dangerous = true
    }
  }
  if is_dangerous {
    let allowed = confirm(call.name, call.arguments)
    if !allowed {
      log_append("tool \{call.name} 被用户拒绝")
      return "ERROR: 用户拒绝了该操作（权限不足）"
    }
  }
  match find_plugin_tool(call.name) {
    Some(def) => return async_execute_plugin_tool(def, call.arguments)
    None => ()
  }
  let args = parse_args(call.arguments)
  match call.name {
    "run_command" =>
      match string_arg(args, "command") {
        Some(c) => async_run_command(c)
        None => "ERROR: 缺少参数 command"
      }
    "list_dir" =>
      match string_arg(args, "path") {
        Some(p) =>
          if js_path_exists(p) {
            async_list_dir(p)
          } else {
            "ERROR: 目录不存在: " + p
          }
        None => "ERROR: 缺少参数 path"
      }
    // fast local FFI: no blocking syscall of consequence
    _ => execute_tool(call)
  }
}

///|
/// Spawn `cmd /c ...` capturing combined output, honoring tool_cwd, 120s cap.
async fn async_run_command(cmd : String) -> String raise {
  let cwd = tool_cwd()
  let cwdv = if cwd == "" { "." } else { cwd }
  log_append("tool run_command 开始: \{cmd}")
  let outcome = @async.with_timeout_opt(
    120000,
    async fn() {
      try {
    let res = @process.run(
          "cmd",
          ["/c", "chcp 65001 >nul & " + cmd],
          cwd=cwdv[:],
          stdout=@process.ProcessOutput::Collect,
          stderr=@process.ProcessOutput::Collect,
          no_console_window=true,
        )
        let out = decode_console(res.stdout_binary())
        let errb = decode_console(res.stderr_binary())
        let combined = if errb == "" { out } else { out + "\n" + errb }
        combined.trim().to_owned()
      } catch {
        e => "ERROR: 进程执行失败: \{e}"
      }
    },
  )
  match outcome {
    Some(res) => {
      log_append("tool run_command 结束 (\{res.length()} 字符)")
      res
    }
    None => {
      log_append("tool run_command 超时(120s): \{cmd}")
      "ERROR: 命令执行超时（120 秒）"
    }
  }
}

///|
/// Directory listing via async process (dir /b), honoring tool_cwd.
async fn async_list_dir(path : String) -> String raise {
  async_run_command("dir /b \"" + path + "\"")
}

/// Decode console output: strict UTF-8 first, GBK (CP 936) fallback for
/// Chinese-Windows OEM output, then lossy UTF-16 / ASCII salvage.
fn decode_console(b : Bytes) -> String {
  let strict = try @utf8.decode(b.exact_view()) catch {
    _ => ""
  }
  if strict != "" {
    return strict
  }
  let lossy = @utf8.decode_lossy(b.exact_view())
  if lossy != "" && lossy.contains("\u{FFFD}") == false {
    return lossy
  }
  gbk_decode(b)
}

fn gbk_decode(b : Bytes) -> String {
  let src = b.to_fixedarray()
  if src.length() == 0 {
    return ""
  }
  let probe : FixedArray[Byte] = FixedArray::make(2, b'\x00')
  let wlen = c_mb_to_wide(936, 0, src, src.length(), probe, 0)
  if wlen <= 0 {
    return bytes_to_string(b)
  }
  let wide : FixedArray[Byte] = FixedArray::make(wlen * 2, b'\x00')
  let _ = c_mb_to_wide(936, 0, src, src.length(), wide, wlen * 2)
  try @utf16.decode(bytes_from_prefix(wide, wlen * 2).exact_view(), endianness=@utf16.Little) catch {
    _ => bytes_to_string(b)
  }
}

/// Pull one string field out of a JSON object.
fn string_arg(json : @json.Json, key : String) -> Option[String] {
  match json {
    @json.Object(map) =>
      match map.get(key) {
        Some(@json.String(s)) => Some(s)
        _ => None
      }
    _ => None
  }
}

fn parse_args(s : String) -> @json.Json {
  try @json.parse(s) catch {
    _ => @json.Json::object(Map([]))
  }
}
