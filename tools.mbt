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
      "读取文本文件。参数: path (string), offset (integer, 可选，起始行号，从 1 开始), limit (integer, 可选，最多读取行数，最大 2000)。省略 offset/limit 时读取全文；读取大文件或定位代码时建议指定 offset/limit，返回带行号的内容。",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"offset\":{\"type\":\"integer\",\"description\":\"起始行号（从 1 开始）\"},\"limit\":{\"type\":\"integer\",\"description\":\"最多读取的行数（默认 200，最大 2000）\"}},\"required\":[\"path\"]}",
    ),
    Tool::make(
      "write_file",
      "写入文本文件。参数: path (string), content (string), mode (string, 可选：overwrite 覆盖写入(默认) / append 追加)。修改已有文件的小段内容优先用 edit 工具；content 很长时请分块：先用 overwrite 写第一段，再用 mode=append 追加后续段落（每段 2000~3000 字符），避免单次输出被截断。",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"content\":{\"type\":\"string\"},\"mode\":{\"type\":\"string\",\"enum\":[\"overwrite\",\"append\"]}},\"required\":[\"path\",\"content\"]}",
    ),
    Tool::make(
      "edit",
      "精确替换文件中的一段文本（推荐用于修改已有文件）。参数: path (string), old_string (string, 必须与文件内容完全一致，包含空白与换行), new_string (string), replace_all (boolean, 可选，默认 false)。默认要求 old_string 在文件中唯一；出现多次时请提供更多上下文，或设置 replace_all=true。先用 read_file 确认原文。",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"old_string\":{\"type\":\"string\"},\"new_string\":{\"type\":\"string\"},\"replace_all\":{\"type\":\"boolean\",\"description\":\"true = 替换所有匹配；默认 false 要求唯一匹配\"}},\"required\":[\"path\",\"old_string\",\"new_string\"]}",
    ),
    Tool::make(
      "grep",
      "按正则表达式或字面量搜索文件内容（跨平台，不依赖 shell 引号规则）。参数: pattern (string), path (string, 可选，文件或目录，默认 \".\"), include (string, 可选，文件名 glob 过滤，如 \"*.mbt\" 或 \"*.{ts,tsx}\"), literal (boolean, 可选，默认 false，true 表示按字面量搜索), case_insensitive (boolean, 可选，默认 false), max_results (integer, 可选，默认 100，最大 1000)。返回 path:line: 内容，自动跳过 .git/node_modules/.mooncakes 等目录与二进制/超大文件。",
      "{\"type\":\"object\",\"properties\":{\"pattern\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"},\"include\":{\"type\":\"string\"},\"literal\":{\"type\":\"boolean\"},\"case_insensitive\":{\"type\":\"boolean\"},\"max_results\":{\"type\":\"integer\"}},\"required\":[\"pattern\"]}",
    ),
    Tool::make(
      "glob",
      "按 glob 模式递归查找文件。参数: pattern (string, 如 \"**/*.mbt\"、\"src/**/*.ts\"、\"*.md\"), path (string, 可选，搜索根目录，默认 \".\"), max_results (integer, 可选，默认 200，最大 2000)。支持 *、?、**，返回相对路径（/ 分隔），自动跳过 .git/node_modules/.mooncakes 等目录。",
      "{\"type\":\"object\",\"properties\":{\"pattern\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"},\"max_results\":{\"type\":\"integer\"}},\"required\":[\"pattern\"]}",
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
      "通过系统 shell 执行命令，返回退出码、分离的 stdout/stderr 与耗时。Windows 默认使用系统自带 PowerShell（-EncodedCommand 传脚本，不拼接引号，默认非交互且 stdin 为空）；POSIX 使用 /bin/sh。参数: command (string), timeout_ms (integer, 可选，默认 120000，最大 1800000), background (boolean, 可选；true 时立即返回后台作业 id，用 job_output/job_wait/job_kill 管理), shell (string, 可选：Windows 默认 powershell，可显式传 cmd 使用 cmd.exe；Linux 仅 sh)。命令不会获得交互输入，需要交互的程序请改用非交互参数或后台运行。",
      "{\"type\":\"object\",\"properties\":{\"command\":{\"type\":\"string\"},\"timeout_ms\":{\"type\":\"integer\",\"description\":\"超时毫秒数，默认 120000，最大 1800000\"},\"background\":{\"type\":\"boolean\",\"description\":\"true = 后台运行并返回作业 id\"},\"shell\":{\"type\":\"string\",\"enum\":[\"auto\",\"powershell\",\"cmd\",\"sh\"],\"description\":\"Windows 默认 powershell；可选 cmd；Linux 为 sh\"}},\"required\":[\"command\"]}",
    ),
    Tool::make(
      "run_script",
      "运行脚本文件并按扩展名自动选择解释器（.cmd/.bat→cmd，.ps1→powershell，.py→python，.js/.mjs/.cjs→node，.sh→bash，.exe/.com→直接执行），参数通过数组传递、无需手写引号。参数: path (string), args (array of string, 可选), timeout_ms (integer, 可选，默认 120000，最大 1800000), background (boolean, 可选)",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"args\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"timeout_ms\":{\"type\":\"integer\",\"description\":\"超时毫秒数，默认 120000，最大 1800000\"},\"background\":{\"type\":\"boolean\",\"description\":\"true = 后台运行并返回作业 id\"}},\"required\":[\"path\"]}",
    ),
    Tool::make(
      "job_output",
      "查看后台作业状态与输出（stdout/stderr 分离）。参数: id (string, 形如 job-1), max_chars (integer, 可选，默认 8000)",
      "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"},\"max_chars\":{\"type\":\"integer\",\"description\":\"stdout/stderr 各自最多显示的尾部字符数\"}},\"required\":[\"id\"]}",
    ),
    Tool::make(
      "job_wait",
      "等待后台作业结束（或等待超时）后返回状态与输出。参数: id (string), timeout_ms (integer, 可选，默认 30000，最大 600000)",
      "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"},\"timeout_ms\":{\"type\":\"integer\"}},\"required\":[\"id\"]}",
    ),
    Tool::make(
      "job_kill",
      "终止一个运行中的后台作业。参数: id (string)",
      "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"}},\"required\":[\"id\"]}",
    ),
    Tool::make(
      "job_list",
      "列出当前会话的后台作业及其状态。无参数。",
      "{\"type\":\"object\",\"properties\":{}}",
    ),
    Tool::make(
      "code_mode",
      "受控编排：按 JSON 计划依次调用已注册工具（自身无文件系统/进程权限，所有步骤走原有沙箱与权限确认）。参数: steps (array of {id?, tool, arguments | arguments_json}), stop_on_error (boolean, 可选，默认 true), max_steps (integer, 可选，默认 50，范围 1..200)。后续步骤可用 {{id}} 引用前面步骤的输出。",
      "{\"type\":\"object\",\"properties\":{\"steps\":{\"type\":\"array\",\"items\":{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"},\"tool\":{\"type\":\"string\"},\"arguments\":{\"type\":\"object\"},\"arguments_json\":{\"type\":\"string\"}},\"required\":[\"tool\"]}},\"stop_on_error\":{\"type\":\"boolean\"},\"max_steps\":{\"type\":\"integer\",\"description\":\"允许的最大步数，默认 50，范围 1..200\"}},\"required\":[\"steps\"]}",
    ),
    Tool::make(
      "read_office_document",
      "读取 Office 文档（.docx/.xlsx/.pptx）的文本内容。参数: path (string, 文件完整路径)。只读工具。",
      "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}",
    ),
    Tool::make(
      "system_environment",
      "只读检测本机系统环境与可用软件：返回操作系统版本/架构、当前用户、开始菜单应用、注册表卸载项中的已安装软件、PATH 中的可执行命令，以及桌面/下载/AppData Programs 与额外目录中的便携/单机可执行程序和快捷方式。可选参数: query (string, 按名称子串过滤), search_paths (array of string, 额外搜索目录，最多 4 个，递归深度 3)。用于自行发现本机可用软件/命令并决定是否使用 computer_use。",
      "{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\",\"description\":\"按名称子串过滤检测结果（不区分大小写）\"},\"search_paths\":{\"type\":\"array\",\"items\":{\"type\":\"string\"},\"description\":\"额外递归搜索 .exe/.com/.cmd/.bat/.lnk 的目录，最多 4 个，深度最多 3 层\"}}}",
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
  // computer-use：截屏 / 鼠标 / 键盘 / 窗口（Windows）。
  for t in computer_tools() {
    tools.push(t)
  }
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
pub fn execute_tool(
  call : ToolCall,
  workdir~ : String = "",
  sandbox_paths~ : Bool = true,
) -> String {
  let cwd = pick_cwd(workdir)
  let eval = evaluate_permission(
    call.name,
    call.arguments,
    cwd,
    current_user_rules(),
    current_policy_rules(),
  )
  if eval.decision == "deny" {
    log_append("tool \{call.name} 被权限规则拒绝: \{eval.reason}")
    return permission_denied_message(call.name, eval)
  }
  if eval.decision == "ask" {
    log_append("tool \{call.name} 需要确认（同步路径无法交互确认）: \{eval.reason}")
    return "ERROR: 操作 \{call.name} 需要用户确认（\{eval.reason}）；当前非交互路径无法确认"
  }
  match find_plugin_tool(call.name) {
    Some(def) => execute_plugin_tool(def, call.arguments)
    None => execute_builtin_tool(call, cwd, sandbox_paths~)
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
  let sep = if is_windows() { '\u{5C}' } else { '/' }
  for idx, seg in segs {
    if idx > 0 {
      sb.write_char(sep)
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
  let win = is_windows()
  let sep = if win { "\\" } else { "/" }
  let r = norm_path(root)
  let r = if win { r.to_lower() } else { r }
  if r == "" {
    return true
  }
  let p = norm_path(path)
  let p = if win { p.to_lower() } else { p }
  p == r || p.has_prefix(r + sep)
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
  if is_windows() && n >= 2 {
    let c0 = path.code_unit_at(0).to_int()
    let c1 = path.code_unit_at(1).to_int()
    let alpha = (c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A)
    if alpha && c1 == 0x3A {
      is_abs = true
    }
  }
  if is_windows() {
    if path.has_prefix("\\\\") || path.has_prefix("\\") || path.has_prefix("/") {
      is_abs = true
    }
  } else if path.has_prefix("/") {
    is_abs = true
  }
  if is_abs || dir == "" {
    path
  } else if dir.has_suffix("\\") || dir.has_suffix("/") {
    dir + path
  } else if is_windows() {
    dir + "\\" + path
  } else {
    dir + "/" + path
  }
}

///|
/// 参数解析：可选整数（缺省/类型不符返回 None）。
fn int_arg_opt(args : @json.Json, key : String) -> Int? {
  match args {
    @json.Object(map) =>
      match map.get(key) {
        Some(@json.Number(n, ..)) => Some(n.to_int())
        _ => None
      }
    _ => None
  }
}

///|
/// 展示用路径：位于工作区内时转为相对路径（统一 / 分隔），否则原样规范化。
fn display_tool_path(p : String, cwd : String) -> String {
  let np = norm_path(p)
  let nc = norm_path(cwd)
  let rel = if nc != "" && path_within_root(cwd, p) {
    let sep = if is_windows() { "\\" } else { "/" }
    if np == nc {
      ""
    } else {
      let base = if nc.has_suffix(sep) { nc } else { nc + sep }
      if is_windows() {
        if np.to_lower().has_prefix(base.to_lower()) {
          np[base.length():].to_owned()
        } else {
          np
        }
      } else if np.has_prefix(base) {
        np[base.length():].to_owned()
      } else {
        np
      }
    }
  } else {
    np
  }
  rel.replace_all(old="\\", new="/")
}

///|
/// 按行拆分文本（去掉行尾 \r；末尾换行不产生额外空行）。
fn split_text_lines(text : String) -> Array[String] {
  let lines : Array[String] = []
  let sb = StringBuilder()
  for ch in text {
    if ch == '\n' {
      lines.push(sb.to_string())
      sb.reset()
    } else if ch != '\r' {
      sb.write_char(ch)
    }
  }
  let last = sb.to_string()
  if last != "" || (text.length() > 0 && !text.has_suffix("\n")) {
    lines.push(last)
  }
  lines
}

///|
/// 读取文本文件；offset/limit 均未指定时返回原文，否则按行号切片返回。
fn read_file_lines(
  path : String,
  offset_opt : Int?,
  limit_opt : Int?,
) -> String {
  if !js_path_exists(path) {
    return "ERROR: 文件不存在: " + path
  }
  if js_is_dir(path) {
    return "ERROR: 路径是目录: " + path
  }
  let content = js_read_file(path)
  if offset_opt is None && limit_opt is None {
    return content
  }
  let lines = split_text_lines(content)
  let total = lines.length()
  if total == 0 {
    return "（空文件）"
  }
  let start = match offset_opt {
    Some(v) => if v < 1 { 1 } else { v }
    None => 1
  }
  let limit = match limit_opt {
    Some(v) => v.clamp(min=1, max=2000)
    None => 200
  }
  if start > total {
    return "ERROR: offset \{start} 超过文件总行数 \{total}"
  }
  let end = (start + limit - 1).clamp(min=start, max=total)
  let sb = StringBuilder()
  sb.write_string("[\{path} 行 \{start}-\{end} / 共 \{total} 行]\n")
  let mut i = start - 1
  while i < end {
    sb.write_string((i + 1).to_string())
    sb.write_string(": ")
    sb.write_string(lines[i])
    sb.write_char('\n')
    i += 1
  }
  if end < total {
    sb.write_string("…（还有 \{total - end} 行，可用 offset=\{end + 1} 继续读取）")
  }
  sb.to_string()
}

///|
fn count_text_occurrences(text : String, needle : String) -> Int {
  if needle == "" {
    return 0
  }
  let n = text.length()
  let m = needle.length()
  let mut count = 0
  let mut i = 0
  while i + m <= n {
    if text[i:i + m] == needle {
      count += 1
      i += m
    } else {
      i += 1
    }
  }
  count
}

///|
/// 替换字面量匹配；返回 (新文本, 替换次数)。
fn replace_text_occurrences(
  text : String,
  old_s : String,
  new_s : String,
  all : Bool,
) -> (String, Int) {
  let sb = StringBuilder()
  let n = text.length()
  let m = old_s.length()
  let mut pos = 0
  let mut search = 0
  let mut count = 0
  while search + m <= n {
    if text[search:search + m] == old_s {
      if pos < search {
        sb.write_string(text[pos:search].to_owned())
      }
      sb.write_string(new_s)
      search += m
      pos = search
      count += 1
      if !all {
        break
      }
    } else {
      search += 1
    }
  }
  if pos < n {
    sb.write_string(text[pos:n].to_owned())
  }
  (sb.to_string(), count)
}

///|
fn edit_file_impl(
  path : String,
  old_s : String,
  new_s : String,
  replace_all : Bool,
) -> String {
  if old_s == "" {
    return "ERROR: old_string 不能为空"
  }
  if !js_path_exists(path) {
    return "ERROR: 文件不存在: " + path
  }
  if js_is_dir(path) {
    return "ERROR: 路径是目录: " + path
  }
  let content = js_read_file(path)
  if content.has_prefix("ERROR: 无法读取文件") {
    return content
  }
  let mut old_use = old_s
  let mut new_use = new_s
  let mut count = count_text_occurrences(content, old_use)
  // Windows 文件常见 CRLF，而模型从 read_file 行切片看到的是 LF。
  // 精确匹配失败时按文件行尾回退一次，替换文本也保持相同行尾。
  if count == 0 && old_s.contains("\n") && !old_s.contains("\r\n") &&
    content.contains("\r\n") {
    let alt_old = old_s.replace_all(old="\n", new="\r\n")
    let alt_count = count_text_occurrences(content, alt_old)
    if alt_count > 0 {
      old_use = alt_old
      new_use = new_s
        .replace_all(old="\r\n", new="\n")
        .replace_all(old="\n", new="\r\n")
      count = alt_count
    }
  }
  if count == 0 {
    return "ERROR: 未找到 old_string（请先用 read_file 确认原文，包含空白与换行）"
  }
  if count > 1 && !replace_all {
    return "ERROR: old_string 在文件中出现 \{count} 次，请提供更多上下文使其唯一，或设置 replace_all=true"
  }
  let (updated, replaced) = replace_text_occurrences(content, old_use, new_use, replace_all)
  if !js_write_file_ok(path, updated) {
    return "ERROR: 写入失败: " + path
  }
  "OK: 已修改 \{path}（替换 \{replaced} 处）"
}

///|
fn basename_of_path(p : String) -> String {
  let n = p.length()
  let mut start = 0
  let mut i = 0
  while i < n {
    let c = p.code_unit_at(i).to_int()
    if c == 0x2F || c == 0x5C {
      start = i + 1
    }
    i += 1
  }
  if start < n {
    p[start:n].to_owned()
  } else {
    p
  }
}

///|
fn normalize_glob_pattern(pattern : String) -> String {
  let mut p = pattern.trim().to_owned().replace_all(old="\\", new="/")
  while p.has_prefix("./") {
    p = p[2:].to_owned()
  }
  p
}

///|
fn is_regex_meta_code(c : Int) -> Bool {
  c == 0x5C || // \
  c == 0x2E || // .
  c == 0x2B || // +
  c == 0x28 || // (
  c == 0x29 || // )
  c == 0x7C || // |
  c == 0x5E || // ^
  c == 0x24 || // $
  c == 0x5B || // [
  c == 0x5D || // ]
  c == 0x7D // }
}

///|
/// 把 glob 片段转换为正则表达式源码（支持 *、?、**、{a,b}）。
fn glob_fragment_to_regex(pat : String) -> String {
  let sb = StringBuilder()
  let n = pat.length()
  let mut i = 0
  while i < n {
    let c = pat.code_unit_at(i).to_int()
    if c == 0x2A {
      // '*'
      if i + 1 < n && pat.code_unit_at(i + 1).to_int() == 0x2A {
        // '**'
        if i + 2 < n && pat.code_unit_at(i + 2).to_int() == 0x2F {
          sb.write_string("(?:.*/)?")
          i += 3
        } else {
          sb.write_string(".*")
          i += 2
        }
      } else {
        sb.write_string("[^/]*")
        i += 1
      }
    } else if c == 0x3F {
      // '?'
      sb.write_string("[^/]")
      i += 1
    } else if c == 0x7B {
      // '{a,b}'
      let mut depth = 1
      let mut j = i + 1
      let mut found = -1
      while j < n {
        let cj = pat.code_unit_at(j).to_int()
        if cj == 0x7B {
          depth += 1
        } else if cj == 0x7D {
          depth -= 1
          if depth == 0 {
            found = j
            break
          }
        }
        j += 1
      }
      if found >= 0 {
        let inner = pat[i + 1:found].to_owned()
        let alts : Array[String] = []
        let ab = StringBuilder()
        let mut ad = 0
        let mut k = 0
        let in_len = inner.length()
        while k < in_len {
          let ck = inner.code_unit_at(k).to_int()
          if ck == 0x7B {
            ad += 1
            ab.write_char('{')
          } else if ck == 0x7D {
            ad -= 1
            ab.write_char('}')
          } else if ck == 0x2C && ad == 0 {
            alts.push(ab.to_string())
            ab.reset()
          } else {
            ab.write_char(inner.code_unit_at(k).unsafe_to_char())
          }
          k += 1
        }
        alts.push(ab.to_string())
        sb.write_string("(?:")
        for idx, alt in alts {
          if idx > 0 {
            sb.write_char('|')
          }
          sb.write_string(glob_fragment_to_regex(alt))
        }
        sb.write_char(')')
        i = found + 1
      } else {
        sb.write_string("\\{")
        i += 1
      }
    } else if is_regex_meta_code(c) {
      sb.write_char('\\')
      sb.write_char(pat.code_unit_at(i).unsafe_to_char())
      i += 1
    } else {
      sb.write_char(pat.code_unit_at(i).unsafe_to_char())
      i += 1
    }
  }
  sb.to_string()
}

///|
/// 编译 glob 模式；返回 (正则, 是否只匹配文件名)。模式无 / 时只匹配 basename。
fn compile_glob(pattern : String) -> (@string.Regex?, Bool) {
  let pat = normalize_glob_pattern(pattern)
  let basename_only = !pat.contains("/")
  let src = "^(?:" + glob_fragment_to_regex(pat) + ")$"
  let rx = try @string.Regex::Regex(src[:]) catch {
    _ => return (None, basename_only)
  }
  (Some(rx), basename_only)
}

///|
fn is_ignored_dir_name(name : String) -> Bool {
  match name.to_lower() {
    ".git"
    | ".hg"
    | ".svn"
    | ".mooncakes"
    | ".mooncoder"
    | "node_modules"
    | "__pycache__"
    | ".venv"
    | "venv"
    | "target"
    | "dist"
    | "build"
    | "_build"
    | ".next"
    | ".cache"
    | "vendor" => true
    _ => false
  }
}

///|
/// 递归收集文件相对路径（/ 分隔）；跳过常见依赖/构建目录，带深度与数量上限。
fn collect_files(root : String, max_files : Int) -> Array[String] {
  let out : Array[String] = []
  let stack_abs : Array[String] = [root]
  let stack_rel : Array[String] = [""]
  let stack_depth : Array[Int] = [0]
  while stack_abs.length() > 0 && out.length() < max_files {
    let idx = stack_abs.length() - 1
    let dir = stack_abs[idx]
    let rel = stack_rel[idx]
    let depth = stack_depth[idx]
    ignore(stack_abs.pop())
    ignore(stack_rel.pop())
    ignore(stack_depth.pop())
    let listing = js_list_dir(dir)
    if listing.has_prefix("ERROR: 目录不存在或无法读取") {
      continue
    }
    for entry in listing.split("\n") {
      let name = entry.to_owned().trim().to_owned()
      if name == "" || name == "." || name == ".." {
        continue
      }
      let full = join_path(dir, name)
      let rel_path = if rel == "" { name } else { rel + "/" + name }
      if js_is_dir(full) {
        if depth < 20 && !is_ignored_dir_name(name) {
          stack_abs.push(full)
          stack_rel.push(rel_path)
          stack_depth.push(depth + 1)
        }
      } else {
        out.push(rel_path)
        if out.length() >= max_files {
          break
        }
      }
    }
  }
  out
}

///|
fn glob_impl(
  pattern : String,
  search_path : String,
  max_results : Int,
  cwd : String,
) -> String {
  if pattern.trim() == "" {
    return "ERROR: 缺少参数 pattern"
  }
  let root = resolve_tool_path_in(search_path, cwd)
  if !js_path_exists(root) {
    return "ERROR: 路径不存在: " + root
  }
  if !js_is_dir(root) {
    return "ERROR: 路径不是目录: " + root
  }
  let (rx_opt, basename_only) = compile_glob(pattern)
  let rx = match rx_opt {
    Some(r) => r
    None => return "ERROR: glob 模式无效: " + pattern
  }
  let files = collect_files(root, 20000)
  let matches : Array[String] = []
  let mut total = 0
  for rel in files {
    let target = if basename_only { basename_of_path(rel) } else { rel }
    if rx.execute(target[:]) is Some(_) {
      total += 1
      if matches.length() < max_results {
        matches.push(display_tool_path(join_path(root, rel), cwd))
      }
    }
  }
  if matches.length() == 0 {
    return "未找到匹配文件（模式 \{pattern}）"
  }
  let sb = StringBuilder()
  for idx, m in matches {
    if idx > 0 {
      sb.write_char('\n')
    }
    sb.write_string(m)
  }
  if total > matches.length() {
    sb.write_string(
      "\n…（共找到 \{total} 个，仅显示前 \{matches.length()} 个，可用 max_results 调整）",
    )
  }
  sb.to_string()
}

///|
fn grep_impl(
  pattern : String,
  search_path : String,
  include_glob : String,
  literal : Bool,
  case_insensitive : Bool,
  max_results : Int,
  cwd : String,
) -> String {
  if pattern == "" {
    return "ERROR: 缺少参数 pattern"
  }
  let mut regex_opt : @string.Regex? = None
  if !literal {
    let pat_expr = if case_insensitive { "(?i:" + pattern + ")" } else { pattern }
    let compiled : Result[@string.Regex, String] = try {
      Ok(@string.Regex::Regex(pat_expr[:]))
    } catch {
      e => Err("\{e}")
    }
    match compiled {
      Ok(r) => regex_opt = Some(r)
      Err(msg) => return "ERROR: 正则表达式无效: " + msg
    }
  }
  let line_match : (String) -> Bool = if literal {
    if case_insensitive {
      let lp = pattern.to_lower()
      fn(line) { line.to_lower().contains(lp) }
    } else {
      let p0 = pattern
      fn(line) { line.contains(p0) }
    }
  } else {
    let rx = match regex_opt {
      Some(r) => r
      None => return "ERROR: 正则表达式无效"
    }
    fn(line) { rx.execute(line[:]) is Some(_) }
  }
  let inc_pat = include_glob.trim().to_owned()
  let mut include_rx : @string.Regex? = None
  let mut include_basename = false
  if inc_pat != "" {
    let (rx_opt, basename_only) = compile_glob(inc_pat)
    include_basename = basename_only
    include_rx = match rx_opt {
      Some(r) => Some(r)
      None => return "ERROR: include glob 模式无效: " + include_glob
    }
  }
  let include_ok = fn(rel_path : String) -> Bool {
    match include_rx {
      None => true
      Some(rx) => {
        let target = if include_basename {
          basename_of_path(rel_path)
        } else {
          rel_path
        }
        rx.execute(target[:]) is Some(_)
      }
    }
  }
  let target = resolve_tool_path_in(search_path, cwd)
  if !js_path_exists(target) {
    return "ERROR: 路径不存在: " + target
  }
  let full_files : Array[String] = []
  if js_is_dir(target) {
    for rel in collect_files(target, 5000) {
      if include_ok(rel) {
        full_files.push(join_path(target, rel))
      }
    }
  } else if include_ok(basename_of_path(target)) {
    full_files.push(target)
  }
  let results : Array[String] = []
  let mut hit_limit = false
  for full in full_files {
    if results.length() >= max_results {
      hit_limit = true
      break
    }
    if js_path_size(full) > 2 * 1024 * 1024 {
      continue
    }
    let content = js_read_file(full)
    if content == "" || content.has_prefix("ERROR: 无法读取文件") ||
      content.contains("\u{0000}") {
      continue
    }
    let shown = display_tool_path(full, cwd)
    let lines = split_text_lines(content)
    let mut line_idx = 0
    for line in lines {
      line_idx += 1
      if line_match(line) {
        if results.length() >= max_results {
          hit_limit = true
          break
        }
        let clipped = if line.length() > 400 {
          substr_by_code(line, 0, 400) + "…"
        } else {
          line
        }
        results.push(shown + ":" + line_idx.to_string() + ": " + clipped)
      }
    }
    if hit_limit {
      break
    }
  }
  if results.length() == 0 {
    return "未找到匹配项（模式 \{pattern}）"
  }
  let sb = StringBuilder()
  for idx, r in results {
    if idx > 0 {
      sb.write_char('\n')
    }
    sb.write_string(r)
  }
  if hit_limit {
    sb.write_string(
      "\n…（结果已达到 max_results=\{max_results} 上限，可能还有更多匹配）",
    )
  }
  sb.to_string()
}

///|
fn execute_builtin_tool(call : ToolCall, cwd : String, sandbox_paths~ : Bool = true) -> String {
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
    "code_mode" => execute_code_mode_sync(call.arguments, cwd, sandbox_paths~)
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
  rules~ : Array[PermissionRule] = [],
  policy_rules~ : Array[PermissionRule] = [],
  should_stop~ : () -> Bool = fn() { false },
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
    let pre_args = parse_args(call.arguments)
    let maybe_path = match call.name {
      "read_file"
      | "write_file"
      | "edit"
      | "grep"
      | "glob"
      | "run_script"
      | "list_dir"
      | "path_exists"
      | "read_office_document"
      | "integration_send_file"
      | "feishu_send_file" => string_arg(pre_args, "path")
      _ => None
    }
    let maybe_path = if maybe_path is None &&
      (call.name == "grep" || call.name == "glob") {
      Some(".")
    } else {
      maybe_path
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
  // 权限规则：用户规则 + 组织 Policies（Policies 只收紧）。
  let use_global = rules.length() == 0 && policy_rules.length() == 0
  let eff_rules = if use_global { current_user_rules() } else { rules }
  let eff_policy = if use_global { current_policy_rules() } else { policy_rules }
  let perm_eval = evaluate_permission(
    call.name,
    call.arguments,
    cwd,
    eff_rules,
    eff_policy,
  )
  if perm_eval.decision == "deny" {
    log_append("tool \{call.name} 被权限规则拒绝: \{perm_eval.reason}")
    return permission_denied_message(call.name, perm_eval)
  }
  let plugin_tool = find_plugin_tool(call.name)
  // 插件工具都是外部命令：默认按危险工具处理，必须走确认（审计 P1-7）。
  // computer-use 会操作真实桌面（点击/输入），run_script 会执行脚本，
  // 二者同样始终按危险工具处理（完全权限模式下由确认回调直接放行）。
  let mut is_dangerous = match plugin_tool {
    Some(_) => true
    None => is_computer_tool(call.name) || call.name == "run_script"
  }
  for d in dangerous {
    if call.name == d || (call.name == "edit" && d == "write_file") {
      is_dangerous = true
    }
  }
  // 规则覆盖默认危险判定：allow 跳过确认；ask 强制确认；deny 已在上方拒绝。
  if perm_eval.decision == "allow" {
    is_dangerous = false
  } else if perm_eval.decision == "ask" {
    is_dangerous = true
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
                    let r = exec_shell_async(c, cwd~, timeout_ms=ms, shell=shell_arg)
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
        Some(p) => run_script_async(p, args, cwd, sandbox_paths~)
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
          job_wait_text_async(id, timeout_ms=ms, should_stop~)
        }
        None => "ERROR: 缺少参数 id"
      }
    "job_kill" =>
      match string_arg(args, "id") {
        Some(id) => job_kill_text(id)
        None => "ERROR: 缺少参数 id"
      }
    "job_list" => job_list_text()
    "code_mode" =>
      execute_code_mode_async(
        call.arguments,
        confirm~,
        dangerous~,
        workdir~,
        allowed_tools~,
        sandbox_paths~,
        rules=eff_rules,
        policy_rules=eff_policy,
        should_stop~,
      )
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
    "system_environment" =>
      match parse_string_array_arg(args, "search_paths") {
        Ok(paths) => {
          let query = match string_arg(args, "query") {
            Some(q) => q
            None => ""
          }
          system_environment_async(cwd, query, paths)
        }
        Err(msg) => "ERROR: " + msg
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
    _ =>
      if is_computer_tool(call.name) {
        computer_execute_async(call, cwd)
      } else {
        // 直接走 builtin，避免再次做规则判定（规则允许不应被同步路径的 ask 拦下）。
        execute_builtin_tool(call, cwd, sandbox_paths~)
      }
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
  let out = if !is_windows() {
    let py = #|import sys,zipfile,re,html,os
    #|p=sys.argv[1]
    #|ext=os.path.splitext(p)[1].lower()
    #|try:
    #|  z=zipfile.ZipFile(p)
    #|  out=[]
    #|  if ext==".docx":
    #|    try: xml=z.read("word/document.xml").decode("utf-8","replace")
    #|    except KeyError:
    #|      print("ERROR: 文档缺少 word/document.xml"); sys.exit(0)
    #|    for para in xml.split("</w:p>"):
    #|      out.append(html.unescape(re.sub(r"<[^>]+>","",para)))
    #|    out="\n".join(out)
    #|  elif ext==".pptx":
    #|    names=sorted([n for n in z.namelist() if n.startswith("ppt/slides/slide") and n.endswith(".xml")])
    #|    parts=[]
    #|    for n in names:
    #|      xml=z.read(n).decode("utf-8","replace")
    #|      parts.append(" ".join(html.unescape(m) for m in re.findall(r"<a:t>(.*?)</a:t>",xml,re.S)))
    #|    out="\n".join(parts)
    #|  elif ext==".xlsx":
    #|    parts=[]
    #|    for n in z.namelist():
    #|      if n=="xl/sharedStrings.xml" or (n.startswith("xl/worksheets/sheet") and n.endswith(".xml")):
    #|        xml=z.read(n).decode("utf-8","replace")
    #|        for m in re.findall(r"<t[^>]*>(.*?)</t>",xml,re.S): parts.append(html.unescape(m))
    #|    out="\n".join(parts)
    #|  else:
    #|    print("ERROR: 不支持的 Office 格式（仅 .docx/.xlsx/.pptx）"); sys.exit(0)
    #|  z.close()
    #|  if not out.strip(): out="（文档中没有可提取的文本）"
    #|  if len(out)>50000: out=out[:50000]+"…（截断）"
    #|  print(out)
    #|except Exception as e:
    #|  print("ERROR: "+str(e))
    let b64 = @base64.encode(@utf8.encode(py).exact_view())
    let sh = "python3 -c 'import base64;" +
      "exec(base64.b64decode(\"" +
      b64 +
      "\"))' " +
      sh_quote_arg(path)
    async_run_command(sh, cwd)
  } else {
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
  let r = exec_powershell_async(script, cwd~, timeout_ms=120000)
  if r.timed_out {
    "ERROR: 命令执行超时（120 秒）"
  } else if r.spawn_error != "" {
    "ERROR: " + r.spawn_error
  } else {
    r.combined().trim().to_owned()
  }
  }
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
/// 旧接口：返回合并后的纯文本输出（供 Office 读取 / computer-use / 插件复用），
/// 超时与失败文案保持原样；新工具路径直接用 `exec_shell_async` + `render_exec_result`。
async fn async_run_command(
  cmd : String,
  cwd : String,
  shell~ : String = "auto",
) -> String raise {
  log_append("tool 命令开始: \{cmd}")
  let r = exec_shell_async(cmd, cwd~, timeout_ms=120000, shell~)
  if r.timed_out {
    log_append("tool 命令超时(120s): \{cmd}")
    return "ERROR: 命令执行超时（120 秒）"
  }
  if r.spawn_error != "" {
    return "ERROR: " + r.spawn_error
  }
  let combined = r.combined().trim().to_owned()
  log_append("tool 命令结束 (exit=\{r.exit_code}, \{combined.length()} 字符)")
  combined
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
  let gbk = gbk_decode(b)
  if gbk != "" { gbk } else { lossy }
}

fn gbk_decode(b : Bytes) -> String {
  let src = b.to_fixedarray()
  if src.length() == 0 {
    return ""
  }
  let cap = src.length() * 3 + 16
  let out : FixedArray[Byte] = FixedArray::make(cap, b'\x00')
  let n = c_gbk_decode(src, src.length(), out, cap)
  if n <= 0 {
    return bytes_to_string(b)
  }
  bytes_to_string(bytes_from_prefix(out, n))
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
