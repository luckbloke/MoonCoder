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
    Tool::make(
      "read_office_document",
      "读取 Office 文档（.docx/.xlsx/.pptx）的文本内容。参数: path (string, 文件完整路径)。只读工具。",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}",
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
/// 把模型传入的相对路径解析到当前工作目录（tool_cwd）。绝对路径原样返回。
/// 以前 list_dir(".") / read_file("src/x.mbt") 直接相对进程 cwd，
/// 启动目录与工作区不一致时会列出盘符根或错误目录。
fn resolve_tool_path(p : String) -> String {
  let path = p.trim().to_owned()
  let cwd = tool_cwd()
  if path == "" || path == "." {
    return if cwd == "" { path } else { cwd }
  }
  let n = path.length()
  let mut is_abs = false
  if n >= 2 {
    let c0 = path.code_unit_at(0).to_int()
    let c1 = path.code_unit_at(1).to_int()
    let alpha = (c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A)
    if alpha && c1 == 0x3A {
      is_abs = true
    }
  }
  if path.has_prefix("\\\\") || path.has_prefix("\\") || path.has_prefix("/") {
    is_abs = true
  }
  if is_abs || cwd == "" {
    path
  } else if cwd.has_suffix("\\") || cwd.has_suffix("/") {
    cwd + path
  } else {
    cwd + "\\" + path
  }
}

///|
fn execute_builtin_tool(call : ToolCall) -> String {
  let args = parse_args(call.arguments)
  match call.name {
    "read_file" =>
      match string_arg(args, "path") {
        Some(p) => read_file_safe(resolve_tool_path(p))
        None => "ERROR: 缺少参数 path"
      }
    "write_file" =>
      match (string_arg(args, "path"), string_arg(args, "content")) {
        (Some(p), Some(c)) => {
          let rp = resolve_tool_path(p)
          js_write_file(rp, c)
          if js_path_exists(rp) {
            "OK: 已写入 " + rp
          } else {
            "OK: 已创建 " + rp
          }
        }
        _ => "ERROR: 缺少参数 path/content"
      }
    "list_dir" =>
      match string_arg(args, "path") {
        Some(p) => {
          let rp = resolve_tool_path(p)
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
        Some(p) => if js_path_exists(resolve_tool_path(p)) { "true" } else { "false" }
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
        Some(p) => {
          let rp = resolve_tool_path(p)
          if js_path_exists(rp) {
            async_list_dir(rp)
          } else {
            "ERROR: 目录不存在: " + rp
          }
        }
        None => "ERROR: 缺少参数 path"
      }
    "read_office_document" =>
      match string_arg(args, "path") {
        Some(p) => read_office_document_impl(resolve_tool_path(p))
        None => "ERROR: 缺少参数 path"
      }
    // fast local FFI: no blocking syscall of consequence
    _ => execute_tool(call)
  }
}

///|
/// 单引号转义（PowerShell 单引号字符串内 ' 写成 ''）。
fn ps_quote(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch == '\'' {
      sb.write_string("''")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// 读取 Office 文档文本（.docx/.xlsx/.pptx）：PowerShell -EncodedCommand
/// 一次性解压提取（UTF-16LE base64 传脚本，无引号转义问题）；输出 50KB 截断。
async fn read_office_document_impl(path : String) -> String {
  let head = #|$ProgressPreference='SilentlyContinue'
  #|$ErrorActionPreference='Stop'
  #|try { Add-Type -AssemblyName System.IO.Compression.FileSystem } catch {}
  #|$p='<PATH>'
  #|$out=New-Object Text.StringBuilder
  #|try {
  #|  $zip=[IO.Compression.ZipFile]::OpenRead($p)
  #|  $ext=[IO.Path]::GetExtension($p).ToLower()
  #|  if ($ext -eq '.docx') {
  #|    $e=$zip.GetEntry('word/document.xml')
  #|    if ($e -eq $null) { Write-Output 'ERROR: 文档缺少 word/document.xml'; $zip.Dispose(); exit }
  #|    $r=New-Object IO.StreamReader($e.Open()); $xml=$r.ReadToEnd(); $r.Close()
  #|    $t=$xml -replace '</w:p>',"`n" -replace '<[^>]+>',''
  #|    $t=$t.Replace('&amp;','&').Replace('&lt;','<').Replace('&gt;','>').Replace('&quot;','"').Replace('&apos;',"'")
  #|    [void]$out.Append($t)
  #|  } elseif ($ext -eq '.pptx') {
  #|    foreach ($e in $zip.Entries) {
  #|      if ($e.FullName -like 'ppt/slides/slide*.xml') {
  #|        $r=New-Object IO.StreamReader($e.Open()); $xml=$r.ReadToEnd(); $r.Close()
  #|        $ms=[regex]::Matches($xml,'<a:t>(.*?)</a:t>')
  #|        foreach ($m in $ms) { [void]$out.Append($m.Groups[1].Value); [void]$out.Append(' ') }
  #|        [void]$out.Append("`n")
  #|      }
  #|    }
  #|  } elseif ($ext -eq '.xlsx') {
  #|    foreach ($e in $zip.Entries) {
  #|      if ($e.FullName -eq 'xl/sharedStrings.xml' -or $e.FullName -like 'xl/worksheets/sheet*.xml') {
  #|        $r=New-Object IO.StreamReader($e.Open()); $xml=$r.ReadToEnd(); $r.Close()
  #|        $ms=[regex]::Matches($xml,'<t[^>]*>(.*?)</t>')
  #|        foreach ($m in $ms) { [void]$out.Append($m.Groups[1].Value); [void]$out.Append("`n") }
  #|      }
  #|    }
  #|  } else {
  #|    Write-Output 'ERROR: 不支持的 Office 格式（仅 .docx/.xlsx/.pptx）'
  #|    $zip.Dispose()
  #|    exit
  #|  }
  #|  $zip.Dispose()
  #|  $t=$out.ToString()
  #|  if ($t.Trim() -eq '') { $t='（文档中没有可提取的文本）' }
  #|  if ($t.Length -gt 50000) { $t=$t.Substring(0,50000)+'…（截断）' }
  #|  Write-Output $t
  #|} catch {
  #|  Write-Output ('ERROR: ' + $_.Exception.Message)
  #|}
  let escaped = ps_quote(path)
  let script = head.replace(old="<PATH>", new=escaped)
  let utf16_bytes = @utf16.encode(script)
  let b64 = @base64.encode(utf16_bytes.exact_view())
  let out = async_run_command("powershell -NoProfile -EncodedCommand " + b64)
  let cut = if out.length() > 50002 { 50002 } else { out.length() }
  let trimmed = if out.length() > 50002 {
    substr_by_code(out, 0, cut) + "…"
  } else {
    out
  }
  if trimmed.has_prefix("ERROR") {
    log_append("read_office_document 失败: \{path} → \{substr_by_code(trimmed, 0, 120)}")
  } else {
    log_append("read_office_document 成功: \{path} (\{trimmed.length()} 字符)")
  }
  trimmed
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
