// Built-in tools: script validation, execution and human-readable descriptions.

///|
/// 取脚本路径小写扩展名（含点，无扩展名返回 ""）。
fn script_ext(path : String) -> String {
  let n = path.length()
  let mut base = 0
  let mut dot = -1
  let mut i = 0
  while i < n {
    let c = path.code_unit_at(i).to_int()
    if c == 0x5C || c == 0x2F {
      base = i + 1
      dot = -1
    } else if c == 0x2E {
      dot = i
    }
    i += 1
  }
  if dot <= base {
    ""
  } else {
    lower_ascii_string(substr_by_code(path, dot, n - dot))
  }
}

///|
/// 脚本解释器的人类可读名称（用于确认弹窗预览）。
pub fn script_interpreter_label(path : String) -> String {
  if is_windows() {
    match script_ext(path) {
      ".cmd" | ".bat" => "cmd.exe"
      ".ps1" => "powershell"
      ".py" => "python"
      ".js" | ".mjs" | ".cjs" => "node"
      ".sh" => "bash"
      ".exe" | ".com" => "直接执行"
      _ => "（不支持的扩展名）"
    }
  } else {
    match script_ext(path) {
      ".py" => "python3"
      ".js" | ".mjs" | ".cjs" => "node"
      ".sh" => "bash"
      _ => "（不支持的扩展名）"
    }
  }
}

///|
fn script_ext_supported(ext : String) -> Bool {
  if is_windows() {
    match ext {
      ".cmd"
      | ".bat"
      | ".ps1"
      | ".py"
      | ".js"
      | ".mjs"
      | ".cjs"
      | ".sh"
      | ".exe"
      | ".com" => true
      _ => false
    }
  } else {
    match ext {
      ".py" | ".js" | ".mjs" | ".cjs" | ".sh" => true
      _ => false
    }
  }
}

///|
/// 字符串是否包含 cmd.exe 元字符（" & | < > ^ % 或换行）。
/// 经 cmd /c 调用 .cmd/.bat 时，路径或参数里的这些字符会被 shell 二次解释。
fn cmd_unsafe_char_in(s : String) -> Bool {
  let unsafe_chars : Array[String] = ["\"", "&", "|", "<", ">", "^", "%", "\n", "\r"]
  for bad in unsafe_chars {
    if s.contains(bad) {
      return true
    }
  }
  false
}

///|
/// 校验脚本路径与参数，返回错误文本；无问题返回 None。
fn script_validation_error(
  rp : String,
  script_args : Array[String],
  ext : String,
) -> String? {
  if !script_ext_supported(ext) {
    let supported = if is_windows() {
      ".cmd/.bat/.ps1/.py/.js/.mjs/.cjs/.sh/.exe/.com"
    } else {
      ".py/.js/.mjs/.cjs/.sh"
    }
    return Some("不支持的脚本扩展名（支持 \{supported}）: " + rp)
  }
  if !js_path_exists(rp) {
    return Some("脚本不存在: " + rp)
  }
  if js_is_dir(rp) {
    return Some("路径是目录而不是脚本: " + rp)
  }
  if is_windows() && (ext == ".cmd" || ext == ".bat") {
    if cmd_unsafe_char_in(rp) {
      return Some(
        "运行 .cmd/.bat 时脚本路径不能包含 \" & | < > ^ % 或换行（复杂命令请用 run_command）",
      )
    }
    for a in script_args {
      if cmd_unsafe_char_in(a) {
        return Some(
          "运行 .cmd/.bat 时参数不能包含 \" & | < > ^ % 或换行（复杂命令请用 run_command）",
        )
      }
    }
  }
  None
}

