// 上下文 token 预算：按模型上下文窗口统一控制单次请求大小。
//
// 背景：不同模型的上下文窗口差异很大（8K / 32K / 128K / 256K...）。
// 之前只按「消息条数 / 字符数」裁剪会话历史，但一次 agent 任务内的
// 工具结果（尤其是 read_file 大文件、长命令输出）会不断累积到 working，
// 很容易超过模型上限，触发 HTTP 400 ContextWindowExceededError。
//
// 这里提供三层保护：
//   1) 请求前按 token 预算压缩 working（保留 system + 当前用户消息 +
//      最近工具轮，先丢最旧的历史 / 工具轮，再截断超大单条内容）；
//   2) 单个工具结果进入模型上下文前封顶（保留头尾，中间省略）；
//   3) 收到上下文超限错误时解析模型上限并自动压缩重试，不再直接失败。

/// 给模型输出预留的 token（回答 + 工具调用参数）。
const CONTEXT_OUTPUT_RESERVE : Int = 4096

/// 尚未配置 / 学习到模型上下文窗口时使用的保守输入预算（tokens）。
const DEFAULT_CONTEXT_INPUT_BUDGET : Int = 60000

/// 工具 schema 的保守估算（tokens）。
const TOOLS_SCHEMA_OVERHEAD_TOKENS : Int = 2500

/// 单个工具结果进入模型上下文前的 token 上限。
const TOOL_RESULT_CONTEXT_TOKENS : Int = 6000

/// 单个历史工具调用参数超过该 token 数时折叠为占位符。
const TOOL_ARGS_CONTEXT_TOKENS : Int = 800

/// 上下文超限后自动压缩重试的最大次数。
pub const MAX_CONTEXT_SHRINK_RETRIES : Int = 3

/// 进程内学习到的模型上下文上限（model → tokens）。
let g_context_limits : Ref[Map[String, Int]] = Ref(Map([]))

/// 估算文本的 token 数（保守上界）：ASCII 约 4 字符/token，其余（中文等）
/// 约 1 字符/token。宁可高估，避免低估导致请求超限。
pub fn estimate_tokens(s : String) -> Int {
  let mut ascii = 0
  let mut other = 0
  for ch in s {
    if ch.to_int() <= 127 {
      ascii += 1
    } else {
      other += 1
    }
  }
  (ascii + 3) / 4 + other
}

/// 单条消息的 token 估算（含协议字段开销）。System 不参与编码，不计入。
pub fn estimate_msg_tokens(m : Msg) -> Int {
  match m {
    Msg::System(s) => estimate_tokens(s) + 4
    Msg::User(s) => estimate_tokens(s) + 6
    // 图片按固定视觉 token 估算，不按 base64 长度（否则会严重高估）。
    Msg::UserMultimodal(s, imgs) => estimate_tokens(s) + 6 + imgs.length() * 1200
    Msg::Assistant(s) => estimate_tokens(s) + 6
    Msg::AssistantTools(s, calls) => {
      let mut n = estimate_tokens(s) + 8
      for tc in calls {
        n += estimate_tokens(tc.name) + estimate_tokens(tc.arguments) + 12
      }
      n
    }
    Msg::ToolResult(_id, name, content) =>
      estimate_tokens(content) + estimate_tokens(name) + 10
  }
}

/// 一组消息（不含 system）的 token 估算。
pub fn estimate_messages_tokens(messages : Array[Msg]) -> Int {
  let mut n = 0
  for m in messages {
    if m is Msg::System(_) {
      continue
    }
    n += estimate_msg_tokens(m)
  }
  n
}

/// 已学习到的模型上下文上限（0 = 未知）。
pub fn learned_context_limit(model : String) -> Int {
  match g_context_limits.val.get(model) {
    Some(v) => v
    None => 0
  }
}

/// 记录从错误响应里解析出的模型上下文上限。
pub fn remember_context_limit(model : String, limit : Int) -> Unit {
  if limit >= 1024 && limit <= 10000000 {
    g_context_limits.val.set(model, limit)
  }
}

