// DeepSeek Harness style plugin system.
//
// A plugin is a directory (or a single JSON manifest) under
// `<workdir>\plugins`:
//
//   plugins/hello/plugin.json
//   plugins/hello/hello.cmd
//
// The manifest declares zero or more tools. Each tool is backed by a shell
// command. When the model calls the tool, the raw arguments JSON is written to
// a per-call unique file under `%TEMP%` and the command is executed through
// `cmd /c` in the manifest's own directory. `{args_file}` in the command
// is replaced by the quoted args-file path; when absent the path is appended
// as the last argument. `{plugin_dir}` is replaced by the manifest directory.

///|
pub struct PluginTool {
  name : String
  description : String
  parameters_schema : String
  command : String
  /// 结构化入口：相对插件目录的脚本/可执行文件路径（或绝对路径）。
  entry : String
  /// 解释器：python / node / powershell / cmd / bash / direct；空 = 按扩展名推断。
  interpreter : String
  /// 固定附加参数（支持 {args_file} 与 {plugin_dir} 占位符）。
  extra_args : Array[String]
}

///|
pub fn PluginTool::make(
  name : String,
  description : String,
  parameters_schema : String,
  command : String,
  entry~ : String = "",
  interpreter~ : String = "",
  extra_args~ : Array[String] = [],
) -> PluginTool {
  {
    name,
    description,
    parameters_schema,
    command,
    entry,
    interpreter,
    extra_args,
  }
}

///|
pub fn PluginTool::name(self : PluginTool) -> String {
  self.name
}

///|
pub fn PluginTool::description(self : PluginTool) -> String {
  self.description
}

///|
pub fn PluginTool::parameters_schema(self : PluginTool) -> String {
  self.parameters_schema
}

///|
pub fn PluginTool::command(self : PluginTool) -> String {
  self.command
}

///|
pub fn PluginTool::entry(self : PluginTool) -> String {
  self.entry
}

///|
pub fn PluginTool::interpreter(self : PluginTool) -> String {
  self.interpreter
}

///|
pub fn PluginTool::extra_args(self : PluginTool) -> Array[String] {
  self.extra_args
}

///|
pub struct Plugin {
  name : String
  description : String
  version : String
  enabled : Bool
  dir : String
  manifest_path : String
  tools : Array[PluginTool]
}

///|
pub fn Plugin::make(
  name : String,
  description : String,
  version : String,
  enabled : Bool,
  dir : String,
  manifest_path : String,
  tools : Array[PluginTool],
) -> Plugin {
  { name, description, version, enabled, dir, manifest_path, tools }
}

///|
pub fn Plugin::name(self : Plugin) -> String {
  self.name
}

///|
pub fn Plugin::description(self : Plugin) -> String {
  self.description
}

///|
pub fn Plugin::version(self : Plugin) -> String {
  self.version
}

///|
pub fn Plugin::enabled(self : Plugin) -> Bool {
  self.enabled
}

///|
pub fn Plugin::dir(self : Plugin) -> String {
  self.dir
}

///|
pub fn Plugin::manifest_path(self : Plugin) -> String {
  self.manifest_path
}

///|
pub fn Plugin::tools(self : Plugin) -> Array[PluginTool] {
  self.tools
}

///|
fn join_path(a : String, b : String) -> String {
  if a == "" {
    return b
  }
  if a.has_suffix("\\") || a.has_suffix("/") {
    a + b
  } else {
    a + "\\" + b
  }
}

///|
fn dir_of(path : String) -> String {
  let mut cut = -1
  for i, ch in path {
    if ch == '\\' || ch == '/' {
      cut = i
    }
  }
  if cut < 0 {
    "."
  } else {
path[0:cut].to_owned()
  }
}

