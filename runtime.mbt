// Runtime extension points: user plugins register extra tools here, and the
// agent/tool layer picks them up without the core package depending on the
// plugin discovery package (no dependency cycle: plugin -> mooncoder).

/// A tool implemented by an external plugin command.
///
/// The command is executed through `cmd /c` in the current tool working
/// directory. Before invocation the raw tool arguments JSON is written to a
/// temp file; `{args_file}` in the command is replaced by that (quoted) path.
/// If the placeholder is absent the quoted path is appended as the last
/// argument. `{plugin_dir}` is replaced by the manifest directory (unquoted;
/// quote it in the manifest if the path may contain spaces).
pub struct PluginToolDef {
  name : String
  description : String
  parameters_schema : String
  command : String
  plugin_dir : String
  /// 结构化入口（空 = 使用 command 字符串）。
  entry : String
  /// 解释器名（python/node/powershell/cmd/bash/direct；空 = 按扩展名推断）。
  interpreter : String
  /// 固定附加参数。
  extra_args : Array[String]
}

///|
pub fn PluginToolDef::make(
  name : String,
  description : String,
  parameters_schema : String,
  command : String,
  plugin_dir : String,
  entry~ : String = "",
  interpreter~ : String = "",
  extra_args~ : Array[String] = [],
) -> PluginToolDef {
  {
    name,
    description,
    parameters_schema,
    command,
    plugin_dir,
    entry,
    interpreter,
    extra_args,
  }
}

///|
pub fn PluginToolDef::name(self : PluginToolDef) -> String {
  self.name
}

///|
pub fn PluginToolDef::description(self : PluginToolDef) -> String {
  self.description
}

///|
pub fn PluginToolDef::parameters_schema(self : PluginToolDef) -> String {
  self.parameters_schema
}

///|
pub fn PluginToolDef::command(self : PluginToolDef) -> String {
  self.command
}

///|
pub fn PluginToolDef::plugin_dir(self : PluginToolDef) -> String {
  self.plugin_dir
}

///|
pub fn PluginToolDef::entry(self : PluginToolDef) -> String {
  self.entry
}

///|
pub fn PluginToolDef::interpreter(self : PluginToolDef) -> String {
  self.interpreter
}

///|
pub fn PluginToolDef::extra_args(self : PluginToolDef) -> Array[String] {
  self.extra_args
}

///|
let g_plugin_tools : Ref[Array[PluginToolDef]] = Ref([])

/// Replace the active plugin tool list (called by the desktop after discovery
/// or after a plugin is enabled/disabled).
pub fn set_plugin_tools(defs : Array[PluginToolDef]) -> Unit {
  g_plugin_tools.val = defs
  log_debug("plugin tools 注入: \{defs.length()} 个")
}

///|
pub fn plugin_tool_defs() -> Array[PluginToolDef] {
  g_plugin_tools.val
}

///|
fn find_plugin_tool(name : String) -> PluginToolDef? {
  for d in g_plugin_tools.val {
    if d.name == name {
      return Some(d)
    }
  }
  None
}

///|
fn plugin_args_path() -> String {
  native_tmp_file("mooncoder-plugin-args-", ".json")
}

/// POSIX shell single-quote escaping: 'abc' -> 'a'\''bc'.
fn sh_quote_arg(arg : String) -> String {
  if arg != "" &&
    !arg.contains(" ") &&
    !arg.contains("\t") &&
    !arg.contains("\n") &&
    !arg.contains("\"") &&
    !arg.contains("'") &&
    !arg.contains("\\") &&
    !arg.contains("$") &&
    !arg.contains("&") &&
    !arg.contains("|") &&
    !arg.contains(";") &&
    !arg.contains("(") &&
    !arg.contains(")") &&
    !arg.contains("<") &&
    !arg.contains(">") &&
    !arg.contains("*") &&
    !arg.contains("?") &&
    !arg.contains("[") &&
    !arg.contains("]") &&
    !arg.contains("#") &&
    !arg.contains("~") &&
    !arg.contains("`") &&
    !arg.contains("!") &&
    !arg.contains("{") &&
    !arg.contains("}") {
    return arg
  }
  let sb = StringBuilder()
  sb.write_char('\'')
  for ch in arg {
    if ch == '\'' {
      sb.write_string("'\\''")
    } else {
      sb.write_char(ch)
    }
  }
  sb.write_char('\'')
  sb.to_string()
}

