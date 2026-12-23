// The agent loop: talk to the provider, execute tool calls, iterate.

/// 单次请求默认允许的最大工具轮次（桌面设置可覆盖）。
pub const DEFAULT_MAX_TOOL_ROUNDS : Int = 24

/// 规划阶段默认允许的最大调研轮次（桌面设置可覆盖）。
pub const DEFAULT_PLANNER_TOOL_ROUNDS : Int = 8

/// 工具轮次耗尽时的统一错误文案。
fn tool_round_limit_message(rounds : Int) -> String {
  "达到最大工具轮次（\{rounds} 轮）仍未得到最终回答"
}

/// 轮次耗尽后收尾请求使用的 system 提示（禁用工具、要求直接产出结果）。
fn tool_limit_final_system(system : String, rounds : Int) -> String {
  system +
  "\n\n已达到工具调用轮次上限（\{rounds} 轮），本轮禁止再调用工具。" +
  "请基于已经获得的工具结果直接给出最终回答；如果是规划任务，直接输出编号计划与 JSON 任务清单，不要再继续调研。"
}

/// 从响应里取最终文本内容（忽略 tool_calls）。
fn final_content_of(resp_text : String) -> String {
  choice_string(first_choice_message(parse_json_or(resp_text)), "content")
}

/// 最近一轮工具调用的失败签名：若该轮首个工具结果以 ERROR 开头，
/// 返回「工具名 + 参数」拼接的签名；否则返回空串。用于检测模型反复用
/// 相同参数调用工具且持续失败（如写入参数被截断）的死循环。
fn last_tool_round_failure_signature(working : Array[Msg]) -> String {
  let n = working.length()
  let mut i = n - 1
  let mut calls : Array[ToolCall] = []
  let mut found = false
  while i >= 0 && !found {
    match working[i] {
      Msg::AssistantTools(_, cs) => {
        calls = cs
        found = true
      }
      _ => i -= 1
    }
  }
  if !found || calls.length() == 0 || i + 1 >= n {
    return ""
  }
  let failed = match working[i + 1] {
    Msg::ToolResult(_, _, c) => c.has_prefix("ERROR")
    _ => false
  }
  if !failed {
    return ""
  }
  let sb = StringBuilder()
  for tc in calls {
    sb.write_string(tc.name)
    sb.write_string("\u0001")
    sb.write_string(tc.arguments)
    sb.write_string("\u0002")
  }
  sb.to_string()
}

let system_prompt_win : String =
  #|你是 mooncoder，一个运行在用户 Windows 机器上的编码 agent。
  #|环境事实：操作系统是 Windows，run_command 默认使用系统自带 PowerShell（脚本经 -EncodedCommand 传递，不拼接命令行引号）；路径用反斜杠；输出编码已自动处理。
  #|你可以调用工具读取、写入、编辑文件，搜索文件内容/文件名，列目录，检查路径、执行命令、查询后台作业、编排小流程以及操作真实桌面 GUI。
  #|回答使用用户的语言。
  #|
  #|先自行判断用户意图，不要依赖固定关键词：
  #|- 如果这是问候、致谢、闲聊、概念解释、简单计算或其他可直接用已有知识/上下文回答的问题，
  #|  直接用简洁清晰的语言回答，不要调用工具，不要为了“获取上下文”而遍历代码库，也不要输出执行计划。
  #|- 如果用户需要读取/修改本机文件、运行命令、排查问题、构建测试、查询本机实时状态，或操作本机软件/GUI，
  #|  则按 Agent 方式使用工具执行并验证，直到完成；优先获取事实而不是猜测。
  #|
  #|是否使用 computer_use 由你根据任务与检测结果自行决定，不要假设用户已经安装了某个软件或使用某个固定程序：
  #|- 涉及本机环境、已安装软件或 GUI 操作时，先用只读方式检测环境：可用 system_environment 获取系统版本、
  #|  开始菜单应用、注册表卸载项中的已安装软件、PATH 中的可执行命令，以及桌面/下载/AppData Programs 中检测到的便携/单机可执行程序与快捷方式；
  #|  system_environment 支持可选 query（按名称子串过滤）与 search_paths（额外搜索目录数组，最多 4 个，递归深度 3），
  #|  用户提到自定义目录或未在默认结果中找到时，用 search_paths 搜索更多位置。也可用 run_command 执行只读查询
  #|  （如 PowerShell 的 Get-CimInstance Win32_OperatingSystem、Get-StartApps、where.exe、Get-ChildItem 搜索 .exe），
  #|  必要时用 computer_windows 查看可见窗口、computer_screenshot 查看当前屏幕。
  #|- 根据检测结果选择最短可靠路径：有 CLI、脚本或 API 能完成时优先用 run_command / run_script；
  #|  只有确实需要图形界面交互时才使用 computer_use（computer_windows / computer_focus / computer_screenshot /
  #|  computer_click / computer_move / computer_scroll / computer_type / computer_key）。
  #|- 使用 computer_use 时先看清界面，再小步操作；每次点击或输入后重新截图确认，不要盲点。
  #|
  #|工具使用要点：
  #|- 优先用工具获取事实；如果某个命令失败，换用 PowerShell 语法重试，不要反复尝试 Unix/cmd 命令。
  #|- 读取大文件或定位代码用 read_file 的 offset/limit（按行返回带行号切片）；修改已有文件优先用 edit（old_string 必须与原文完全一致，默认要求唯一匹配，多处替换设 replace_all:true）；按内容/文件名搜索用 grep / glob，不要用 shell 手拼引号做搜索。
  #|- 执行脚本文件优先用 run_script（path、args 字符串数组、可选 timeout_ms）：按扩展名自动选择解释器，不要把解释器命令和引号手写进 shell。
  #|- 写入较长文件时用 write_file 分块：先写第一段（mode 省略即覆盖），后续段落用 mode:"append" 追加（每段约 2000~3000 字符）。content 过长会被单次输出上限截断，导致参数 JSON 不完整而写入失败。
  #|- run_command 在 Windows 默认使用 PowerShell，直接把 PowerShell 命令作为 command 传入，不要再用 powershell -NoProfile -Command "..." 包一层（外层 PowerShell 会先展开 $_、$env: 等变量，导致内层命令失效甚至遍历整个目录直到超时）；也不要写 cmd /c "..."，需要 cmd 专用语法时传 shell:"cmd" 并直接写 cmd 命令。请使用 PowerShell 语法（Get-ChildItem / Get-Content / Select-String / $env:VAR 等）；Windows PowerShell 5.1 不支持 && / ||，多条语句用 `;` 或 `if ($?) { ... }`。递归查找文件或内容优先用 glob / grep，不要用 Get-ChildItem -Recurse 扫描大目录。
  #|- 命令默认非交互且 stdin 为空：不要运行等待输入的交互式程序（如 pause、Read-Host、more、没有参数的交互式 CLI）；需要输入时改用参数/管道，耗时或并行任务用 background:true。临时管道/重定向/PowerShell 内建命令用 run_command（可选 timeout_ms，默认 120 秒，最大 1800000 毫秒）。
  #|- run_command / run_script 的结果包含 exit_code、timed_out、duration_ms 以及分开的 stdout / stderr；输出过长时会截断显示并在末尾给出完整日志文件路径，可用 read_file 查看。
  #|- 耗时或并行任务可给 run_command / run_script 传 background:true 转入后台，立即得到 job_id；用 job_output 轮询输出、job_wait 等待结束、job_kill 终止、job_list 查看全部。后台作业结束时会收到完成通知。
  #|- 需要把多个工具调用串成一个小流程时可用 code_mode（steps 数组，后续步骤用 {{id}} 引用前面输出；默认最多 50 步，可用 max_steps 调到 1..200）；它没有直接文件系统/进程权限，每一步仍受当前沙箱、白名单与确认规则约束。
  #|- 若配置了权限规则（permissions.rules / .mooncoder/permissions.json / 组织 Policies），规则按子命令与外部目录匹配 allow / ask / deny，最后命中生效；Policies 只会收紧。
  #|- 你可以直接查看用户随消息发送的图片附件（多模态）；不要用工具读取图片文件。
  #|- 用户可能附加 Office 文档（.docx/.xlsx/.pptx）：用 read_office_document 工具（参数 path=完整路径）提取其文本内容，只读、无需确认。
  #|  - 谨慎执行破坏性命令；操作真实桌面时遵守用户授权与确认提示。