/// 模型上下文窗口总预算（tokens）：显式设置 > 已学习上限 > 0（未知）。
fn effective_context_limit(cfg : Config, context_tokens : Int) -> Int {
  if context_tokens > 0 {
    return context_tokens
  }
  learned_context_limit(cfg.model)
}

/// 单次请求可用输入预算（含 system 与 tools 开销）。0 表示采用保守默认值。
fn context_input_budget(cfg : Config, context_tokens : Int) -> Int {
  let lim = effective_context_limit(cfg, context_tokens)
  if lim > 0 {
    let b = lim - CONTEXT_OUTPUT_RESERVE
    b.clamp(min=2048, max=lim)
  } else {
    DEFAULT_CONTEXT_INPUT_BUDGET
  }
}

/// 扣除 system 与 tools schema 后，留给 messages 的 token 预算。
pub fn message_budget_for_request(
  cfg : Config,
  context_tokens : Int,
  system : String,
  tools_on : Bool,
) -> Int {
  let total = context_input_budget(cfg, context_tokens)
  let overhead = estimate_tokens(system) +
    (if tools_on {
      TOOLS_SCHEMA_OVERHEAD_TOKENS
    } else {
      400
    }) +
    256
  (total - overhead).clamp(min=1024, max=total)
}

/// 上下文超限后计算更紧的消息预算，并记录解析到的模型上限。
pub fn next_shrunk_message_budget(
  cfg : Config,
  system : String,
  tools_on : Bool,
  cur_budget : Int,
  error : String,
) -> Int {
  let reported = parse_context_limit_from_error(error)
  if reported > 0 {
    remember_context_limit(cfg.model, reported)
  }
  let mut next = 0
  if reported > 0 {
    let lim_budget = (reported - CONTEXT_OUTPUT_RESERVE).clamp(min=1024, max=reported)
    let overhead = estimate_tokens(system) +
      (if tools_on {
        TOOLS_SCHEMA_OVERHEAD_TOKENS
      } else {
        400
      }) +
      256
    next = (lim_budget - overhead).clamp(min=1024, max=lim_budget)
  }
  if next <= 0 || next >= cur_budget {
    next = (cur_budget * 3 / 5).clamp(min=1024, max=cur_budget)
    if next >= cur_budget && cur_budget > 1024 {
      next = (cur_budget - 256).clamp(min=1024, max=cur_budget)
    }
  }
  next
}

/// 把字符串截到不超过 max_tokens（保留开头）。
fn clip_head_tokens(s : String, max_tokens : Int) -> String {
  if max_tokens <= 0 {
    return ""
  }
  if estimate_tokens(s) <= max_tokens {
    return s
  }
  let budget4 = max_tokens * 4
  let sb = StringBuilder()
  let mut used = 0
  for ch in s {
    let c = if ch.to_int() <= 127 {
      1
    } else {
      4
    }
    if used + c > budget4 {
      break
    }
    used += c
    sb.write_char(ch)
  }
  sb.to_string()
}