fn build_posix_cmdline(program : String, args : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_string(sh_quote_arg(program))
  for a in args {
    sb.write_char(' ')
    sb.write_string(sh_quote_arg(a))
  }
  sb.to_string()
}

/// Build the shell command for a plugin invocation, materializing the args
/// file first. Returns (command_line, args_file) so the caller can delete it.
fn plugin_command_line(def : PluginToolDef, args : String) -> (String, String) {
  let af = plugin_args_path()
  js_write_file(af, args)
  let quoted_args = if is_windows() { "\"" + af + "\"" } else { sh_quote_arg(af) }
  let with_dir = if def.plugin_dir == "" {
    def.command
  } else {
    def.command.replace(old="{plugin_dir}", new=def.plugin_dir)
  }
  let cmd = if with_dir.contains("{args_file}") {
    with_dir.replace(old="{args_file}", new=quoted_args)
  } else {
    with_dir + " " + quoted_args
  }
  (cmd, af)
}

///|
fn plugin_prepare_args(args : String) -> (String, String) {
  let af = plugin_args_path()
  js_write_file(af, args)
  (af, if is_windows() { "\"" + af + "\"" } else { sh_quote_arg(af) })
}

///|
fn plugin_tool_cwd(def : PluginToolDef) -> String {
  if def.plugin_dir != "" {
    def.plugin_dir
  } else {
    tool_cwd()
  }
}

///|
/// 结构化入口（entry + interpreter）→ (program, argv, resolved_entry)。
fn plugin_entry_argv(
  def : PluginToolDef,
  af : String,
) -> (String, Array[String], String)? {
  let raw_entry = def.entry.replace(old="{plugin_dir}", new=def.plugin_dir)
  let entry = resolve_tool_path_in(raw_entry, def.plugin_dir)
  let argv : Array[String] = []
  let mut used_placeholder = false
  for a in def.extra_args {
    if a.contains("{args_file}") {
      used_placeholder = true
    }
    let replaced = a
      .replace(old="{plugin_dir}", new=def.plugin_dir)
      .replace(old="{args_file}", new=af)
    argv.push(replaced)
  }
  if !used_placeholder {
    argv.push(af)
  }
  let ext = script_ext(entry)
  let interp = lower_ascii_string(def.interpreter.trim().to_owned())
  let result : (String, Array[String], String) = match interp {
    "" => {
      if !script_ext_supported(ext) {
        return None
      }
      let (program, cmd_args) = script_command(entry, argv, ext)
      (program, cmd_args, entry)
    }
    "direct" | "native" | "exe" => (entry, argv, entry)
    "cmd" | "cmd.exe" => {
      let a : Array[String] = ["/d", "/c", "call", entry]
      for x in argv {
        a.push(x)
      }
      ("cmd", a, entry)
    }
    "powershell" | "pwsh" | "powershell.exe" => {
      let a : Array[String] = [
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        entry,
      ]
      for x in argv {
        a.push(x)
      }
      (if interp == "pwsh" { "pwsh" } else { "powershell" }, a, entry)
    }
    "python" | "python3" | "py" | "node" | "bash" | "sh" => {
      let a : Array[String] = [entry]
      for x in argv {
        a.push(x)
      }
      (interp, a, entry)
    }
    _ => {
      let a : Array[String] = [entry]
      for x in argv {
        a.push(x)
      }
      (def.interpreter.trim().to_owned(), a, entry)
    }
  }
  Some(result)
}

