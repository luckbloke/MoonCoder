// Built-in tools: dispatch, argument parsing and JSON helpers.

///|
fn execute_builtin_tool(
  call : ToolCall,
  cwd : String,
  sandbox_paths~ : Bool = true,
  allowed_tools~ : Array[String] = [],
  dangerous~ : Array[String] = [],
  confirm~ : (String, String) -> Bool = fn(_, _) { true },
  rules~ : Array[PermissionRule] = [],
  policy_rules~ : Array[PermissionRule] = [],
) -> String {
  let args = parse_args(call.arguments)
  match call.name {
    "read_file" =>
      match string_arg(args, "path") {
        Some(p) => {
          let rp = resolve_tool_path_in(p, cwd)
          read_file_lines(rp, int_arg_opt(args, "offset"), int_arg_opt(args, "limit"))
        }
        None => "ERROR: 缺少参数 path"
      }
    "edit" =>
      match (
        string_arg(args, "path"),
        string_arg(args, "old_string"),
        string_arg(args, "new_string"),
      ) {
        (Some(p), Some(old_s), Some(new_s)) => {
          let rp = resolve_tool_path_in(p, cwd)
          if sandbox_paths && !path_within_root(cwd, rp) {
            "ERROR: 拒绝修改工作区之外的路径（工作区 " + cwd + "）: " + rp
          } else {
            edit_file_impl(rp, old_s, new_s, parse_bool_arg(args, "replace_all", false))
          }
        }
        _ =>
          if string_arg(args, "path") is None {
            "ERROR: 缺少参数 path"
          } else if string_arg(args, "old_string") is None {
            "ERROR: 缺少参数 old_string"
          } else {
            "ERROR: 缺少参数 new_string"
          }
      }
    "grep" =>
      match string_arg(args, "pattern") {
        Some(pattern) => {
          let search_path = match string_arg(args, "path") {
            Some(p) => p
            None => "."
          }
          let rp = resolve_tool_path_in(search_path, cwd)
          if sandbox_paths && !path_within_root(cwd, rp) {
            "ERROR: 拒绝搜索工作区之外的路径（工作区 " + cwd + "）: " + rp
          } else {
            let include_glob = match string_arg(args, "include") {
              Some(s) => s
              None => ""
            }
            grep_impl(
              pattern,
              search_path,
              include_glob,
              parse_bool_arg(args, "literal", false),
              parse_bool_arg(args, "case_insensitive", false),
              parse_int_arg(args, "max_results", 100).clamp(min=1, max=1000),
              cwd,
            )
          }
        }
        None => "ERROR: 缺少参数 pattern"
      }
    "glob" =>
      match string_arg(args, "pattern") {
        Some(pattern) => {
          let search_path = match string_arg(args, "path") {
            Some(p) => p
            None => "."
          }
          let rp = resolve_tool_path_in(search_path, cwd)
          if sandbox_paths && !path_within_root(cwd, rp) {
            "ERROR: 拒绝搜索工作区之外的路径（工作区 " + cwd + "）: " + rp
          } else {
            glob_impl(
              pattern,
              search_path,
              parse_int_arg(args, "max_results", 200).clamp(min=1, max=2000),
              cwd,
            )
          }
        }
        None => "ERROR: 缺少参数 pattern"
      }
    "write_file" =>
      match (string_arg(args, "path"), string_arg(args, "content")) {
        (Some(p), Some(c)) => {
          let rp = resolve_tool_path_in(p, cwd)
          if sandbox_paths && !path_within_root(cwd, rp) {
            "ERROR: 拒绝写入工作区之外的路径（工作区 " + cwd + "）: " + rp
          } else {
            // 自动创建父目录：写入新子目录（如 netexplorer/__init__.py）时无需先手动 mkdir。
            let parent = parent_dir(rp)
            if parent != "" && !js_is_dir(parent) {
              ensure_dir(parent)
            }
            let append = match string_arg(args, "mode") {
              Some(m) => ascii_lower(m.trim().to_owned()) == "append"
              None => false
            }
            if append {
              if js_append_file(rp, c) {
                "OK: 已追加 \{c.length()} 字符到 " + rp
              } else {
                "ERROR: 追加写入失败（无法创建或打开文件）: " + rp
              }
            } else {
              // 先判断是否存在再写入：写成功后文件必然存在，事后判断永远为“已写入”。
              let existed = js_path_exists(rp)
              js_write_file(rp, c)
              if !js_path_exists(rp) {
                "ERROR: 写入失败（无法创建或覆盖文件）: " + rp
              } else if existed {
                "OK: 已写入 " + rp
              } else {
                "OK: 已创建 " + rp
              }
            }
          }
        }
        _ =>
          if !is_valid_json_object(call.arguments) {
            // 参数 JSON 不完整：绝大多数是 content 太长，模型单次输出 token 用尽，
            // 参数在流式生成时被截断。给出可执行的分块写入指引，避免模型反复重试。
            "ERROR: write_file 参数 JSON 不完整（通常是 content 太长、被模型单次输出上限截断）。请改用分块写入：先用 write_file 写第一段（每段 2000~3000 字符），后续段落用 write_file 并设置 \"mode\":\"append\" 追加。"
          } else if string_arg(args, "path") is None {
            "ERROR: 缺少参数 path"
          } else {
            "ERROR: 缺少参数 content"
          }
      }
    "list_dir" =>
      match string_arg(args, "path") {
        Some(p) => {
          let rp = resolve_tool_path_in(p, cwd)
          if js_path_exists(rp) {
            js_list_dir(rp)
          } else {
            "ERROR: 目录不存在: " + rp
          }
        }
        None => "ERROR: 缺少参数 path"
      }
    "path_exists" =>
      match string_arg(args, "path") {
        Some(p) => if js_path_exists(resolve_tool_path_in(p, cwd)) { "true" } else { "false" }
        None => "ERROR: 缺少参数 path"
      }
    "run_command" =>
      match string_arg(args, "command") {
        Some(c) => {
          let background = parse_bool_arg(args, "background", false)
          let shell_arg = match string_arg(args, "shell") {
            Some(s) => s
            None => "auto"
          }
          match resolve_shell_kind(shell_arg) {
            Err(msg) => "ERROR: " + msg
            Ok(_) =>
              match parse_timeout_arg(args, if background { 1800000 } else { 120000 }) {
                Ok(ms) =>
                  if background {
                    let jid = start_background_shell(c, cwd, ms, shell=shell_arg)
                    job_started_message(jid, c)
                  } else {
                    log_append("tool run_command 开始: \{c} (timeout=\{ms}ms, shell=\{shell_arg})")
                    let r = exec_shell_sync(c, cwd~, timeout_ms=ms, shell=shell_arg)
                    log_append(
                      "tool run_command 结束 exit=\{r.exit_code} timed_out=\{r.timed_out} duration=\{r.duration_ms}ms",
                    )
                    render_exec_result(r, cwd~)
                  }
                Err(msg) => "ERROR: " + msg
              }
          }
        }
        None => "ERROR: 缺少参数 command"
      }
    "run_script" =>
      match string_arg(args, "path") {
        Some(p) => run_script_sync(p, args, cwd, sandbox_paths~)
        None => "ERROR: 缺少参数 path"
      }
    "job_output" =>
      match string_arg(args, "id") {
        Some(id) => {
          let max_chars = parse_int_arg(args, "max_chars", 8000).clamp(
            min=200,
            max=60000,
          )
          job_output_text(id, max_chars~)
        }
        None => "ERROR: 缺少参数 id"
      }
    "job_wait" =>
      match string_arg(args, "id") {
        Some(id) => {
          let ms = parse_int_arg(args, "timeout_ms", 30000).clamp(
            min=0,
            max=600000,
          )
          job_wait_text_sync(id, timeout_ms=ms)
        }
        None => "ERROR: 缺少参数 id"
      }
    "job_kill" =>
      match string_arg(args, "id") {
        Some(id) => job_kill_text(id)
        None => "ERROR: 缺少参数 id"
      }
    "job_list" => job_list_text()
    "system_environment" =>
      match parse_string_array_arg(args, "search_paths") {
        Ok(paths) => {
          let query = match string_arg(args, "query") {
            Some(q) => q
            None => ""
          }
          system_environment_sync(cwd, query, paths)
        }
        Err(msg) => "ERROR: " + msg
      }
    "web_search" =>
      match parse_string_array_arg(args, "queries") {
        Err(msg) => "ERROR: " + msg
        Ok(queries) => {
          let query = match string_arg(args, "query") {
            Some(q) => q
            None => ""
          }
          let provider = match string_arg(args, "provider") {
            Some(p) => p
            None => ""
          }
          let max_results = parse_int_arg(args, "max_results", 5).clamp(
            min=1,
            max=10,
          )
          web_search_sync(query, queries, max_results, provider)
        }
      }
    "web_fetch" =>
      match string_arg(args, "url") {
        Some(url) => {
          let max_chars = parse_int_arg(args, "max_chars", 4000).clamp(
            min=500,
            max=20000,
          )
          web_fetch_sync(url, max_chars)
        }
        None => "ERROR: 缺少参数 url"
      }
    "code_mode" =>
      execute_code_mode_sync(
        call.arguments,
        cwd,
        sandbox_paths~,
        allowed_tools~,
        dangerous~,
        confirm~,
        rules~,
        policy_rules~,
      )
    other =>
      if is_computer_tool(other) {
        computer_execute_sync(call, cwd)
      } else {
        "ERROR: 未知工具 " + other
      }
  }
}