///|
/// 按扩展名构造 (program, argv)。
fn script_command(
  rp : String,
  script_args : Array[String],
  ext : String,
) -> (String, Array[String]) {
  let argv : Array[String] = []
  if is_windows() {
    match ext {
      ".cmd" | ".bat" => {
        argv.push("/d")
        argv.push("/c")
        // `call` 放在 /c 后的第一个 token：避免 cmd /c 在首 token 带引号时
        // 剥掉引号导致带空格的脚本路径被拆分；同时保留脚本退出码。
        argv.push("call")
        argv.push(rp)
        for a in script_args {
          argv.push(a)
        }
        ("cmd", argv)
      }
      ".ps1" => {
        argv.push("-NoProfile")
        argv.push("-ExecutionPolicy")
        argv.push("Bypass")
        argv.push("-File")
        argv.push(rp)
        for a in script_args {
          argv.push(a)
        }
        ("powershell", argv)
      }
      ".py" => {
        argv.push(rp)
        for a in script_args {
          argv.push(a)
        }
        ("python", argv)
      }
      ".js" | ".mjs" | ".cjs" => {
        argv.push(rp)
        for a in script_args {
          argv.push(a)
        }
        ("node", argv)
      }
      ".sh" => {
        argv.push(rp)
        for a in script_args {
          argv.push(a)
        }
        ("bash", argv)
      }
      _ => {
        for a in script_args {
          argv.push(a)
        }
        (rp, argv)
      }
    }
  } else {
    match ext {
      ".py" => {
        argv.push(rp)
        for a in script_args {
          argv.push(a)
        }
        ("python3", argv)
      }
      ".js" | ".mjs" | ".cjs" => {
        argv.push(rp)
        for a in script_args {
          argv.push(a)
        }
        ("node", argv)
      }
      ".sh" => {
        argv.push(rp)
        for a in script_args {
          argv.push(a)
        }
        ("bash", argv)
      }
      _ => {
        for a in script_args {
          argv.push(a)
        }
        (rp, argv)
      }
    }
  }
}

///|
fn run_script_sync(
  path : String,
  args : @json.Json,
  cwd : String,
  sandbox_paths~ : Bool,
) -> String {
  let rp = resolve_tool_path_in(path, cwd)
  if sandbox_paths && !path_within_root(cwd, rp) {
    return "ERROR: 拒绝运行工作区之外的脚本（工作区 " + cwd + "）: " + rp
  }
  let background = parse_bool_arg(args, "background", false)
  match parse_string_array_arg(args, "args") {
    Err(msg) => return "ERROR: " + msg
    Ok(script_args) =>
      match parse_timeout_arg(args, if background { 1800000 } else { 120000 }) {
        Err(msg) => return "ERROR: " + msg
        Ok(ms) => {
          let ext = script_ext(rp)
          match script_validation_error(rp, script_args, ext) {
            Some(msg) => return "ERROR: " + msg
            None => ()
          }
          let (program, argv) = script_command(rp, script_args, ext)
          if background {
            let jid = start_background_program(rp, program, argv, cwd, ms)
            return job_started_message(jid, rp)
          }
          log_append(
            "tool run_script 开始: \{rp} (interp=\{program}, timeout=\{ms}ms)",
          )
          let r = exec_program_sync(program, argv, cwd~, timeout_ms=ms)
          log_append(
            "tool run_script 结束 exit=\{r.exit_code} timed_out=\{r.timed_out} duration=\{r.duration_ms}ms",
          )
          render_exec_result(r, cwd~)
        }
      }
  }
}

///|
async fn run_script_async(
  path : String,
  args : @json.Json,
  cwd : String,
  sandbox_paths~ : Bool,
) -> String raise {
  let rp = resolve_tool_path_in(path, cwd)
  if sandbox_paths && !path_within_root(cwd, rp) {
    return "ERROR: 拒绝运行工作区之外的脚本（工作区 " + cwd + "）: " + rp
  }
  let background = parse_bool_arg(args, "background", false)
  match parse_string_array_arg(args, "args") {
    Err(msg) => return "ERROR: " + msg
    Ok(script_args) =>
      match parse_timeout_arg(args, if background { 1800000 } else { 120000 }) {
        Err(msg) => return "ERROR: " + msg
        Ok(ms) => {
          let ext = script_ext(rp)
          match script_validation_error(rp, script_args, ext) {
            Some(msg) => return "ERROR: " + msg
            None => ()
          }
          let (program, argv) = script_command(rp, script_args, ext)
          if background {
            let jid = start_background_program(rp, program, argv, cwd, ms)
            return job_started_message(jid, rp)
          }
          log_append(
            "tool run_script 开始: \{rp} (interp=\{program}, timeout=\{ms}ms)",
          )
          let r = exec_program_async(program, argv, cwd~, timeout_ms=ms)
          log_append(
            "tool run_script 结束 exit=\{r.exit_code} timed_out=\{r.timed_out} duration=\{r.duration_ms}ms",
          )
          render_exec_result(r, cwd~)
        }
      }
  }
}