///|
/// 校验结构化插件入口（路径与占位符展开后的 argv）。
/// 凡最终经 cmd.exe 执行（显式 cmd 解释器或 .cmd/.bat 入口）都拒绝
/// `" & | < > ^ %` 与换行，避免 shell 二次解析注入；不执行任何进程。
fn plugin_entry_validation_error(
  entry : String,
  program : String,
  argv : Array[String],
) -> String? {
  if entry == "" {
    return Some("插件入口配置无效（缺少 entry）")
  }
  let prog = lower_ascii_string(program.trim().to_owned())
  let ext = script_ext(entry)
  let uses_cmd = prog == "cmd" || prog == "cmd.exe" || ext == ".cmd" || ext == ".bat"
  if uses_cmd && cmd_unsafe_char_in(entry) {
    return Some(
      "插件 .cmd/.bat 入口路径包含不安全字符（\" & | < > ^ % 或换行）: " + entry,
    )
  }
  if !js_path_exists(entry) {
    return Some("插件入口不存在: " + entry)
  }
  if js_is_dir(entry) {
    return Some("插件入口是目录而不是文件: " + entry)
  }
  if uses_cmd {
    for a in argv {
      if cmd_unsafe_char_in(a) {
        return Some(
          "插件 .cmd/.bat 参数（占位符展开后）包含不安全字符（\" & | < > ^ % 或换行）: " +
          a,
        )
      }
    }
  }
  None
}

///|
fn plugin_entry_output(r : ExecResult, af : String) -> String {
  ignore(js_delete_file(af))
  if r.spawn_error != "" {
    return "ERROR: " + r.spawn_error
  }
  if r.timed_out {
    return "ERROR: 插件执行超时（120 秒）"
  }
  let out = r.combined().trim().to_owned()
  if out == "" {
    "(插件未返回输出)"
  } else if r.exit_code != 0 {
    out + "\n[plugin exit_code=\{r.exit_code}]"
  } else {
    out
  }
}

///|
fn execute_plugin_tool(def : PluginToolDef, args : String) -> String {
  log_append("插件工具执行: \{def.name}")
  if def.entry != "" {
    let (af, _) = plugin_prepare_args(args)
    match plugin_entry_argv(def, af) {
      None => {
        ignore(js_delete_file(af))
        "ERROR: 不支持的插件入口扩展名（请在 manifest 指定 interpreter）"
      }
      Some((program, argv, entry)) =>
        match plugin_entry_validation_error(entry, program, argv) {
          Some(msg) => {
            ignore(js_delete_file(af))
            "ERROR: " + msg
          }
          None => {
            let r = exec_program_sync(
              program,
              argv,
              cwd=plugin_tool_cwd(def),
              timeout_ms=120000,
            )
            plugin_entry_output(r, af)
          }
        }
    }
  } else {
    let (cmd, af) = plugin_command_line(def, args)
    // 插件清单的 command 历史上按 cmd /c 语义编写，保持兼容但加超时兜底，
    // 避免旧接口 js_run_command 无超时卡死。
    let r = exec_shell_sync(
      cmd,
      cwd=plugin_tool_cwd(def),
      timeout_ms=120000,
      shell="cmd",
    )
    ignore(js_delete_file(af))
    let out = if r.spawn_error != "" {
      "ERROR: " + r.spawn_error
    } else if r.timed_out {
      "ERROR: 命令执行超时（120 秒）"
    } else {
      let text = r.combined()
      if r.exit_code != 0 {
        text + "\n[plugin exit_code=\{r.exit_code}]"
      } else {
        text
      }
    }
    if out == "" {
      "(插件未返回输出)"
    } else {
      out
    }
  }
}

