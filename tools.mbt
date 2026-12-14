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
    Tool::make(
      "feishu_send_text",
      "通过飞书机器人给指定会话发送文本消息（主动推送）。参数: chat_id (string, 飞书会话 ID，形如 oc_xxx), text (string)。需在「设置 → 集成」中启用飞书。",
      "{\"type\":\"object\",\"properties\":{\"chat_id\":{\"type\":\"string\"},\"text\":{\"type\":\"string\"}},\"required\":[\"chat_id\",\"text\"]}",
    ),
    Tool::make(
      "feishu_send_file",
      "通过飞书机器人给指定会话发送本地文件。参数: chat_id (string), path (string, 本地文件路径), text (string, 可选附带说明)。需在「设置 → 集成」中启用飞书。",
      "{\"type\":\"object\",\"properties\":{\"chat_id\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"},\"text\":{\"type\":\"string\"}},\"required\":[\"chat_id\",\"path\"]}",
    ),
    Tool::make(
      "weaveroa_send_text",
      "通过泛微 OA 给指定联系人发送文本消息（主动推送）。参数: to (string, 对方会话 ID / JID，形如 1234|a@weaver/mobile), text (string)。需在「设置 → 集成」中启用泛微 OA。",
      "{\"type\":\"object\",\"properties\":{\"to\":{\"type\":\"string\"},\"text\":{\"type\":\"string\"}},\"required\":[\"to\",\"text\"]}",
    ),
    Tool::make(
      "integration_send_text",
      "通过任意已启用的集成向指定会话发送文本消息。参数: platform (string, 集成 id，如 feishu / weaveroa), conversation_id (string), text (string), reply_to (string, 可选，回复目标)。",
      "{\"type\":\"object\",\"properties\":{\"platform\":{\"type\":\"string\"},\"conversation_id\":{\"type\":\"string\"},\"text\":{\"type\":\"string\"},\"reply_to\":{\"type\":\"string\"}},\"required\":[\"platform\",\"conversation_id\",\"text\"]}",
    ),
    Tool::make(
      "integration_send_file",
      "通过任意已启用的集成向指定会话发送本地文件。参数: platform (string, 集成 id), conversation_id (string), path (string, 本地文件路径), text (string, 可选说明)。平台不支持文件时返回错误说明。",
      "{\"type\":\"object\",\"properties\":{\"platform\":{\"type\":\"string\"},\"conversation_id\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"},\"text\":{\"type\":\"string\"}},\"required\":[\"platform\",\"conversation_id\",\"path\"]}",
    ),
  ]
  // 用户插件注入的额外工具（来自 plugin/ 子包发现后的 runtime 注册）
  for d in plugin_tool_defs() {
    tools.push(Tool::make(d.name, d.description, d.parameters_schema))
  }
  tools
}

///|
/// 工具白名单：空数组 = 不限制（保持 CLI / 桌面正常行为）；非空时只允许列出的
/// 工具。集成消息等「无人值守」入口必须传入受限白名单（审计 P0-1）。
pub fn tool_allowed(allowed : Array[String], name : String) -> Bool {
  if allowed.length() == 0 {
    return true
  }
  for a in allowed {
    if a == name {
      return true
    }
  }
  false
}

