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
}

///|
pub fn PluginToolDef::make(
  name : String,
  description : String,
  parameters_schema : String,
  command : String,
  plugin_dir : String,
) -> PluginToolDef {
  { name, description, parameters_schema, command, plugin_dir }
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
let g_plugin_tools : Ref[Array[PluginToolDef]] = Ref([])

/// Replace the active plugin tool list (called by the desktop after discovery
/// or after a plugin is enabled/disabled).
pub fn set_plugin_tools(defs : Array[PluginToolDef]) -> Unit {
  g_plugin_tools.val = defs
  log_append("plugin tools 注入: \{defs.length()} 个")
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
let g_plugin_args_seq : Ref[Int] = Ref(0)

///|
fn plugin_args_path() -> String {
  let t = js_env_get("TEMP")
  let base = if t == "" { "." } else { t }
  g_plugin_args_seq.val += 1
  base +
  "\\mooncoder-plugin-args-" +
  js_ms_to_string(js_now_ms()) +
  "-" +
  g_plugin_args_seq.val.to_string() +
  ".json"
}

/// Build the shell command for a plugin invocation, materializing the args
/// file first. Returns (command_line, args_file) so the caller can delete it.
fn plugin_command_line(def : PluginToolDef, args : String) -> (String, String) {
  let af = plugin_args_path()
  js_write_file(af, args)
  let quoted_args = "\"" + af + "\""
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
fn execute_plugin_tool(def : PluginToolDef, args : String) -> String {
  log_append("插件工具执行: \{def.name}")
  let (cmd, af) = plugin_command_line(def, args)
  let out = js_run_command(cmd)
  ignore(js_delete_file(af))
  if out == "" {
    "(插件未返回输出)"
  } else {
    out
  }
}

///|
async fn async_execute_plugin_tool(def : PluginToolDef, args : String) -> String raise {
  log_append("插件工具执行(async): \{def.name}")
  let (cmd, af) = plugin_command_line(def, args)
  // 插件在自己的清单目录执行；没有声明目录时才回落任务工作区。
  let cwd = if def.plugin_dir != "" { def.plugin_dir } else { tool_cwd() }
  let out = async_run_command(cmd, cwd)
  ignore(js_delete_file(af))
  if out == "" {
    "(插件未返回输出)"
  } else {
    out
  }
}

///|
/// Create a directory (recursively, via CreateDirectoryW — no cmd dependency).
pub fn ensure_dir(path : String) -> Unit {
  if path == "" || js_is_dir(path) {
    return
  }
  // 逐级创建：CreateDirectoryW 不递归；统一分隔符，跳过盘符/已有层级。
  let norm = path.replace(old="/", new="\\")
  let mut acc = ""
  for ch in norm {
    if ch == '\\' {
      if acc != "" && !acc.has_suffix(":") {
        let _ = c_create_directory_w(utf8_path_to_wide(acc), 0L)
      }
    }
    acc = acc + ch.to_string()
  }
  if acc != "" && !js_is_dir(acc) {
    let _ = c_create_directory_w(utf8_path_to_wide(acc), 0L)
  }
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

/// Synchronous shell execution (CLI / plugin scaffolding).
pub fn run_shell_sync(cmd : String) -> String {
  js_run_command(cmd)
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
  let cwd = pick_cwd(workdir)
  let cwdv = if cwd == "" { "." } else { cwd }
  let outcome = @async.with_timeout_opt(
    timeout_ms,
    async fn() {
      try {
        let res = @process.run(
          "cmd",
          ["/c", "chcp 65001 >nul & " + cmd],
          cwd=cwdv[:],
          stdout=@process.ProcessOutput::Collect,
          stderr=@process.ProcessOutput::Collect,
          no_console_window=true,
          accepted_exit_code=fn(_code) { true },
        )
        let out = decode_console(res.stdout_binary())
        let errb = decode_console(res.stderr_binary())
        let combined = if errb == "" { out } else { out + "\n" + errb }
        CommandResult::make(combined.trim().to_owned(), res.exit_code.to_int())
      } catch {
        e => CommandResult::make("ERROR: 进程执行失败: \{e}", -1)
      }
    },
  )
  match outcome {
    Some(res) => res
    None =>
      CommandResult::make(
        "ERROR: 命令执行超时（\{timeout_ms / 1000} 秒）",
        -1,
      )
  }
}

///|
pub async fn run_shell_result(cmd : String) -> CommandResult raise {
  run_shell_result_timeout(cmd, 120000)
}