///|
async fn async_execute_plugin_tool(def : PluginToolDef, args : String) -> String raise {
  log_append("插件工具执行(async): \{def.name}")
  if def.entry != "" {
    let (af, _) = plugin_prepare_args(args)
    match plugin_entry_argv(def, af) {
      None => {
        ignore(js_delete_file(af))
        "ERROR: 不支持的插件入口扩展名（请在 manifest 指定 interpreter）"
      }
      Some((program, argv, entry)) =>
        match plugin_entry_validation_error(entry, program, argv) {
          Some(msg) => {
            ignore(js_delete_file(af))
            "ERROR: " + msg
          }
          None => {
            let r = exec_program_async(
              program,
              argv,
              cwd=plugin_tool_cwd(def),
              timeout_ms=120000,
            )
            plugin_entry_output(r, af)
          }
        }
    }
  } else {
    let (cmd, af) = plugin_command_line(def, args)
    // 插件在自己的清单目录执行；没有声明目录时才回落任务工作区。
    let cwd = plugin_tool_cwd(def)
    let out = async_run_command(cmd, cwd, shell="cmd")
    ignore(js_delete_file(af))
    if out == "" {
      "(插件未返回输出)"
    } else {
      out
    }
  }
}

///|
/// Create a directory (recursively, via CreateDirectoryW — no cmd dependency).
pub fn ensure_dir(path : String) -> Unit {
  if path == "" || js_is_dir(path) {
    return
  }
  let win = is_windows()
  let sep = if win { '\\' } else { '/' }
  let norm = if win { path.replace_all(old="/", new="\\") } else { path }
  let mut acc = ""
  for ch in norm {
    if ch == sep {
      if acc != "" && !acc.has_suffix(":") {
        let _ = c_create_dir(cstr(acc))
      }
    }
    acc = acc + ch.to_string()
  }
  if acc != "" && !js_is_dir(acc) {
    let _ = c_create_dir(cstr(acc))
  }
}

// ---- 结构化进程执行（同步 CLI 与异步桌面共用）----

/// 结构化的进程 / 命令执行结果：退出码、分离的 stdout/stderr、超时与耗时。
pub struct ExecResult {
  stdout : String
  stderr : String
  exit_code : Int
  timed_out : Bool
  duration_ms : Int
  spawn_error : String
}

///|
pub fn ExecResult::make(
  stdout : String,
  stderr : String,
  exit_code : Int,
  timed_out : Bool,
  duration_ms : Int,
) -> ExecResult {
  { stdout, stderr, exit_code, timed_out, duration_ms, spawn_error: "" }
}

///|
pub fn ExecResult::stdout(self : ExecResult) -> String {
  self.stdout
}

///|
pub fn ExecResult::stderr(self : ExecResult) -> String {
  self.stderr
}

///|
pub fn ExecResult::exit_code(self : ExecResult) -> Int {
  self.exit_code
}

///|
pub fn ExecResult::timed_out(self : ExecResult) -> Bool {
  self.timed_out
}

///|
pub fn ExecResult::duration_ms(self : ExecResult) -> Int {
  self.duration_ms
}

///|
pub fn ExecResult::spawn_error(self : ExecResult) -> String {
  self.spawn_error
}

///|
pub fn ExecResult::ok(self : ExecResult) -> Bool {
  !self.timed_out && self.spawn_error == "" && self.exit_code == 0
}

///|
pub fn ExecResult::combined(self : ExecResult) -> String {
  if self.stdout == "" {
    self.stderr
  } else if self.stderr == "" {
    self.stdout
  } else {
    self.stdout + "\n" + self.stderr
  }
}