/// JSON `tools` array sent to the API，按白名单过滤。
pub fn encode_tools_allowed(allowed : Array[String]) -> String {
  if allowed.length() == 0 {
    return encode_tools(builtin_tools())
  }
  let picked : Array[Tool] = []
  for t in builtin_tools() {
    if tool_allowed(allowed, t.name) {
      picked.push(t)
    }
  }
  encode_tools(picked)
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
/// `workdir` 为空时退回进程级 tool_cwd（CLI 兜底）；桌面/并行执行者必须显式传入，
/// 否则多个执行者会互相覆盖全局 cwd（见审计 P0-1）。
pub fn execute_tool(call : ToolCall, workdir~ : String = "") -> String {
  match find_plugin_tool(call.name) {
    Some(def) => execute_plugin_tool(def, call.arguments)
    None => execute_builtin_tool(call, pick_cwd(workdir))
  }
}

///|
/// 把模型传入的相对路径解析到当前工作目录（tool_cwd）。绝对路径原样返回。
/// 以前 list_dir(".") / read_file("src/x.mbt") 直接相对进程 cwd，
/// 启动目录与工作区不一致时会列出盘符根或错误目录。
fn resolve_tool_path(p : String) -> String {
  resolve_tool_path_in(p, tool_cwd())
}

///|
/// 有效工作目录：显式 workdir 优先，否则进程级 tool_cwd（仅 CLI 兜底）。
fn pick_cwd(workdir : String) -> String {
  if workdir != "" {
    workdir
  } else {
    tool_cwd()
  }
}

///|
/// 路径规范化（仅用于边界比较）：统一分隔符、消解 . / ..、忽略尾分隔符。
/// 手写扫描而不用 split：split 返回 StringView，跨临时字符串使用时内容不可靠。
fn norm_path(p : String) -> String {
  let segs : Array[String] = []
  let n = p.length()
  let mut start = 0
  let mut i = 0
  while i <= n {
    let is_sep = if i == n {
      true
    } else {
      let cu = p.code_unit_at(i).to_int()
      cu == 0x5C || cu == 0x2F // '\\' 或 '/'
    }
    if is_sep {
      if i > start {
        let seg = js_substr(p, start, i - start).trim().to_owned()
        if seg == ".." {
          if segs.length() > 0 {
            let _ = segs.pop()
          }
        } else if seg != "." && seg != "" {
          segs.push(seg)
        }
      }
      start = i + 1
    }
    i = i + 1
  }
  let sb = StringBuilder()
  for idx, seg in segs {
    if idx > 0 {
      sb.write_char('\u{5C}')
    }
    sb.write_string(seg)
  }
  sb.to_string()
}

///|
/// 工作区边界：解析后的路径必须落在 root 之内（root 为空表示不限）。
/// 用于 write_file 等写操作，防止模型用 .. 或绝对路径越界写盘（审计 P1-3）。
fn path_within_root(root : String, path : String) -> Bool {
  if root == "" {
    return true
  }
  let r = norm_path(root).to_lower()
  if r == "" {
    return true
  }
  let p = norm_path(path).to_lower()
  p == r || p.has_prefix(r + "\\")
}

///|
/// 同上，但接收未解析的原始路径。
pub fn path_allowed(workdir : String, p : String) -> Bool {
  let root = pick_cwd(workdir)
  if root == "" {
    return true
  }
  path_within_root(root, resolve_tool_path_in(p, root))
}

///|
fn resolve_tool_path_in(p : String, cwd : String) -> String {
  // cwd 为空表示“未显式指定”：退回进程级 tool_cwd（CLI 兜底），
  // 避免桌面并行执行者与 CLI 行为分叉。
  let dir = if cwd != "" { cwd } else { tool_cwd() }
  let path = p.trim().to_owned()
  if path == "" || path == "." {
    return if dir == "" { path } else { dir }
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
  if is_abs || dir == "" {
    path
  } else if dir.has_suffix("\\") || dir.has_suffix("/") {
    dir + path
  } else {
    dir + "\\" + path
  }
}

///|
fn execute_builtin_tool(call : ToolCall, cwd : String) -> String {
  let args = parse_args(call.arguments)
  match call.name {
    "read_file" =>
      match string_arg(args, "path") {
        Some(p) => read_file_safe(resolve_tool_path_in(p, cwd))
        None => "ERROR: 缺少参数 path"
      }
    "write_file" =>
      match (string_arg(args, "path"), string_arg(args, "content")) {
        (Some(p), Some(c)) => {
          let rp = resolve_tool_path_in(p, cwd)
          if !path_within_root(cwd, rp) {
            "ERROR: 拒绝写入工作区之外的路径（工作区 " + cwd + "）: " + rp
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
        _ => "ERROR: 缺少参数 path/content"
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
        Some(c) => js_run_command_in(c, cwd)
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
  confirm~ : async (String, String) -> Bool = fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
  workdir~ : String = "",
  allowed_tools~ : Array[String] = [],
  sandbox_paths~ : Bool = false,
) -> String raise {
  let cwd = pick_cwd(workdir)
  // 集成/无人值守入口：先做工具白名单，再做路径边界（审计 P0-1）。
  if !tool_allowed(allowed_tools, call.name) {
    log_append("tool \{call.name} 不在允许列表，已拒绝")
    return "ERROR: 当前受限模式不允许使用工具 " + call.name
  }
  if sandbox_paths {
    if cwd == "" {
      return "ERROR: 受限模式未配置工作区，拒绝文件访问"
    }
    if call.name == "run_command" {
      return "ERROR: 受限模式禁止执行命令"
    }
    let pre_args = parse_args(call.arguments)
    let maybe_path = match call.name {
      "read_file"
      | "write_file"
      | "list_dir"
      | "path_exists"
      | "read_office_document"
      | "integration_send_file"
      | "feishu_send_file" => string_arg(pre_args, "path")
      _ => None
    }
    match maybe_path {
      Some(p) => {
        let rp = resolve_tool_path_in(p, cwd)
        if !path_within_root(cwd, rp) {
          log_append("tool \{call.name} 越界访问被拒绝: \{rp}")
          return "ERROR: 受限模式只允许访问工作区内的路径: " + rp
        }
      }
      None => ()
    }
  }
  let plugin_tool = find_plugin_tool(call.name)
  // 插件工具都是外部命令：默认按危险工具处理，必须走确认（审计 P1-7）。
  let mut is_dangerous = match plugin_tool {
    Some(_) => true
    None => false
  }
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
  match plugin_tool {
    Some(def) => return async_execute_plugin_tool(def, call.arguments)
    None => ()
  }
  let args = parse_args(call.arguments)
  match call.name {
    "run_command" =>
      match string_arg(args, "command") {
        Some(c) => async_run_command(c, cwd)
        None => "ERROR: 缺少参数 command"
      }
    "list_dir" =>
      match string_arg(args, "path") {
        Some(p) => {
          let rp = resolve_tool_path_in(p, cwd)
          if js_path_exists(rp) {
            async_list_dir(rp, cwd)
          } else {
            "ERROR: 目录不存在: " + rp
          }
        }
        None => "ERROR: 缺少参数 path"
      }
    "read_office_document" =>
      match string_arg(args, "path") {
        Some(p) => read_office_document_impl(resolve_tool_path_in(p, cwd), cwd)
        None => "ERROR: 缺少参数 path"
      }
    "feishu_send_text" =>
      match string_arg(args, "chat_id") {
        Some(chat_id) =>
          match string_arg(args, "text") {
            Some(text) => feishu_send_text_active(chat_id, text)
            None => "ERROR: 缺少参数 text"
          }
        None => "ERROR: 缺少参数 chat_id"
      }
    "feishu_send_file" =>
      match string_arg(args, "chat_id") {
        Some(chat_id) =>
          match string_arg(args, "path") {
            Some(path) => {
              let text = match string_arg(args, "text") {
                Some(t) => t
                None => ""
              }
              feishu_send_file_active(chat_id, path, text)
            }
            None => "ERROR: 缺少参数 path"
          }
        None => "ERROR: 缺少参数 chat_id"
      }
    "weaveroa_send_text" =>
      match string_arg(args, "to") {
        Some(to) =>
          match string_arg(args, "text") {
            Some(text) => weaver_send_text_active(to, text)
            None => "ERROR: 缺少参数 text"
          }
        None => "ERROR: 缺少参数 to"
      }
    "integration_send_text" =>
      match string_arg(args, "platform") {
        Some(platform) =>
          match string_arg(args, "conversation_id") {
            Some(conversation_id) =>
              match string_arg(args, "text") {
                Some(text) => {
                  let reply_to = match string_arg(args, "reply_to") {
                    Some(v) => v
                    None => ""
                  }
                  integration_send_text(platform, conversation_id, reply_to, text)
                }
                None => "ERROR: 缺少参数 text"
              }
            None => "ERROR: 缺少参数 conversation_id"
          }
        None => "ERROR: 缺少参数 platform"
      }
    "integration_send_file" =>
      match string_arg(args, "platform") {
        Some(platform) =>
          match string_arg(args, "conversation_id") {
            Some(conversation_id) =>
              match string_arg(args, "path") {
                Some(path) => {
                  let text = match string_arg(args, "text") {
                    Some(v) => v
                    None => ""
                  }
                  integration_send_file(platform, conversation_id, path, text)
                }
                None => "ERROR: 缺少参数 path"
              }
            None => "ERROR: 缺少参数 conversation_id"
          }
        None => "ERROR: 缺少参数 platform"
      }
    // fast local FFI: no blocking syscall of consequence
    _ => execute_tool(call, workdir~)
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
async fn read_office_document_impl(path : String, cwd : String) -> String {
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
  let out = async_run_command("powershell -NoProfile -EncodedCommand " + b64, cwd)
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
async fn async_run_command(cmd : String, cwd : String) -> String raise {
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
/// Directory listing via native FindFirstFileW enumeration (no shell string,
/// so paths can never be interpreted as commands). `cwd` is unused because the
/// caller already resolved `path` to an absolute path.
fn async_list_dir(path : String, _cwd : String) -> String {
  js_list_dir(path)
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