///|
/// 参数解析：timeout_ms（可选，毫秒，钳制到 1s..30min）。
fn parse_timeout_arg(args : @json.Json, default_ms : Int) -> Result[Int, String] {
  match args {
    @json.Object(map) =>
      match map.get("timeout_ms") {
        None => Ok(default_ms)
        Some(@json.Number(n, ..)) => {
          let ms = n.to_int()
          if ms < 1000 {
            Ok(1000)
          } else if ms > 1800000 {
            Ok(1800000)
          } else {
            Ok(ms)
          }
        }
        _ => Err("参数 timeout_ms 必须是数字（毫秒）")
      }
    _ => Ok(default_ms)
  }
}

///|
/// 参数解析：布尔值（缺省/类型不符返回默认值）。
fn parse_bool_arg(args : @json.Json, key : String, fallback : Bool) -> Bool {
  match args {
    @json.Object(map) =>
      match map.get(key) {
        Some(@json.True) => true
        Some(@json.False) => false
        _ => fallback
      }
    _ => fallback
  }
}

///|
/// 参数解析：整数（缺省/类型不符返回默认值）。
fn parse_int_arg(args : @json.Json, key : String, fallback : Int) -> Int {
  match args {
    @json.Object(map) =>
      match map.get(key) {
        Some(@json.Number(n, ..)) => n.to_int()
        _ => fallback
      }
    _ => fallback
  }
}

///|
/// 参数解析：args（可选字符串数组）。
fn parse_string_array_arg(
  args : @json.Json,
  key : String,
) -> Result[Array[String], String] {
  match args {
    @json.Object(map) =>
      match map.get(key) {
        None => Ok([])
        Some(@json.Array(items)) => {
          let out : Array[String] = []
          let mut ok = true
          for item in items {
            match item {
              @json.String(s) => out.push(s)
              _ => ok = false
            }
          }
          if ok {
            Ok(out)
          } else {
            Err("参数 \{key} 必须是字符串数组")
          }
        }
        _ => Err("参数 \{key} 必须是字符串数组")
      }
    _ => Ok([])
  }
}

///|
fn lower_ascii_string(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c >= 65 && c <= 90 {
      sb.write_char((c + 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}


///|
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