/// 把字符串截到不超过 max_tokens（保留结尾）。
fn clip_tail_tokens(s : String, max_tokens : Int) -> String {
  if max_tokens <= 0 {
    return ""
  }
  if estimate_tokens(s) <= max_tokens {
    return s
  }
  let chars : Array[Char] = []
  for ch in s {
    chars.push(ch)
  }
  let budget4 = max_tokens * 4
  let mut used = 0
  let mut start = chars.length()
  while start > 0 {
    let ch = chars[start - 1]
    let c = if ch.to_int() <= 127 {
      1
    } else {
      4
    }
    if used + c > budget4 {
      break
    }
    used += c
    start -= 1
  }
  let sb = StringBuilder()
  let mut i = start
  while i < chars.length() {
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

/// 截到不超过 max_tokens：保留头尾，中间省略（工具结果 / 长文本常用）。
pub fn clip_head_tail_tokens(s : String, max_tokens : Int) -> String {
  if estimate_tokens(s) <= max_tokens {
    return s
  }
  if max_tokens <= 32 {
    return clip_head_tokens(s, max_tokens)
  }
  let marker = "\n…（内容过长，中间部分已省略）…\n"
  let avail = max_tokens - 20
  let head_tokens = avail * 2 / 3
  let tail_tokens = avail - head_tokens
  clip_head_tokens(s, head_tokens) + marker + clip_tail_tokens(s, tail_tokens)
}

/// 单个工具结果进入模型上下文前的封顶（保留头尾关键信息）。
pub fn cap_tool_result_for_context(result : String) -> String {
  clip_head_tail_tokens(result, TOOL_RESULT_CONTEXT_TOKENS)
}

/// 判断字符串是否为合法的 JSON 对象（工具参数）。
pub fn is_valid_json_object(s : String) -> Bool {
  let t : String = s.trim().to_owned()
  if t == "" || !t.has_prefix("{") {
    return false
  }
  try {
    match @json.parse(t) {
      @json.Object(_) => true
      _ => false
    }
  } catch {
    _ => false
  }
}

/// 历史工具调用参数兼容修正：部分模型流式输出会给出空 / 不完整 JSON，
/// vLLM 等严格网关在下一轮请求里会报 HTTP 400（empty document /
/// unexpected end of data）。这里把非法参数替换为合法 JSON 空对象。
///
/// 注意：占位必须是中性的 `{}`，不要写 `_invalid_arguments` 之类的自定义
/// 字段。模型会在后续轮次模仿历史里的参数结构，自定义占位字段会让它反复
/// 产出同样非法的参数（曾导致 write_file 连续几十次「缺少参数 path/content」）。
pub fn sanitize_tool_arguments(args : String) -> String {
  if args.trim() == "" {
    return "{}"
  }
  if is_valid_json_object(args) {
    args
  } else {
    "{}"
  }
}

/// 按 token 预算截断单条消息内容（保持消息类型与工具调用配对结构）。
fn truncate_msg_to_tokens(m : Msg, max_tokens : Int) -> Msg {
  let cap = max_tokens.clamp(min=24, max=100000000)
  match m {
    Msg::System(s) => Msg::System(clip_head_tokens(s, cap))
    Msg::User(s) => Msg::User(clip_head_tail_tokens(s, (cap - 6).clamp(min=24, max=cap)))
    Msg::UserMultimodal(s, imgs) => {
      let img_cost = imgs.length() * 1200
      if img_cost + 64 > cap {
        Msg::User(clip_head_tail_tokens(s, (cap - 6).clamp(min=24, max=cap)))
      } else {
        Msg::UserMultimodal(
          clip_head_tail_tokens(s, (cap - 6 - img_cost).clamp(min=24, max=cap)),
          imgs,
        )
      }
    }
    Msg::Assistant(s) =>
      Msg::Assistant(clip_head_tail_tokens(s, (cap - 6).clamp(min=24, max=cap)))
    Msg::AssistantTools(s, calls) => {
      let kept_calls : Array[ToolCall] = []
      let mut arg_tokens = 0
      for tc in calls {
        let at = estimate_tokens(tc.arguments)
        if at > TOOL_ARGS_CONTEXT_TOKENS {
          kept_calls.push(ToolCall::make(tc.id, tc.name, "{\"_truncated\":true}"))
          arg_tokens += 20
        } else {
          kept_calls.push(tc)
          arg_tokens += at
        }
      }
      let content_budget = (cap - 8 - arg_tokens).clamp(min=24, max=cap)
      Msg::AssistantTools(clip_head_tail_tokens(s, content_budget), kept_calls)
    }
    Msg::ToolResult(id, name, content) => {
      let overhead = estimate_tokens(name) + 10
      Msg::ToolResult(
        id,
        name,
        clip_head_tail_tokens(content, (cap - overhead).clamp(min=24, max=cap)),
      )
    }
  }
}

/// 按 token 预算压缩消息数组（不修改原数组，返回用于本次请求的副本）：
/// - system 原样保留；
/// - 锚定最后一个 user / user_multimodal 消息（当前任务）必留；
/// - 当前轮的工具调用 + 结果成组保留，从最新往前尽量装；
/// - 更早的历史从新到旧尽量装；
/// - 仍超预算时优先截断 tool 结果 / 工具调用参数 / 长文本，保留头尾。
pub fn compact_messages_for_budget(
  messages : Array[Msg],
  budget_tokens : Int,
) -> Array[Msg] {
  let budget = if budget_tokens < 1024 {
    1024
  } else {
    budget_tokens
  }
  if estimate_messages_tokens(messages) <= budget {
    return messages.copy()
  }
  let systems : Array[Msg] = []
  let rest : Array[Msg] = []
  for m in messages {
    match m {
      Msg::System(_) => systems.push(m)
      _ => rest.push(m)
    }
  }
  // 分组：assistant(tool_calls) + 紧随其后的 tool 结果不可拆分。
  let groups : Array[Array[Msg]] = []
  let gtok : Array[Int] = []
  let mut i = 0
  while i < rest.length() {
    let g : Array[Msg] = []
    let m = rest[i]
    g.push(m)
    i += 1
    let can_pair = match m {
      Msg::AssistantTools(_, _) | Msg::Assistant(_) => true
      _ => false
    }
    if can_pair {
      while i < rest.length() {
        match rest[i] {
          Msg::ToolResult(_, _, _) => {
            g.push(rest[i])
            i += 1
          }
          _ => break
        }
      }
    }
    let mut t = 0
    for gm in g {
      t += estimate_msg_tokens(gm)
    }
    groups.push(g)
    gtok.push(t)
  }
  if groups.length() == 0 {
    return systems
  }
  // 锚点：最后一个 user / user_multimodal 组（当前任务输入）。
  let mut anchor = groups.length() - 1
  let mut k = groups.length() - 1
  let mut found = false
  while k >= 0 && !found {
    let g = groups[k]
    if g.length() > 0 {
      match g[0] {
        Msg::User(_) | Msg::UserMultimodal(_, _) => {
          anchor = k
          found = true
        }
        _ => ()
      }
    }
    if !found {
      k -= 1
    }
  }
  let keep : Array[Bool] = []
  for _j in 0..<groups.length() {
    keep.push(false)
  }
  keep[anchor] = true
  let mut used = gtok[anchor]
  // 当前轮工具组：从最新往前保留连续后缀；最新一组必留（超了稍后截断）。
  let mut j = groups.length() - 1
  let mut turn_kept = 0
  while j > anchor {
    if used + gtok[j] <= budget {
      keep[j] = true
      used += gtok[j]
      turn_kept += 1
      j -= 1
    } else if turn_kept == 0 {
      keep[j] = true
      used += gtok[j]
      turn_kept += 1
      j -= 1
    } else {
      break
    }
  }
  // 更早的历史：从新到旧尽量保留。
  let mut h = anchor - 1
  while h >= 0 {
    if used + gtok[h] <= budget {
      keep[h] = true
      used += gtok[h]
      h -= 1
    } else {
      break
    }
  }
  let kept : Array[Msg] = []
  for gi, g in groups {
    if keep[gi] {
      for gm in g {
        kept.push(gm)
      }
    }
  }
  // 仍超预算：迭代截断（优先 tool 结果 → 工具调用 → 助手文本 → 用户文本）。
  let mut loops = 0
  while estimate_messages_tokens(kept) > budget && loops < 96 {
    loops += 1
    let mut best_idx = -1
    let mut best_tok = 0
    let mut best_prio = -1
    for idx, m in kept {
      let t = estimate_msg_tokens(m)
      let prio = match m {
        Msg::ToolResult(_, _, _) => 3
        Msg::AssistantTools(_, _) => 2
        Msg::Assistant(_) => 1
        Msg::User(_) | Msg::UserMultimodal(_, _) => 0
        Msg::System(_) => -1
      }
      if prio >= 0 && t > 60 &&
        (prio > best_prio || (prio == best_prio && t > best_tok)) {
        best_prio = prio
        best_tok = t
        best_idx = idx
      }
    }
    if best_idx < 0 {
      break
    }
    let target = (best_tok * 3 / 5).clamp(min=24, max=best_tok - 1)
    kept[best_idx] = truncate_msg_to_tokens(kept[best_idx], target)
  }
  let out : Array[Msg] = []
  for s in systems {
    out.push(s)
  }
  for m in kept {
    out.push(m)
  }
  out
}

/// 识别「上下文 / token 超限」类错误。
pub fn is_context_length_error(e : String) -> Bool {
  let lower = ascii_lower(e)
  lower.contains("contextwindowexceeded") ||
  lower.contains("context_length_exceeded") ||
  lower.contains("context length exceeded") ||
  lower.contains("context length") ||
  lower.contains("context window") ||
  lower.contains("context_window") ||
  lower.contains("prompt is too long") ||
  lower.contains("input is too long") ||
  lower.contains("too many tokens") ||
  lower.contains("maximum number of tokens") ||
  lower.contains("max tokens allowed") ||
  lower.contains("token limit") ||
  lower.contains("reduce the length of the messages")
}

/// 在 haystack 中查找 needle 首次出现的下标（UTF-16 单元；找不到返回 -1）。
fn find_substring(haystack : String, needle : String) -> Int {
  let n = haystack.length()
  let m = needle.length()
  if m == 0 {
    return 0
  }
  if m > n {
    return -1
  }
  let mut i = 0
  while i + m <= n {
    if substr_by_code(haystack, i, m) == needle {
      return i
    }
    i += 1
  }
  -1
}

/// 从 from 开始找第一个非负整数（超过 9 位视为溢出跳过）。
fn parse_first_int_after(s : String, from : Int) -> Int {
  let n = s.length()
  let mut i = from
  while i < n {
    let c = s[i]
    if c >= '0' && c <= '9' {
      let mut v = 0
      let mut digits = 0
      while i < n {
        let d = s[i]
        if d >= '0' && d <= '9' {
          digits += 1
          if digits <= 9 {
            v = v * 10 + (d.to_int() - '0'.to_int())
          }
          i += 1
        } else {
          break
        }
      }
      if digits <= 9 {
        return v
      }
      // 超长数字（如时间戳）跳过继续找
    } else {
      i += 1
    }
  }
  0
}

/// 收集字符串中所有不超过 9 位的整数。
fn collect_ints(s : String) -> Array[Int] {
  let out : Array[Int] = []
  let n = s.length()
  let mut i = 0
  while i < n {
    let c = s[i]
    if c >= '0' && c <= '9' {
      let mut v = 0
      let mut digits = 0
      while i < n {
        let d = s[i]
        if d >= '0' && d <= '9' {
          digits += 1
          if digits <= 9 {
            v = v * 10 + (d.to_int() - '0'.to_int())
          }
          i += 1
        } else {
          break
        }
      }
      if digits <= 9 {
        out.push(v)
      }
    } else {
      i += 1
    }
  }
  out
}

/// 从上下文超限错误文案里解析模型上下文上限（tokens）；解析不到返回 0。
/// 例："The input (340209 tokens) is longer than the model's context length
/// (262144 tokens)." → 262144
pub fn parse_context_limit_from_error(e : String) -> Int {
  let lower = ascii_lower(e)
  let anchors : Array[String] = [
    "context length",
    "context_length",
    "context window",
    "context_window",
    "maximum context",
    "max context",
    "maximum number of tokens",
    "max tokens allowed",
    "maximum tokens",
    "max_input_tokens",
  ]
  for a in anchors {
    let idx = find_substring(lower, a)
    if idx >= 0 {
      let v = parse_first_int_after(lower, idx + a.length())
      if v >= 1024 && v <= 10000000 {
        return v
      }
    }
  }
  // 兜底：取错误里所有 >=1024 的数字中最小的一个（通常是上限）。
  let ints = collect_ints(lower)
  let mut best = 0
  for v in ints {
    if v >= 1024 && v <= 10000000 && (best == 0 || v < best) {
      best = v
    }
  }
  best
}