/// Windows 命令行参数转义（MSVC CRT / CommandLineToArgvW 规则）。
fn win_quote_arg(arg : String) -> String {
  if arg == "" {
    return "\"\""
  }
  let n = arg.length()
  let mut need_quote = false
  let mut i = 0
  while i < n {
    let c = arg.code_unit_at(i).to_int()
    if c == 0x20 || c == 0x09 || c == 0x22 {
      need_quote = true
      break
    }
    i += 1
  }
  if !need_quote {
    return arg
  }
  let sb = StringBuilder()
  sb.write_char('"')
  let mut bs = 0
  let mut j = 0
  while j < n {
    let cu = arg.code_unit_at(j)
    let c = cu.to_int()
    if c == 0 {
      break
    } else if c == 0x5C {
      // '\\'：先计数，后面统一按需翻倍
      bs += 1
    } else if c == 0x22 {
      // '"'：2*bs+1 个反斜杠 + 引号
      let mut k = 0
      while k < bs * 2 + 1 {
        sb.write_char('\\')
        k += 1
      }
      sb.write_char('"')
      bs = 0
    } else {
      while bs > 0 {
        sb.write_char('\\')
        bs -= 1
      }
      sb.write_char(cu.unsafe_to_char())
    }
    j += 1
  }
  // 结尾反斜杠需翻倍，避免转义收尾引号
  while bs > 0 {
    sb.write_char('\\')
    sb.write_char('\\')
    bs -= 1
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn build_win_cmdline(program : String, args : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_string(win_quote_arg(program))
  for a in args {
    sb.write_char(' ')
    sb.write_string(win_quote_arg(a))
  }
  sb.to_string()
}

///|
fn raw_to_exec(raw : SyncExecRaw, program : String, start : Double) -> ExecResult {
  let elapsed = (js_now_ms() - start).to_int()
  let spawn_error = if raw.spawn_error == "" {
    ""
  } else {
    "启动 \{program} 失败（\{raw.spawn_error}）"
  }
  {
    stdout: raw.stdout,
    stderr: raw.stderr,
    exit_code: raw.exit_code,
    timed_out: raw.timed_out,
    duration_ms: elapsed,
    spawn_error,
  }
}

///|
/// 同步启动程序（不经 shell，参数按 Windows 规则转义；CreateProcessW）。
/// 仅供 CLI / 测试路径使用；桌面异步路径用 `exec_program_async`。
pub fn exec_program_sync(
  program : String,
  args : Array[String],
  cwd~ : String = "",
  timeout_ms~ : Int = 120000,
) -> ExecResult {
  let start = js_now_ms()
  let cmdline = if is_windows() {
    build_win_cmdline(program, args)
  } else {
    build_posix_cmdline(program, args)
  }
  let raw = js_exec_sync(cmdline, cwd, timeout_ms)
  raw_to_exec(raw, program, start)
}

///|
/// 异步启动程序并收集分离的 stdout/stderr；超时后终止子进程。
pub async fn exec_program_async(
  program : String,
  args : Array[String],
  cwd~ : String = "",
  timeout_ms~ : Int = 120000,
) -> ExecResult raise {
  let start = js_now_ms()
  let cwdv = if cwd == "" { "." } else { cwd }
  let outcome : ExecResult? = @async.with_timeout_opt(
    timeout_ms,
    async fn() {
      try {
        let res = @process.run(
          program[:],
          args[:],
          cwd=cwdv[:],
          stdin=@process.ProcessInput::Empty,
          stdout=@process.ProcessOutput::Collect,
          stderr=@process.ProcessOutput::Collect,
          no_console_window=true,
          accepted_exit_code=fn(_code) { true },
        )
        {
          stdout: decode_console(res.stdout_binary()),
          stderr: decode_console(res.stderr_binary()),
          exit_code: res.exit_code.to_int(),
          timed_out: false,
          duration_ms: 0,
          spawn_error: "",
        }
      } catch {
        e => {
          stdout: "",
          stderr: "",
          exit_code: -1,
          timed_out: false,
          duration_ms: 0,
          spawn_error: "启动 \{program} 失败: \{e}",
        }
      }
    },
  )
  let elapsed = (js_now_ms() - start).to_int()
  match outcome {
    Some(r) => { ..r, duration_ms: elapsed }
    None => {
      stdout: "",
      stderr: "",
      exit_code: -1,
      timed_out: true,
      duration_ms: elapsed,
      spawn_error: "",
    }
  }
}

/// 规范化并校验 shell 参数；Windows 默认 PowerShell，POSIX 默认 /bin/sh。
/// 返回实际使用的 shell 类型（powershell / cmd / sh）或可读错误。
pub fn resolve_shell_kind(shell : String) -> Result[String, String] {
  let s = lower_ascii_string(shell.trim().to_owned())
  if is_windows() {
    match s {
      "" | "auto" | "powershell" | "powershell.exe" | "pwsh" | "pwsh.exe" =>
        Ok("powershell")
      "cmd" | "cmd.exe" => Ok("cmd")
      _ =>
        Err(
          "不支持的 shell 参数: " +
          shell +
          "（Windows 可选 auto / powershell / cmd）",
        )
    }
  } else {
    match s {
      "" | "auto" | "sh" | "bash" | "posix" => Ok("sh")
      _ =>
        Err("不支持的 shell 参数: " + shell + "（Linux 可选 auto / sh）")
    }
  }
}

/// PowerShell 脚本通用前缀：统一 UTF-8 输出，避免中文 Windows 重定向时变成 GBK。
fn powershell_prelude() -> String {
  "$ErrorActionPreference = 'Continue'\n" +
  "try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList $false } catch {}\n" +
  "try { $OutputEncoding = [Console]::OutputEncoding } catch {}\n"
}

/// 把 PowerShell 脚本编码成 -EncodedCommand 参数（UTF-16LE base64）。
/// 用户命令不会进入命令行字符串，彻底避免单引号/双引号/中文转义问题。
pub fn powershell_encode(script : String) -> String {
  let utf16_bytes = @utf16.encode(script)
  @base64.encode(utf16_bytes.exact_view())
}

///|
fn powershell_args(script : String) -> Array[String] {
  [
    "-NoLogo",
    "-NoProfile",
    "-NonInteractive",
    "-ExecutionPolicy",
    "Bypass",
    "-EncodedCommand",
    powershell_encode(powershell_prelude() + script),
  ]
}

/// 把一条 shell 命令包装成 PowerShell 脚本，并保留原生命令退出码。
/// 以 `exit N` 结束的命令直接生效；否则取 $LASTEXITCODE / $? 作为退出码。
pub fn powershell_shell_script(command : String) -> String {
  "$global:LASTEXITCODE = $null\n" +
  command +
  "\n$__mc_ok = $?\n" +
  "$__mc_last = $LASTEXITCODE\n" +
  "if ($null -ne $__mc_last) { exit $__mc_last }\n" +
  "if (-not $__mc_ok) { exit 1 }\n" +
  "exit 0\n"
}

/// 构造后台作业使用的 PowerShell 命令行（脚本经 -EncodedCommand 传入）。
pub fn build_powershell_cmdline(script : String) -> String {
  build_win_cmdline("powershell", powershell_args(script))
}

/// 同步执行一段 PowerShell 脚本（脚本经 -EncodedCommand 传入）。
pub fn exec_powershell_sync(
  script : String,
  cwd~ : String = "",
  timeout_ms~ : Int = 120000,
) -> ExecResult {
  exec_program_sync("powershell", powershell_args(script), cwd~, timeout_ms~)
}

/// 异步执行一段 PowerShell 脚本（不阻塞事件循环，stdin 重定向到空流）。
pub async fn exec_powershell_async(
  script : String,
  cwd~ : String = "",
  timeout_ms~ : Int = 120000,
) -> ExecResult raise {
  exec_program_async("powershell", powershell_args(script), cwd~, timeout_ms~)
}

/// 通过系统 shell 同步执行命令（Windows: 默认 PowerShell，可指定 cmd；POSIX: /bin/sh）。
pub fn exec_shell_sync(
  cmd : String,
  cwd~ : String = "",
  timeout_ms~ : Int = 120000,
  shell~ : String = "auto",
) -> ExecResult {
  let start = js_now_ms()
  match resolve_shell_kind(shell) {
    Err(msg) =>
      {
        stdout: "",
        stderr: "",
        exit_code: -1,
        timed_out: false,
        duration_ms: 0,
        spawn_error: msg,
      }
    Ok("cmd") => {
      let raw = js_exec_sync("cmd /c chcp 65001 >nul & " + cmd, cwd, timeout_ms)
      raw_to_exec(raw, "cmd", start)
    }
    Ok("powershell") =>
      exec_powershell_sync(powershell_shell_script(cmd), cwd~, timeout_ms~)
    Ok(_) => {
      let raw = js_exec_sync(cmd, cwd, timeout_ms)
      raw_to_exec(raw, "sh", start)
    }
  }
}

/// 通过系统 shell 异步执行命令（桌面路径）。
pub async fn exec_shell_async(
  cmd : String,
  cwd~ : String = "",
  timeout_ms~ : Int = 120000,
  shell~ : String = "auto",
) -> ExecResult raise {
  match resolve_shell_kind(shell) {
    Err(msg) =>
      {
        stdout: "",
        stderr: "",
        exit_code: -1,
        timed_out: false,
        duration_ms: 0,
        spawn_error: msg,
      }
    Ok("cmd") =>
      exec_program_async(
        "cmd",
        ["/d", "/c", "chcp 65001 >nul & " + cmd],
        cwd~,
        timeout_ms~,
      )
    Ok("powershell") =>
      exec_powershell_async(powershell_shell_script(cmd), cwd~, timeout_ms~)
    Ok(_) =>
      exec_program_async("/bin/sh", ["-c", cmd], cwd~, timeout_ms~)
  }
}

///|
let g_exec_output_seq : Ref[Int] = Ref(0)

/// 完整输出保存位置：优先工作区 `.mooncoder\output\`（模型可在沙箱内 read_file），
/// 失败时回落到系统临时目录。
fn save_full_output(content : String, cwd : String) -> String {
  g_exec_output_seq.val += 1
  let name = "output-" +
    js_ms_to_string(js_now_ms()) +
    "-" +
    g_exec_output_seq.val.to_string() +
    ".log"
  let mut path = ""
  if cwd != "" {
    let dir = join_path(join_path(cwd, ".mooncoder"), "output")
    ensure_dir(dir)
    let cand = join_path(dir, name)
    js_write_file(cand, content)
    if js_path_exists(cand) {
      path = cand
    }
  }
  if path == "" {
    let cand = native_tmp_file("mooncoder-", ".log")
    js_write_file(cand, content)
    path = cand
  }
  path
}

/// 把结构化结果渲染成给模型看的文本：退出码/超时/耗时 + 分开的 stdout/stderr，
/// 过长时截断并把完整日志写入托管文件（末尾给出路径）。
pub fn render_exec_result(
  r : ExecResult,
  cwd~ : String = "",
  max_chars~ : Int = 12000,
) -> String {
  if r.spawn_error != "" {
    return "ERROR: " + r.spawn_error
  }
  let sb = StringBuilder()
  sb.write_string(
    "[exec] exit_code=\{r.exit_code} timed_out=\{r.timed_out} duration_ms=\{r.duration_ms}\n",
  )
  if r.timed_out {
    sb.write_string("ERROR: 进程执行超时，已被终止\n")
  }
  let out = r.stdout.trim().to_owned()
  let err = r.stderr.trim().to_owned()
  let body = StringBuilder()
  if out == "" && err == "" {
    if r.timed_out {
      body.write_string(
        "(超时前输出未保留；请缩小命令范围，或调大 timeout_ms / 使用 background:true)\n",
      )
    } else {
      body.write_string("(无输出)\n")
    }
  } else {
    if out != "" {
      body.write_string("--- stdout ---\n")
      body.write_string(out)
      body.write_char('\n')
    }
    if err != "" {
      body.write_string("--- stderr ---\n")
      body.write_string(err)
      body.write_char('\n')
    }
  }
  let body_str = body.to_string()
  if max_chars > 0 && body_str.length() > max_chars {
    let full = sb.to_string() + body_str
    let path = save_full_output(full, cwd)
    // 截断展示时同时保留 stdout 与 stderr：stderr 优先占一半预算，
    // 剩余给 stdout；单流时全部给该流。
    let shown = StringBuilder()
    if out == "" && err == "" {
      shown.write_string("(无输出)\n")
    } else {
      let err_len = err.length()
      let half = max_chars / 2
      let err_reserve = if out != "" && err != "" {
        if err_len <= half {
          err_len
        } else {
          half
        }
      } else if out == "" {
        err_len
      } else {
        0
      }
      let out_budget = max_chars - err_reserve
      if out != "" {
        shown.write_string("--- stdout ---\n")
        if out.length() <= out_budget {
          shown.write_string(out)
        } else {
          shown.write_string(substr_by_code(out, 0, out_budget))
        }
        shown.write_char('\n')
      }
      if err != "" {
        let err_budget = max_chars - (if out == "" {
          0
        } else if out.length() <= out_budget {
          out.length()
        } else {
          out_budget
        })
        shown.write_string("--- stderr ---\n")
        if err.length() <= err_budget {
          shown.write_string(err)
        } else {
          shown.write_string(substr_by_code(err, 0, err_budget))
        }
        shown.write_char('\n')
      }
    }
    sb.write_string(shown.to_string())
    sb.write_string(
      "\n…（输出已截断，共 \{body_str.length()} 字符；完整输出已保存：\{path}）\n",
    )
  } else {
    sb.write_string(body_str)
  }
  sb.to_string()
}

/// Result of a shell command, including the real exit code.
pub struct CommandResult {
  output : String
  exit_code : Int
}

///|
pub fn CommandResult::make(output : String, exit_code : Int) -> CommandResult {
  { output, exit_code }
}

///|
pub fn CommandResult::output(self : CommandResult) -> String {
  self.output
}

///|
pub fn CommandResult::exit_code(self : CommandResult) -> Int {
  self.exit_code
}

///|
pub fn CommandResult::ok(self : CommandResult) -> Bool {
  self.exit_code == 0
}

/// Synchronous shell execution (CLI / plugin scaffolding). 带超时兜底。
pub fn run_shell_sync(cmd : String) -> String {
  let r = exec_shell_sync(cmd, timeout_ms=120000)
  if r.spawn_error != "" {
    "ERROR: " + r.spawn_error
  } else if r.timed_out {
    "ERROR: 命令执行超时（120 秒）"
  } else {
    r.combined()
  }
}

///|
/// Async shell execution with an explicit timeout, returning output + code.
/// Unlike `async_run_command`, non-zero exits are not converted into errors:
/// verification needs the code to decide whether the project still fails.
pub async fn run_shell_result_timeout(
  cmd : String,
  timeout_ms : Int,
  workdir~ : String = "",
) -> CommandResult raise {
  let r = exec_shell_async(cmd, cwd=workdir, timeout_ms=timeout_ms)
  if r.timed_out {
    CommandResult::make(
      "ERROR: 命令执行超时（\{timeout_ms / 1000} 秒）",
      -1,
    )
  } else if r.spawn_error != "" {
    CommandResult::make("进程执行失败: \{r.spawn_error}", -1)
  } else {
    CommandResult::make(r.combined().trim().to_owned(), r.exit_code)
  }
}

///|
pub async fn run_shell_result(cmd : String) -> CommandResult raise {
  run_shell_result_timeout(cmd, 120000)
}