///|
fn ascii_lower(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c : Char = ch
    let code = c.to_int()
    if code >= 65 && code <= 90 {
      sb.write_char((code + 32).unsafe_to_char())
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn jstr(o : Map[String, @json.Json], key : String) -> String {
  match o.get(key) {
    Some(@json.String(s)) => s.trim().to_owned()
    _ => ""
  }
}

///|
fn jbool(o : Map[String, @json.Json], key : String, fallback : Bool) -> Bool {
  match o.get(key) {
    Some(@json.True) => true
    Some(@json.False) => false
    _ => fallback
  }
}

///|
fn parse_tool(v : @json.Json) -> PluginTool? {
  match v {
    @json.Object(o) => {
      let name = jstr(o, "name")
      let command = jstr(o, "command")
      let entry = jstr(o, "entry")
      if name == "" || (command == "" && entry == "") {
        return None
      }
      let interpreter = jstr(o, "interpreter")
      let extra_args : Array[String] = []
      match o.get("args") {
        Some(@json.Array(items)) =>
          for item in items {
            match item {
              @json.String(s) => extra_args.push(s)
              _ => ()
            }
          }
        _ => ()
      }
      let desc = jstr(o, "description")
      let schema = match o.get("parameters") {
        Some(@json.String(s)) => s
        Some(obj) => obj.stringify()
        _ => "{\"type\":\"object\",\"properties\":{}}"
      }
      Some(
        PluginTool::make(
          name,
          desc,
          schema,
          command,
          entry~,
          interpreter~,
          extra_args~,
        ),
      )
    }
    _ => None
  }
}

///|
pub fn load_manifest(path : String) -> Plugin? {
  let content = @mooncoder.js_read_file(path)
  if content.has_prefix("ERROR") || content.trim() == "" {
    return None
  }
  let parsed : @json.Json = try @json.parse(content) catch {
    _ => return None
  }
  match parsed {
    @json.Object(o) => {
      let name = jstr(o, "name")
      if name == "" {
        return None
      }
      // 安全默认：未显式 enabled:true 的插件不自动启用（审计 P1-7）。
      let mut enabled = jbool(o, "enabled", false)
      if jbool(o, "disabled", false) {
        enabled = false
      }
      let tools : Array[PluginTool] = []
      match o.get("tools") {
        Some(@json.Array(items)) =>
          for it in items {
            match parse_tool(it) {
              Some(t) => tools.push(t)
              None => ()
            }
          }
        _ => ()
      }
      Some(
        Plugin::make(
          name,
          jstr(o, "description"),
          jstr(o, "version"),
          enabled,
          dir_of(path),
          path,
          tools,
        ),
      )
    }
    _ => None
  }
}

///|
/// Discover plugins in `<base_dir>\plugins`. Both layouts are supported:
/// - `plugins/<name>/plugin.json`
/// - `plugins/<name>.json`
pub fn discover(base_dir : String) -> Array[Plugin] {
  let out : Array[Plugin] = []
  let root = join_path(base_dir, "plugins")
  if !@mooncoder.js_path_exists(root) {
    return out
  }
  let listing = @mooncoder.js_list_dir(root)
  if listing.has_prefix("ERROR") {
    return out
  }
  for raw in listing.split("\n") {
    let entry = raw.trim().to_owned()
    if entry == "" {
      continue
    }
    let lower = ascii_lower(entry)
    let manifest = if lower.has_suffix(".json") {
      join_path(root, entry)
    } else {
      join_path(join_path(root, entry), "plugin.json")
    }
    match load_manifest(manifest) {
      Some(p) => out.push(p)
      None => ()
    }
  }
  out
}

///|
/// Merge two discovery results, deduplicating by manifest path / plugin name.
pub fn merge(a : Array[Plugin], b : Array[Plugin]) -> Array[Plugin] {
  let out : Array[Plugin] = []
  for p in a {
    out.push(p)
  }
  for p in b {
    let mut dup = false
    for q in out {
      if q.manifest_path == p.manifest_path || q.name == p.name {
        dup = true
      }
    }
    if !dup {
      out.push(p)
    }
  }
  out
}

///|
pub fn is_disabled(disabled : Array[String], name : String) -> Bool {
  let mut hit = false
  for d in disabled {
    if d == name {
      hit = true
    }
  }
  hit
}

///|
fn sanitize_tool_part(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c : Char = ch
    let code = c.to_int()
    let keep = (code >= 97 && code <= 122) ||
      (code >= 65 && code <= 90) ||
      (code >= 48 && code <= 57) ||
      code == 95
    if keep {
      sb.write_char(c)
    } else {
      sb.write_char('_')
    }
  }
  let out = sb.to_string()
  if out == "" {
    "tool"
  } else {
    out
  }
}

///|
/// Public model-facing name. Tools are namespaced as
/// `plugin_<plugin>_<tool>` unless the manifest already uses a `plugin_*` name.
pub fn tool_full_name(plugin_name : String, tool_name : String) -> String {
  let t = sanitize_tool_part(tool_name)
  if t.has_prefix("plugin_") {
    t
  } else {
    "plugin_" + sanitize_tool_part(plugin_name) + "_" + t
  }
}

///|
/// Convert enabled plugins into runtime tool definitions consumed by the core
/// tool registry.
pub fn tool_defs(
  plugins : Array[Plugin],
  disabled : Array[String],
) -> Array[@mooncoder.PluginToolDef] {
  let out : Array[@mooncoder.PluginToolDef] = []
  for p in plugins {
    if p.enabled && !is_disabled(disabled, p.name) {
      for t in p.tools {
        let full = tool_full_name(p.name, t.name)
        let desc = if t.description == "" {
          "插件工具 " + p.name + " / " + t.name
        } else {
          t.description + "（插件 " + p.name + "）"
        }
        out.push(
          @mooncoder.PluginToolDef::make(
            full,
            desc,
            t.parameters_schema,
            t.command,
            p.dir,
            entry=t.entry,
            interpreter=t.interpreter,
            extra_args=t.extra_args,
          ),
        )
      }
    }
  }
  out
}

///|
pub fn count_tools(plugins : Array[Plugin], disabled : Array[String]) -> Int {
  let mut n = 0
  for p in plugins {
    if p.enabled && !is_disabled(disabled, p.name) {
      n = n + p.tools.length()
    }
  }
  n
}

///|
let sample_readme : String =
  #|# mooncoder 插件
  #|
  #|把插件放在本目录下即可被 mooncoder 自动发现：
  #|
  #|```
  #|plugins/
  #|  hello/
  #|    plugin.json
  #|    hello.cmd
  #|```
  #|
  #|`plugin.json` 字段：
  #|
  #|- `name`：插件唯一名（必填）
  #|- `description` / `version`：说明与版本
  #|- `enabled`：默认 true；也可写 `"disabled": true`
  #|- `tools`：工具数组，每个工具包含：
  #|  - `name`：工具名（对外会自动加 `plugin_<插件名>_` 前缀）
  #|  - `description`：给模型看的说明
  #|  - `parameters`：JSON Schema 对象或字符串
  #|  - `command`：要执行的命令，可包含 `{args_file}` 与 `{plugin_dir}` 占位符
  #|  - 或结构化入口（推荐）：`entry`（相对插件目录的脚本/可执行文件）、
  #|    `interpreter`（python / node / powershell / cmd / bash / direct，空 = 按扩展名推断）、
  #|    `args`（固定参数数组，支持 `{args_file}` / `{plugin_dir}`）。
  #|    `interpreter: "direct"` 直接运行原生可执行文件（原生插件工具）。
  #|
  #|调用时，模型参数 JSON 会写入临时文件：
  #|`{args_file}` 会替换为这个文件的带引号路径；如果命令里没有该占位符，
  #|路径会自动追加到命令末尾。命令输出（stdout/stderr）作为工具结果返回。
  #|
  #|示例见 `hello/plugin.json` 与 `hello/hello.cmd`。
  #|

///|
let sample_manifest : String =
  #|{
  #|  "name": "hello",
  #|  "description": "示例插件：回显模型传入的参数 JSON",
  #|  "version": "1.0.0",
  #|  "enabled": true,
  #|  "tools": [
  #|    {
  #|      "name": "echo",
  #|      "description": "回显传入的 JSON 参数（用于验证插件链路）",
  #|      "parameters": {
  #|        "type": "object",
  #|        "properties": {
  #|          "text": { "type": "string" }
  #|        }
  #|      },
  #|      "command": "\"{plugin_dir}\\hello.cmd\""
  #|    }
  #|  ]
  #|}
  #|

///|
let sample_echo_cmd : String =
  #|@echo off
  #|chcp 65001 >nul
  #|echo [hello plugin] args:
  #|type "%~1"
  #|

///|
/// Scaffold a sample plugin under `<base_dir>\plugins`. Safe to call repeatedly
/// (existing files are left untouched). Returns a human-readable notice.
pub fn ensure_sample(base_dir : String) -> String {
  let root = join_path(base_dir, "plugins")
  @mooncoder.ensure_dir(root)
  let readme = join_path(root, "README.md")
  if !@mooncoder.js_path_exists(readme) {
    @mooncoder.js_write_file(readme, sample_readme)
  }
  let hello = join_path(root, "hello")
  @mooncoder.ensure_dir(hello)
  let manifest = join_path(hello, "plugin.json")
  if !@mooncoder.js_path_exists(manifest) {
    @mooncoder.js_write_file(manifest, sample_manifest)
  }
  let echo = join_path(hello, "hello.cmd")
  if !@mooncoder.js_path_exists(echo) {
    @mooncoder.js_write_file(echo, sample_echo_cmd)
  }
  "已创建示例插件：plugins\\hello（工具 plugin_hello_echo）"
}