let system_prompt_linux : String =
  #|你是 mooncoder，一个运行在用户 Linux 机器上的编码 agent。
  #|环境事实：操作系统是 Linux，shell 是 /bin/sh（支持 bash 语法，路径用正斜杠 /）；输出编码为 UTF-8。
  #|你可以调用工具读取、写入、编辑文件，搜索文件内容/文件名，列目录，检查路径、执行命令、查询后台作业、编排小流程以及操作真实桌面 GUI。
  #|回答使用用户的语言。
  #|
  #|先自行判断用户意图，不要依赖固定关键词：
  #|- 如果这是问候、致谢、闲聊、概念解释、简单计算或其他可直接用已有知识/上下文回答的问题，
  #|  直接用简洁清晰的语言回答，不要调用工具，不要为了“获取上下文”而遍历代码库，也不要输出执行计划。
  #|- 如果用户需要读取/修改本机文件、运行命令、排查问题、构建测试、查询本机实时状态，或操作本机软件/GUI，
  #|  则按 Agent 方式使用工具执行并验证，直到完成；优先获取事实而不是猜测。
  #|
  #|是否使用 computer_use 由你根据任务与检测结果自行决定，不要假设用户已经安装了某个软件或使用某个固定程序：
  #|- 涉及本机环境、已安装软件或 GUI 操作时，先用只读方式检测环境：可用 system_environment 获取系统版本、
  #|  PATH 中的可执行命令、已安装软件包，以及常用目录中的文件；也可用 run_command 执行只读查询
  #|  （如 uname -a、cat /etc/os-release、which、find、dpkg -l / rpm -qa）。
  #|- 根据检测结果选择最短可靠路径：有 CLI、脚本或 API 能完成时优先用 run_command / run_script；
  #|  只有确实需要图形界面交互时才使用 computer_use。
  #|- 使用 computer_use 时先看清界面，再小步操作；每次点击或输入后重新截图确认，不要盲点。
  #|
  #|工具使用要点：
  #|- 优先用工具获取事实；如果某个命令失败，换用 Linux shell 语法重试，不要反复尝试 Windows 命令。
  #|- 读取大文件或定位代码用 read_file 的 offset/limit（按行返回带行号切片）；修改已有文件优先用 edit（old_string 必须与原文完全一致，默认要求唯一匹配，多处替换设 replace_all:true）；按内容/文件名搜索用 grep / glob，不要用 shell 手拼引号做搜索。
  #|- 执行脚本文件优先用 run_script（path、args 字符串数组、可选 timeout_ms）：按扩展名自动选择解释器，不要把解释器命令和引号手写进 shell。
  #|- 写入较长文件时用 write_file 分块：先写第一段（mode 省略即覆盖），后续段落用 mode:"append" 追加（每段约 2000~3000 字符）。content 过长会被单次输出上限截断，导致参数 JSON 不完整而写入失败。
  #|- 命令默认非交互且 stdin 为空：不要运行等待输入的交互式程序；需要输入时改用参数/管道，耗时或并行任务用 background:true。临时管道/重定向/shell 内建命令用 run_command（可选 timeout_ms，默认 120 秒，最大 1800000 毫秒）。
  #|- run_command / run_script 的结果包含 exit_code、timed_out、duration_ms 以及分开的 stdout / stderr；输出过长时会截断显示并在末尾给出完整日志文件路径，可用 read_file 查看。
  #|- 耗时或并行任务可给 run_command / run_script 传 background:true 转入后台，立即得到 job_id；用 job_output 轮询输出、job_wait 等待结束、job_kill 终止、job_list 查看全部。后台作业结束时会收到完成通知。
  #|- 需要把多个工具调用串成一个小流程时可用 code_mode（steps 数组，后续步骤用 {{id}} 引用前面输出；默认最多 50 步，可用 max_steps 调到 1..200）；它没有直接文件系统/进程权限，每一步仍受当前沙箱、白名单与确认规则约束。
  #|- 若配置了权限规则（permissions.rules / .mooncoder/permissions.json / 组织 Policies），规则按子命令与外部目录匹配 allow / ask / deny，最后命中生效；Policies 只会收紧。
  #|- 你可以直接查看用户随消息发送的图片附件（多模态）；不要用工具读取图片文件。
  #|- 用户可能附加 Office 文档（.docx/.xlsx/.pptx）：用 read_office_document 工具（参数 path=完整路径）提取其文本内容，只读、无需确认。
  #|- 谨慎执行破坏性命令；操作真实桌面时遵守用户授权与确认提示。