///|
/// 给危险操作确认弹窗用的人类可读摘要（命令 / 脚本 / 参数 / 超时 / 写入预览）。
pub fn describe_tool_call(name : String, args_json : String) -> String {
  let args = parse_args(args_json)
  let timeout_desc = fn(default_ms : Int) -> String {
    let ms = match parse_timeout_arg(args, default_ms) {
      Ok(v) => v
      Err(_) => default_ms
    }
    if ms % 1000 == 0 {
      "\{ms / 1000} 秒（\{ms} ms）"
    } else {
      "\{ms} ms"
    }
  }
  match name {
    "run_command" =>
      match string_arg(args, "command") {
        Some(c) => "命令: \{c}\n超时: \{timeout_desc(120000)}"
        None => "参数: \{args_json}"
      }
    "run_script" =>
      match string_arg(args, "path") {
        Some(p) => {
          let script_args = match parse_string_array_arg(args, "args") {
            Ok(a) => a
            Err(_) => []
          }
          let arg_text = if script_args.length() == 0 {
            "（无）"
          } else {
            let sb = StringBuilder()
            let limit = if script_args.length() > 5 { 5 } else { script_args.length() }
            let mut idx = 0
            while idx < limit {
              if idx > 0 {
                sb.write_char(' ')
              }
              sb.write_string(win_quote_arg(script_args[idx]))
              idx += 1
            }
            if script_args.length() > limit {
              sb.write_string(" …（共 \{script_args.length()} 个）")
            }
            sb.to_string()
          }
          "脚本: \{p}\n解释器: \{script_interpreter_label(p)}\n参数: \{arg_text}\n超时: \{timeout_desc(120000)}"
        }
        None => "参数: \{args_json}"
      }
    "write_file" =>
      match string_arg(args, "path") {
        Some(p) => {
          let content = match string_arg(args, "content") {
            Some(c) => c
            None => ""
          }
          let preview = if content == "" {
            ""
          } else {
            let clipped = if content.length() > 160 {
              substr_by_code(content, 0, 160) + "…"
            } else {
              content
            }
            "\n预览: " +
            clipped
            .replace_all(old="\r\n", new=" ⏎ ")
            .replace_all(old="\n", new=" ⏎ ")
          }
          "路径: \{p}\n内容: \{content.length()} 字符\{preview}"
        }
        None => "参数: \{args_json}"
      }
    "edit" =>
      match string_arg(args, "path") {
        Some(p) => {
          let old_s = match string_arg(args, "old_string") {
            Some(v) => v
            None => ""
          }
          let new_s = match string_arg(args, "new_string") {
            Some(v) => v
            None => ""
          }
          let clip = fn(s : String) -> String {
            let t = if s.length() > 120 { substr_by_code(s, 0, 120) + "…" } else { s }
            t
            .replace_all(old="\r\n", new=" ⏎ ")
            .replace_all(old="\n", new=" ⏎ ")
          }
          let all_desc = if parse_bool_arg(args, "replace_all", false) {
            "替换全部"
          } else {
            "要求唯一匹配"
          }
          "路径: \{p}（\{all_desc}）\n原文: \{clip(old_s)}\n新文: \{clip(new_s)}"
        }
        None => "参数: \{args_json}"
      }
    "grep" =>
      match string_arg(args, "pattern") {
        Some(pattern) => {
          let p = match string_arg(args, "path") {
            Some(v) => v
            None => "."
          }
          "搜索: \{pattern}\n路径: \{p}"
        }
        None => "参数: \{args_json}"
      }
    "glob" =>
      match string_arg(args, "pattern") {
        Some(pattern) => {
          let p = match string_arg(args, "path") {
            Some(v) => v
            None => "."
          }
          "模式: \{pattern}\n路径: \{p}"
        }
        None => "参数: \{args_json}"
      }
    _ =>
      if args_json.trim() == "" {
        "（无参数）"
      } else {
        args_json
      }
  }
}