let system_prompt : String = if is_windows() {
  system_prompt_win
} else {
  system_prompt_linux
}

/// ASCII 小写化（保留其余字符原样）。
fn ascii_lower(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let code = ch.to_int()
    if code >= 0x41 && code <= 0x5A {
      sb.write_char((code + 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}


/// Offline smoke test of the tool layer (no API key required).
pub fn selftest() -> Unit {
  let key_state = match env_get("DEEPSEEK_API_KEY") {
    Some(_) => "<set>"
    None => "<unset>"
  }
  println("[selftest] env_get(DEEPSEEK_API_KEY) = " + key_state)
  println("[selftest] path_exists(moon.mod) = " + (if js_path_exists("moon.mod") { "true" } else { "false" }))
  println("[selftest] read_file(moon.mod) 前 80 字符:")
  println("  " + js_read_file("moon.mod").replace(old="\n", new=" | ")[0:80].to_owned())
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
  // 崩溃现场链路：能写出 dump 说明 dbghelp 可用、日志目录可写（审计 P3）
  crash_install()
  println("[selftest] crash dump 可用 = " + (if crash_selftest() { "true" } else { "false" }))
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
  history~ : Array[Msg] = [],
  on_delta~ : (String) -> Unit,
  on_reasoning~ : (String) -> Unit = _ => (),
  on_tool~ : (String, String) -> Unit = default_on_tool,
  on_tool_result~ : (String) -> Unit = default_on_tool_result,
  on_done~ : (Result[String, String]) -> Unit,
  confirm~ : async (String, String) -> Bool = fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
  system~ : String = system_prompt,
  should_stop~ : () -> Bool = fn() { false },
  on_retry~ : (Int, Int) -> Unit = fn(_, _) {},
  image_paths~ : Array[String] = [],
  workdir~ : String = "",
  max_rounds~ : Int = DEFAULT_MAX_TOOL_ROUNDS,
  allowed_tools~ : Array[String] = [],
  sandbox_paths~ : Bool = false,
  rules~ : Array[PermissionRule] = [],
  policy_rules~ : Array[PermissionRule] = [],
  context_tokens~ : Int = 0,
) -> Unit {
  // 工作区跟随会话：workdir 逐级显式传给工具（execute_tool_async / run_command），
  // 不再改写进程级 tool_cwd —— 并行执行者会互相覆盖全局状态。
  log_append("=== 提交: model=\{cfg.model} prompt \{prompt.length()} 字符 (system=\{system.length()}) image_paths=\{image_paths.length()} cwd=\{workdir} ===")
  // 停止优先：用户已点「停止」时不再发起任何请求，直接以空内容结束。
  if should_stop() {
    log_append("提交前已请求停止，跳过本次请求")
    on_done(Ok(""))
    return
  }
  // 多模态：图片附件读字节 → base64 → data URL（后台任务中执行，不阻塞 UI）
  let images : Array[(String, String)] = []
  for p in image_paths {
    let size = js_path_size(p)
    if size > 10_000_000 {
      log_append("图片附件超限(\{size} 字节 >10MB)，跳过: \{p}")
      continue
    }
    match js_read_file_bytes(p) {
      Some(bytes) => {
        let b64 = @base64.encode(bytes.exact_view())
        let mime = if p.has_suffix(".jpg") || p.has_suffix(".jpeg") {
          "image/jpeg"
        } else if p.has_suffix(".gif") {
          "image/gif"
        } else if p.has_suffix(".webp") {
          "image/webp"
        } else if p.has_suffix(".bmp") {
          "image/bmp"
        } else {
          "image/png"
        }
        images.push((mime, b64))
        log_debug("图片附件已编码 \{mime} \{b64.length()} base64 字符")
      }
      None => log_append("图片附件读取失败: \{p}")
    }
  }
  let messages : Array[Msg] = [Msg::System(system)]
  // 会话历史（多轮上下文）：放在 system 之后、当前用户消息之前。
  for h in history {
    messages.push(h)
  }
  if images.length() > 0 {
    messages.push(Msg::UserMultimodal(prompt, images))
  } else {
    messages.push(Msg::User(prompt))
  }
  let working : Array[Msg] = messages.copy()
  let mut round = 0
  // 轮次上限：max_rounds <= 0 表示不限制（直到模型给出最终回答或用户停止）
  let unlimited = max_rounds <= 0
  let round_cap = if unlimited { 2147483647 } else { max_rounds.clamp(min=1, max=200) }
  let mut tools_on = true
  // 降级标志：请求失败按错误特征逐级降级（仅影响当前请求）
  let mut flatten_history = false // 工具不支持 → 历史改写为纯文本
  let mut system_simplified = false // system 位置不合规 → 去掉环境附加段重试
  let mut transient_retries = 0 // 瞬时错误（网络抖动 / 上游中断）重试计数
  let mut context_shrinks = 0 // 上下文超限后自动压缩重试计数
  let mut force_budget = 0 // 上下文超限后收紧的消息 token 预算（0 = 按模型自动）
  let mut fail_sig = "" // 最近一轮失败工具调用的签名
  let mut fail_streak = 0 // 连续相同失败签名出现次数
  let mut result : Result[String, String] = Err(
    if unlimited { "请求未完成" } else { tool_round_limit_message(round_cap) },
  )
  let mut finished = false
  let backoff_ms = fn(n : Int) -> Int {
    1000 * (1 << (n - 1)) // 1s / 2s / 4s
  }
  while !finished && round < round_cap {
    round = round + 1
    log_append("round \{round} 开始 (working=\{working.length()} 条消息, tools=\{tools_on}, flatten=\{flatten_history})")
    let req_system = if tools_on {
      system
    } else {
      system + "\n注意：当前接口不支持工具调用，请直接用文字回答，不要尝试调用工具。"
    }
    // 降级：工具不支持 → 历史改写为 user/assistant 交替纯文本
    let effective_raw = if flatten_history {
      flatten_history_to_text(working)
    } else {
      working
    }
    // 按模型上下文窗口统一做 token 预算压缩（保留 system + 当前任务 +
    // 最近工具轮；超限时丢弃最旧历史并截断超大工具结果）。
    let mut msg_budget = message_budget_for_request(
      cfg,
      context_tokens,
      req_system,
      tools_on,
    )
    if force_budget > 0 && force_budget < msg_budget {
      msg_budget = force_budget
    }
    let effective_messages = compact_messages_for_budget(effective_raw, msg_budget)
    let resp_text = try native_http_post_stream(cfg, encode_request(cfg, effective_messages, system=req_system, tools=tools_on, env_append=!system_simplified, allowed_tools~), on_delta~, on_reasoning~, should_stop~) catch {
      e => {
        log_append("round \{round} 网络错误: \{e}")
        "网络错误: \{e}"
      }
    }
    log_append("round \{round} 响应字节=\{resp_text.length()}")
    // 停止检查点 1：流读取结束后（已收内容保留在合成响应里）
    if should_stop() {
      let partial = choice_string(first_choice_message(parse_json_or(resp_text)), "content")
      log_append("stop 检查点：保留 \{partial.length()} 字符已收内容，安全退出")
      result = Ok(partial)
      finished = true
    }
    // 网络层错误与 agent_step 错误共用瞬时可重试分类
    let step_error = if finished {
      ""
    } else if resp_text.has_prefix("网络错误:") {
      resp_text
    } else {
      let step = agent_step_async(
        cfg,
        working,
        resp_text,
        on_tool~,
        on_tool_result~,
        confirm~,
        dangerous~,
        workdir~,
        allowed_tools~,
        sandbox_paths~,
        rules~,
        policy_rules~,
        should_stop~,
      )
      match step {
        Err(e) => {
          // 降级链：工具不支持 → 纯文本历史重试；system 位置/条数不合规 →
          // 去掉环境附加段重试（下一轮生效）；仅影响当前请求。
          if tools_on && is_tool_unsupported_error(e) {
            log_append("round \{round} 接口不支持工具调用，降级为无工具+纯文本历史重试: \{e}")
            tools_on = false
            flatten_history = true
            e
          } else if !system_simplified && is_system_position_error(e) {
            log_append("round \{round} system 位置/条数不合规，下一轮去掉环境附加段重试: \{e}")
            system_simplified = true
            e
          } else {
            e
          }
        }
        Ok(Final(reply)) => {
          log_append("round \{round} 最终回答 (\{reply.length()} 字符)")
          result = Ok(reply)
          finished = true
          ""
        }
        Ok(Continue) => {
          log_append("round \{round} 工具轮完成，继续")
          let sig = last_tool_round_failure_signature(working)
          if sig == "" {
            fail_sig = ""
            fail_streak = 0
          } else if sig == fail_sig {
            fail_streak += 1
          } else {
            fail_sig = sig
            fail_streak = 1
          }
          if fail_streak >= 3 {
            log_append(
              "round \{round} 连续 \{fail_streak} 轮相同参数的工具调用均失败，停止重试",
            )
            result = Err(
              "模型连续 \{fail_streak} 轮用相同参数调用工具且都失败（常见原因：写入内容过长，参数 JSON 被模型单次输出上限截断）。已停止重复尝试；请把任务拆小，或让模型分块写入文件。",
            )
            finished = true
          }
          ""
        }
      }
    }
    if !finished && step_error != "" {
      // 停止检查点 2：错误路径也保留已收内容安全退出
      if should_stop() {
        let partial = choice_string(first_choice_message(parse_json_or(resp_text)), "content")
        log_append("stop 检查点(错误路径)：保留 \{partial.length()} 字符已收内容")
        result = Ok(partial)
        finished = true
      } else if is_context_length_error(step_error) &&
        context_shrinks < MAX_CONTEXT_SHRINK_RETRIES {
        // 上下文超限：解析模型上限 → 收紧预算 → 压缩 working 后同轮重试。
        context_shrinks += 1
        let next_budget = next_shrunk_message_budget(
          cfg,
          req_system,
          tools_on,
          msg_budget,
          step_error,
        )
        log_append(
          "round \{round} 上下文超限，自动压缩后重试 (\{context_shrinks}/\{MAX_CONTEXT_SHRINK_RETRIES}，消息预算 \{msg_budget}→\{next_budget} tokens): \{step_error}",
        )
        force_budget = next_budget
        round -= 1
        continue
      } else if is_transient_error(step_error) &&
        transient_retries < (if is_upstream_pool_error(step_error) { 4 } else { 3 }) {
        transient_retries += 1
        let pool = is_upstream_pool_error(step_error)
        let wait = if pool {
          // 上游账号池整体故障恢复通常比网络抖动慢，退避更长：3s / 6s / 12s / 24s
          3000 * (1 << (transient_retries - 1))
        } else {
          backoff_ms(transient_retries)
        }
        log_append(
          "round \{round} 瞬时错误，第 \{transient_retries}/\{if pool { 4 } else { 3 }} 次重试 (退避 \{wait}ms): \{step_error}",
        )
        on_retry(transient_retries, if pool { 4 } else { 3 })
        @async.sleep(wait.to_int())
        round -= 1 // 同一轮次重试
        continue
      }
      log_append("round \{round} 最终错误: \{step_error}")
      result = Err(step_error)
      finished = true
    }
  }
  // 工具轮次耗尽：再发一次「禁用工具」的收尾请求，让模型基于已收集到的
  // 工具结果直接给出最终回答/计划，而不是把整个任务判为失败。
  if !finished && !should_stop() {
    log_append("达到工具轮次上限 \{round_cap}，尝试无工具收尾")
    let final_system = tool_limit_final_system(system, round_cap)
    let final_budget = message_budget_for_request(cfg, context_tokens, final_system, false)
    let final_messages = compact_messages_for_budget(
      flatten_history_to_text(working),
      final_budget,
    )
    let final_body = encode_request(
      cfg,
      final_messages,
      system=final_system,
      tools=false,
      env_append=!system_simplified,
      allowed_tools~,
    )
    let resp_text = try native_http_post_stream(
      cfg,
      final_body,
      on_delta~,
      on_reasoning~,
      should_stop~,
    ) catch {
      e => {
        log_append("无工具收尾网络错误: \{e}")
        "网络错误: \{e}"
      }
    }
    let content = choice_string(first_choice_message(parse_json_or(resp_text)), "content")
    if should_stop() {
      log_append("stop 检查点(收尾)：保留 \{content.length()} 字符已收内容")
      result = Ok(content)
      finished = true
    } else if content.trim() != "" {
      log_append("无工具收尾成功 (\{content.length()} 字符)")
      result = Ok(content)
      finished = true
    } else {
      log_append("无工具收尾未返回内容，保留轮次上限错误")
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
  _cfg : Config,
  working : Array[Msg],
  resp_text : String,
  on_tool~ : (String, String) -> Unit = default_on_tool,
  on_tool_result~ : (String) -> Unit = default_on_tool_result,
  confirm~ : async (String, String) -> Bool = fn(_, _) { true },
  dangerous~ : Array[String] = ["run_command", "write_file"],
  workdir~ : String = "",
  allowed_tools~ : Array[String] = [],
  sandbox_paths~ : Bool = false,
  rules~ : Array[PermissionRule] = [],
  policy_rules~ : Array[PermissionRule] = [],
  should_stop~ : () -> Bool = fn() { false },
) -> Result[StepResult, String] {
  let parsed = parse_json_or(resp_text)
  match err_message(parsed) {
    Some(msg) => return Err("API 错误: " + msg)
    None => ()
  }
  match response_problem(parsed, resp_text) {
    Some(reason) => return Err("模型响应异常: " + reason)
    None => ()
  }
  let choice = first_choice_message(parsed)
  let content = choice_string(choice, "content")
  let tool_calls = choice_tool_calls(choice)
  if tool_calls.length() == 0 {
    if content.trim() != "" {
      return Ok(Final(content))
    }
    // 工具轮之后模型没有给出文字总结时，生成完成摘要，避免界面显示空回复。
    let mut tool_count = 0
    for m in working {
      match m {
        Msg::ToolResult(_, _, _) => tool_count += 1
        _ => ()
      }
    }
    if tool_count > 0 {
      return Ok(
        Final("已完成 \{tool_count} 次工具操作，模型未返回文字总结。可在上方查看工具输出。"),
      )
    }
    return Err("模型返回了空内容（该模型可能不支持当前请求格式，或触发了内容过滤）")
  }
  working.push(Msg::AssistantTools(content, tool_calls))
  // 同一条响应里模型可能重复发出完全相同的工具调用（常见于输出被截断后
  // 反复重试）。相同「工具名 + 参数」只执行一次，其余复用结果，避免几十次
  // 无效写盘 / 命令执行刷屏。
  let seen : Map[String, String] = Map([])
  for tc in tool_calls {
    let sig = tc.name + "\u0000" + tc.arguments
    match seen.get(sig) {
      Some(_) => {
        log_append("工具重复调用已跳过: \{tc.name}")
        working.push(
          Msg::ToolResult(tc.id, tc.name, "（重复调用，已复用上一条结果）"),
        )
      }
      None => {
        on_tool(tc.name, tc.arguments)
        let result = if should_stop() {
          log_append("工具调用已跳过（已请求停止）: \{tc.name}")
          "ERROR: 用户已请求停止，已跳过该工具调用"
        } else {
          log_append("工具执行中: \{tc.name}")
          // 工具执行异常必须转成 ToolResult，否则 assistant tool_calls 缺少配对结果，
          // 下一轮请求会被接口拒绝或导致界面一直卡在工具执行中。
          try execute_tool_async(
            tc,
            confirm~,
            dangerous~,
            workdir~,
            allowed_tools~,
            sandbox_paths~,
            rules~,
            policy_rules~,
            should_stop~,
          ) catch {
            e => {
              log_append("工具执行异常: \{tc.name}: \{e}")
              "ERROR: 工具执行异常: \{e}"
            }
          }
        }
        log_append("工具结果: \{tc.name} (\{result.length()} 字符)")
        on_tool_result(result)
        seen.set(sig, result)
        working.push(
          Msg::ToolResult(tc.id, tc.name, cap_tool_result_for_context(result)),
        )
      }
    }
  }
  Ok(Continue)
}

/// Interactive REPL (async native HTTP).
pub async fn run_repl_async(cfg : Config) -> Unit {
  println("mooncoder v\{app_version} (MoonBit 重写的 DeepSeek Harness)")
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
priv enum StepResult {
  /// tool calls executed; continue the loop
  Continue
  Final(String)
}

/// Parse one provider response, execute tool calls, update `working`.
/// Returns `Final(reply)` when no tool calls were issued.
fn agent_step(
  _cfg : Config,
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
  match response_problem(parsed, resp_text) {
    Some(reason) => return Err("模型响应异常: " + reason)
    None => ()
  }
  let choice = first_choice_message(parsed)
  let content = choice_string(choice, "content")
  let tool_calls = choice_tool_calls(choice)
  if tool_calls.length() == 0 {
    if content.trim() == "" {
      return Err("模型返回了空内容（该模型可能不支持当前请求格式，或触发了内容过滤）")
    }
    return Ok(Final(content))
  }
  working.push(Msg::Assistant(content))
  let seen : Map[String, String] = Map([])
  for tc in tool_calls {
    let sig = tc.name + "\u0000" + tc.arguments
    match seen.get(sig) {
      Some(_) => {
        working.push(
          Msg::ToolResult(tc.id, tc.name, "（重复调用，已复用上一条结果）"),
        )
      }
      None => {
        on_tool(tc.name, tc.arguments)
        let result = execute_tool(tc)
        on_tool_result(result)
        seen.set(sig, result)
        working.push(
          Msg::ToolResult(tc.id, tc.name, cap_tool_result_for_context(result)),
        )
      }
    }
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
  let max_rounds = DEFAULT_MAX_TOOL_ROUNDS
  while round < max_rounds {
    round = round + 1
    let req_budget = message_budget_for_request(cfg, 0, system_prompt, true)
    let req_msgs = compact_messages_for_budget(working, req_budget)
    let resp_text = try native_http_post(cfg, encode_request(cfg, req_msgs)) catch {
      _ => {
        // 网络类瞬时故障自动重试一次（间隔 1s）
        @async.sleep(1000)
        try native_http_post(cfg, encode_request(cfg, req_msgs)) catch {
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
  // 轮次耗尽：无工具收尾一次（与原 loop 共用 system_prompt）。
  let final_system_native = tool_limit_final_system(system_prompt, max_rounds)
  let final_budget_native = message_budget_for_request(cfg, 0, final_system_native, false)
  let final_body = encode_request(
    cfg,
    compact_messages_for_budget(flatten_history_to_text(working), final_budget_native),
    system=final_system_native,
    tools=false,
  )
  let resp_text = try native_http_post(cfg, final_body) catch {
    _ => return Err(tool_round_limit_message(max_rounds))
  }
  let content = final_content_of(resp_text)
  if content.trim() != "" {
    Ok(content)
  } else {
    Err(tool_round_limit_message(max_rounds))
  }
}

/// Streaming loop: content deltas print live; tool rounds print as usual.
async fn agent_loop_stream(
  cfg : Config,
  messages : Array[Msg],
) -> Result[String, String] {
  let working : Array[Msg] = messages.copy()
  let mut round = 0
  let max_rounds = DEFAULT_MAX_TOOL_ROUNDS
  while round < max_rounds {
    round = round + 1
    let req_budget = message_budget_for_request(cfg, 0, system_prompt, true)
    let req_msgs = compact_messages_for_budget(working, req_budget)
    let resp_text = try native_http_post_stream(cfg, encode_request(cfg, req_msgs), on_delta=fn(s) {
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
  let final_system_stream = tool_limit_final_system(system_prompt, max_rounds)
  let final_budget_stream = message_budget_for_request(cfg, 0, final_system_stream, false)
  let final_body = encode_request(
    cfg,
    compact_messages_for_budget(
      flatten_history_to_text(working),
      final_budget_stream,
    ),
    system=final_system_stream,
    tools=false,
  )
  let resp_text = try native_http_post_stream(cfg, final_body, on_delta=fn(s) {
    print_str(s)
  }) catch {
    _ => return Err(tool_round_limit_message(max_rounds))
  }
  println("")
  let content = final_content_of(resp_text)
  if content.trim() != "" {
    Ok(content)
  } else {
    Err(tool_round_limit_message(max_rounds))
  }
}

fn agent_loop_sync(cfg : Config, messages : Array[Msg]) -> Result[String, String] {
  let working : Array[Msg] = messages.copy()
  let mut round = 0
  let max_rounds = DEFAULT_MAX_TOOL_ROUNDS
  while round < max_rounds {
    round = round + 1
    let req_budget = message_budget_for_request(cfg, 0, system_prompt, true)
    let req_msgs = compact_messages_for_budget(working, req_budget)
    let resp_text = curl_post(cfg, encode_request(cfg, req_msgs))
    match agent_step(cfg, working, resp_text) {
      Err(e) => return Err(e)
      Ok(Final(reply)) => return Ok(reply)
      Ok(Continue) => ()
    }
  }
  let final_system_sync = tool_limit_final_system(system_prompt, max_rounds)
  let final_budget_sync = message_budget_for_request(cfg, 0, final_system_sync, false)
  let final_body = encode_request(
    cfg,
    compact_messages_for_budget(flatten_history_to_text(working), final_budget_sync),
    system=final_system_sync,
    tools=false,
  )
  let resp_text = curl_post(cfg, final_body)
  let content = final_content_of(resp_text)
  if content.trim() != "" {
    Ok(content)
  } else {
    Err(tool_round_limit_message(max_rounds))
  }
}

pub fn encode_request(
  cfg : Config,
  messages : Array[Msg],
  system~ : String = system_prompt,
  tools~ : Bool = true,
  env_append~ : Bool = true,
  allowed_tools~ : Array[String] = [],
) -> String {
  let cwd = tool_cwd()
  let env_content =
    (if is_windows() {
      "运行环境: Windows；run_command 默认 shell 为 PowerShell（直接写 PowerShell 命令，不要嵌套 powershell -Command \"...\"；需要 cmd 时传 shell:\"cmd\"；路径用反斜杠）；当前工作目录: "
    } else {
      "运行环境: Linux；shell 为 /bin/sh（bash 语法，路径用 /）；当前工作目录: "
    }) +
    (if cwd == "" { "（进程默认）" } else { cwd }) +
    "；read_file/write_file/edit/grep/glob/list_dir 基于该目录。"
  // 单条 system（环境说明以 \n\n 并入），严格模型（要求 system 必须在最前
  // 且只有一条）也能接受；system 位置不合规降级时去掉环境附加段。
  let merged_system = if env_append {
    system + "\n\n" + env_content
  } else {
    system
  }
  let head =
    "{\"model\":" + json_escape(cfg.model) + ",\"messages\":[" +
    "{\"role\":\"system\",\"content\":" + json_escape(merged_system) + "}," +
    encode_message_items(messages)
  if tools {
    head + "],\"tools\":" + encode_tools_allowed(allowed_tools) + "}"
  } else {
    head + "]}"
  }
}

///| 编码自测样例历史（含工具轮），供外部编码验证使用。
/// 多模态自测：读图片 → base64 → UserMultimodal → encode_messages 输出检查。
pub fn multimodal_selftest(path : String) -> Unit {
  let size = js_path_size(path)
  println("[M1] 图片大小=\{size} 字节")
  match js_read_file_bytes(path) {
    Some(bytes) => {
      let b64 = @base64.encode(bytes.exact_view())
      let head = substr_by_code(b64, 0, 16)
      println("[M2] base64 长度=\{b64.length()} 前16=\{head}")
      let msg = Msg::UserMultimodal(
        "这张图片里画的是什么？",
        [("image/png", b64)],
      )
      let body = encode_messages([msg])
      let has_url = body.contains("image_url")
      let has_data = body.contains("data:image/png;base64,")
      let has_text = body.contains("\"type\":\"text\"")
      println("[M3] 多模态编码: image_url=\{has_url} dataURL=\{has_data} text_part=\{has_text} 总长=\{body.length()}")
    }
    None => println("[M2] 读取失败")
  }
}

pub fn test_history() -> Array[Msg] {  [
    Msg::System("SYS"),
    Msg::User("ping"),
    Msg::AssistantTools(
      "我先看一下",
      [ToolCall::make("c1", "list_dir", "{\"path\":\".\"}")],
    ),
    Msg::ToolResult("c1", "list_dir", "main.mbt\nagent.mbt"),
    Msg::User("继续"),
  ]
}

/// 把多轮工具历史改写为 user/assistant 交替纯文本（供不支持 tools 字段的
/// 接口降级使用）：assistant 工具轮转为「我调用了工具 X：结果摘要」文本。
pub fn flatten_history_to_text(messages : Array[Msg]) -> Array[Msg] {
  let out : Array[Msg] = []
  for m in messages {
    match m {
      Msg::System(s) => out.push(Msg::System(s))
      Msg::User(s) => out.push(Msg::User(s))
      Msg::UserMultimodal(s, _imgs) => out.push(Msg::User(s)) // 降级：图片直发不支持
      Msg::Assistant(s) => out.push(Msg::Assistant(s))
      Msg::AssistantTools(s, calls) => {
        let sb = StringBuilder()
        sb.write_string(s)
        for tc in calls {
          let arg = if tc.arguments.length() > 120 {
            substr_by_code(tc.arguments, 0, 120) + "…"
          } else {
            tc.arguments
          }
          sb.write_string("\n[我调用了工具 \{tc.name}（参数: \{arg}）]")
        }
        out.push(Msg::Assistant(sb.to_string()))
      }
      Msg::ToolResult(_id, name, content) => {
        let c = if content.length() > 300 {
          substr_by_code(content, 0, 300) + "…"
        } else {
          content
        }
        out.push(Msg::User("[工具 \{name} 返回结果]\n\{c}"))
      }
    }
  }
  out
}

/// 识别「system 消息位置/条数不合规」类错误（如 HTTP 400
/// "System message must be at the beginning"）。
fn is_system_position_error(e : String) -> Bool {
  let lower = ascii_lower(e)
  lower.contains("system message") || lower.contains("system prompt") ||
  (lower.contains("system") && lower.contains("beginning"))
}

///|
/// 瞬时可重试错误：上游连接中断 / 网关读超时 / DNS 抖动 / 网络拒绝。
/// 注意确定性 400（如 system 位置不合规）不在此列，由降级链处理。
pub fn is_transient_error(e : String) -> Bool {
  let lower = ascii_lower(e)
  lower.contains("openaiexception") ||
  lower.contains("unexpected end of data") ||
  lower.contains("unexpected end of stream") ||
  lower.contains("timeout") ||
  lower.contains("timed out") ||
  lower.contains("no such host") ||
  lower.contains("semaphore timeout") ||
  lower.contains("connection refused") ||
  lower.contains("网络错误") ||
  lower.contains("连接被拒绝") ||
  // 网关/上游账号池故障：对客户端来说同样是「换个时间点就恢复」的瞬时错误。
  lower.contains("http 502") ||
  lower.contains("http 503") ||
  lower.contains("http 504") ||
  lower.contains("bad gateway") ||
  lower.contains("service unavailable") ||
  lower.contains("gateway timeout") ||
  lower.contains("upstream_error") ||
  lower.contains("all accounts failed") ||
  lower.contains("上游账号池")
}

///|
/// 上游账号池 / 网关整体不可用（典型：HTTP 502 `all accounts failed`）。
/// 这类错误值得用更长的退避多试几次，并且失败时要给用户一句能执行的提示，
/// 而不是笼统的「协作失败」。
pub fn is_upstream_pool_error(e : String) -> Bool {
  let lower = ascii_lower(e)
  lower.contains("all accounts failed") ||
  lower.contains("上游账号池") ||
  lower.contains("upstream_error") ||
  lower.contains("bad gateway") ||
  lower.contains("http 502")
}

///|
/// 失败提示补充：只在错误可被用户直接处理时返回非空串。
pub fn collaboration_error_hint(e : String) -> String {
  if is_upstream_pool_error(e) {
    "上游账号池暂时不可用（HTTP 502 / all accounts failed），已自动重试仍失败。请稍后重试，或在「设置 → 模型」切换到其他供应商/模型。"
  } else {
    ""
  }
}

///|
/// 从会话历史构建请求上下文（多轮对话）。
/// - 只保留 user / ai 文本，跳过系统提示与空内容；
/// - 从最近往前累计，最多 `max_msgs` 条、`max_chars` 个 UTF-16 单元；
///   超长单条会截断，但始终至少保留最近一条；
/// - 返回按时间顺序（旧 → 新）排列的消息数组。
pub fn build_history_msgs(
  entries : Array[(String, String)],
  max_msgs~ : Int = 20,
  max_chars~ : Int = 12000,
) -> Array[Msg] {
  let mut start = entries.length()
  let mut chars = 0
  let mut count = 0
  while start > 0 && count < max_msgs {
    let (role, text) = entries[start - 1]
    if (role == "user" || role == "ai") && text != "" {
      let n = text.length()
      if count > 0 && chars + n > max_chars {
        break
      }
      chars += n
      count += 1
    }
    start -= 1
  }
  let out : Array[Msg] = []
  for i in start..<entries.length() {
    let (role, text) = entries[i]
    if text == "" {
      continue
    }
    let clipped = if text.length() > max_chars {
      js_substr(text, 0, max_chars) + "…（历史内容已截断）"
    } else {
      text
    }
    if role == "user" {
      out.push(Msg::User(clipped))
    } else if role == "ai" {
      out.push(Msg::Assistant(clipped))
    }
  }
  out
}

/// Encode conversation messages WITHOUT the surrounding brackets (the caller
/// assembles the final array and prepends system entries).
fn encode_message_items(messages : Array[Msg]) -> String {
  let buf = StringBuilder()
  let mut first = true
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
      Msg::UserMultimodal(s, images) => {
        // OpenAI vision 格式：content 数组（text + image_url data URL parts）
        let mb = StringBuilder()
        mb.write_string("{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":")
        mb.write_string(json_escape(s))
        mb.write_string("}")
        for img in images {
          let (mime, b64) = img
          mb.write_string(
            ",{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:" +
            mime + ";base64," + b64 + "\"}}",
          )
        }
        mb.write_string("]}")
        mb.to_string()
      }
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
            ",\"arguments\":" + json_escape(sanitize_tool_arguments(tc.arguments)) +
            "}}",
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

/// 接口不支持 tools 字段时的 400 错误识别（用于自动降级为纯文本请求）。
fn is_tool_unsupported_error(msg : String) -> Bool {
  let lower = msg.to_lower()
  (lower.contains("tool") || lower.contains("function")) &&
  (lower.contains("support") ||
    lower.contains("not allowed") ||
    lower.contains("unknown") ||
    lower.contains("invalid") ||
    lower.contains("unexpected"))
}

/// 判断一个没有 `error` 字段的响应是否可用（有 choices）。返回 Some(原因)
/// 表示响应不可用，供上层转成明确错误而不是静默的空回答。
fn response_problem(parsed : @json.Json, resp_text : String) -> Option[String] {
  match parsed {
    @json.Object(map) =>
      match map.get("choices") {
        Some(@json.Array(arr)) =>
          if arr.length() == 0 {
            Some("响应中没有 choices")
          } else {
            None
          }
        _ =>
          if resp_text.trim() == "" {
            Some("模型返回了空响应")
          } else {
            Some("响应缺少 choices 字段")
          }
      }
    _ =>
      if resp_text.trim() == "" {
        Some("模型返回了空响应")
      } else {
        Some("响应不是有效 JSON: " + substr_by_code(resp_text, 0, 120))
      }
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
    t = t[1:t.length() - 1].to_owned().trim().to_owned()
  }
  t
}

///| 诊断辅助：直接调用 Office 提取实现（encdebug 自测用）。
pub async fn test_office_extract(path : String) -> String {
  read_office_document_impl(path, tool_cwd())
}