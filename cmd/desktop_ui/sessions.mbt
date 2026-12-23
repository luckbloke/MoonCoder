// 会话辅助：生成状态、摘要压缩、侧栏树、历史消息与概览（从 main.mbt 拆出）。
///|
/// ---- App state ----

///|
/// 指定下标的会话是否正在生成（每会话独立生成状态）。
fn desktop_session_generating(st : AppState, idx : Int) -> Bool {
  idx >= 0 && idx < st.sessions.length() && st.sessions[idx].generating
}

///|
/// 当前激活会话是否正在生成（驱动 send 按钮 / busy / 状态栏）。
fn desktop_active_generating(st : AppState) -> Bool {
  desktop_session_generating(st, st.active_session)
}

///|
/// 是否有任意会话正在生成（状态栏后台提示用）。
fn desktop_any_generating(st : AppState) -> Int {
  // 返回第一个生成中会话的下标；无则 -1
  for i, s in st.sessions {
    if s.generating {
      return i
    }
  }
  -1
}

///|
/// Cached wrap result. The cache key is a stable message slot, so streaming
/// deltas replace one entry instead of allocating a full-text key per frame.
priv struct WrapEntry {
  text : String
  lines : Array[String]
}

///|
/// Char count used by the reasoning collapse header (N 字).
fn desktop_char_count(s : String) -> Int {
  let mut n = 0
  for _c in s {
    n += 1
  }
  n
}

///|
/// 截取文本前 n 个字符（超出加省略号），用于摘要。
fn desktop_clip_chars(s : String, n : Int) -> String {
  if desktop_char_count(s) <= n {
    s
  } else {
    @mooncoder.js_substr(s, 0, n) + "…"
  }
}

///|
/// 侧栏相对时间（刚刚 / N 分钟前 / N 小时前 / N 天前）。
fn desktop_relative_time(ms : Double) -> String {
  if ms <= 0.0 {
    return ""
  }
  let d = @mooncoder.js_now_ms() - ms
  if d < 60000.0 {
    "刚刚"
  } else if d < 3600000.0 {
    "\{(d / 60000.0).to_int()} 分钟前"
  } else if d < 86400000.0 {
    "\{(d / 3600000.0).to_int()} 小时前"
  } else {
    "\{(d / 86400000.0).to_int()} 天前"
  }
}

///|
/// 会话总字符数（用于判断是否需要压缩）。
fn desktop_session_chars(msgs : Array[ChatMsg]) -> Int {
  let mut n = 0
  for m in msgs {
    n += desktop_char_count(m.text) + desktop_char_count(m.reasoning)
  }
  n
}

///|
/// 生成“早期消息摘要”：确定性抽取，不依赖网络，保留用户意图、助手结论与
/// 各子智能体的关键输出。已有摘要会作为“更早”段落继续保留。
fn desktop_build_session_summary(s : Session, upto : Int, cap : Int) -> String {
  let sb = StringBuilder()
  if s.summary != "" {
    sb.write_string(s.summary)
    sb.write_string("\n")
  }
  let mut i = s.compressed_upto
  while i < upto && i < s.msgs.length() {
    let m = s.msgs[i]
    let body = m.text.trim().to_owned()
    if body != "" && m.role != "sys" {
      if m.agent != "" {
        sb.write_string("· ")
        sb.write_string(desktop_clip_chars(m.agent, 20))
        sb.write_string(": ")
      } else if m.role == "user" {
        sb.write_string("· 用户: ")
      } else {
        sb.write_string("· 助手: ")
      }
      sb.write_string(desktop_clip_chars(body.replace(old="\n", new=" "), 180))
      sb.write_string("\n")
    }
    i += 1
  }
  let text = sb.to_string().trim().to_owned()
  // 摘要本身也要封顶，避免无限增长；保留最近（更有用）的部分。
  let cap = cap.clamp(min=500, max=50000)
  if desktop_char_count(text) > cap {
    @mooncoder.js_substr(text, desktop_char_count(text) - cap, cap)
  } else {
    text
  }
}

///|
/// 摘要生成方式："model" 用当前模型压缩，其余一律走本地确定性抽取。
fn desktop_summary_mode(ui : UiPrefs) -> String {
  if desktop_ctx_raw(ui.context, "summary_mode") == "model" {
    "model"
  } else {
    "local"
  }
}

///|
/// 模型摘要的输入预算（字符）：待折叠原文拼成转录后超过该值就只留尾部。
const SUMMARY_INPUT_BUDGET : Int = 12000

///|
/// 待折叠消息 → 纯文本转录，作为模型摘要的输入。单条截断 1200 字符，
/// 总量超预算时保留尾部（越新越有信息量）。
fn desktop_fold_transcript(ctx : DesktopCtx, sid : Int, upto : Int) -> String {
  let sb = StringBuilder()
  let sessions = ctx.state.val.sessions
  let idx = desktop_session_index(ctx.state.val, sid)
  if idx >= 0 {
    let s = sessions[idx]
    let mut i = s.compressed_upto
    while i < upto && i < s.msgs.length() {
      let m = s.msgs[i]
      let body = m.text.trim().to_owned()
      if body != "" && m.role != "sys" {
        if m.agent != "" {
          sb.write_string("[" + m.agent + "] ")
        } else if m.role == "user" {
          sb.write_string("用户: ")
        } else {
          sb.write_string("助手: ")
        }
        sb.write_string(desktop_clip_chars(body, 1200))
        sb.write_string("\n")
      }
      i += 1
    }
  }
  let text = sb.to_string()
  let n = desktop_char_count(text)
  if n > SUMMARY_INPUT_BUDGET {
    @mooncoder.js_substr(text, n - SUMMARY_INPUT_BUDGET, SUMMARY_INPUT_BUDGET)
  } else {
    text
  }
}

///|
/// 模型摘要提示词。已有摘要作为"更早的对话"一并交给模型，多轮压缩不丢信息。
fn desktop_model_summary_prompt(
  prev : String,
  transcript : String,
  cap : Int,
) -> (String, String) {
  let system = "你是会话压缩器。把用户给出的较早对话压缩成一段中文摘要，供后续对话作为背景。" +
    "要求：1) 保留用户目标与约束、已确认的决定、关键文件路径与代码片段、执行过的命令、未完成事项；" +
    "2) 删除寒暄、重复与过程性废话；3) 只输出摘要正文，不要标题、不要额外解释；" +
    "4) 全文不超过 " + cap.to_string() + " 字。"
  let user = if prev == "" {
    "【需要压缩的对话】\n" + transcript
  } else {
    "【已有摘要（更早的对话）】\n" + prev + "\n\n【需要压缩的对话】\n" + transcript
  }
  (system, user)
}

///|
/// 模型摘要收尾：去空白并按上限截断（摘要的开头最有价值，保留头部）。
fn desktop_fit_summary(text : String, cap : Int) -> String {
  let t = text.trim().to_owned()
  let cap = cap.clamp(min=500, max=50000)
  if desktop_char_count(t) > cap {
    @mooncoder.js_substr(t, 0, cap) + "…"
  } else {
    t
  }
}

///|
/// 本地确定性摘要（给定会话与折叠边界）。
fn desktop_local_summary_for(ctx : DesktopCtx, sid : Int, upto : Int, cap : Int) -> String {
  let idx = desktop_session_index(ctx.state.val, sid)
  if idx < 0 {
    ""
  } else {
    desktop_build_session_summary(ctx.state.val.sessions[idx], upto, cap)
  }
}

///|
/// 把摘要落回会话。期间若压缩进度已被推进（并发的另一轮先完成）则放弃本次
/// 结果，保证 compressed_upto 永远不回退、摘要不被旧内容覆盖。
fn desktop_apply_summary(
  ctx : DesktopCtx,
  sid : Int,
  upto : Int,
  summary : String,
) -> Bool {
  if summary == "" {
    return false
  }
  let idx = desktop_session_index(ctx.state.val, sid)
  if idx < 0 {
    return false
  }
  let s = ctx.state.val.sessions[idx]
  if upto <= s.compressed_upto {
    return false
  }
  s.summary = summary
  s.compressed_upto = upto
  true
}

///|
/// 压缩某会话的早期消息（不判断阈值，由调用方决定时机）。
/// 返回 0 = 无可压缩内容 / 1 = 已用本地摘要完成 / 2 = 已排队模型摘要。
fn desktop_compress_session(ctx : DesktopCtx, sid : Int) -> Int {
  let ui = ctx.ui.val
  let keep = desktop_ctx_int(ui.context, "keep_recent")
  let cap = desktop_ctx_int(ui.context, "summary_cap")
  let idx = desktop_session_index(ctx.state.val, sid)
  if idx < 0 {
    return 0
  }
  let s = ctx.state.val.sessions[idx]
  let upto = (s.msgs.length() - keep).clamp(min=0, max=s.msgs.length())
  if upto <= s.compressed_upto {
    return 0
  }
  let prev = s.summary
  let total = desktop_session_chars(s.msgs) + desktop_char_count(s.summary)
  // ---- 模型摘要：后台一次非流式请求，失败回落本地摘要 ----
  if desktop_summary_mode(ui) == "model" {
    match desktop_ui_config(ctx) {
      Some(cfg) =>
        match ctx.tg {
          Some(tg) => {
            let transcript = desktop_fold_transcript(ctx, sid, upto)
            tg.spawn_bg(
              async fn() {
                let (sys, usr) = desktop_model_summary_prompt(prev, transcript, cap)
                let summary = match @mooncoder.model_summary_once(cfg, sys, usr) {
                  Ok(t) => desktop_fit_summary(t, cap)
                  Err(e) => {
                    @mooncoder.log_append(
                      "模型摘要失败，回落本地摘要: sid=\{sid} \{e}",
                    )
                    desktop_local_summary_for(ctx, sid, upto, cap)
                  }
                }
                if desktop_apply_summary(ctx, sid, upto, summary) {
                  @mooncoder.log_append(
                    "会话压缩(模型): sid=\{sid} 折叠 \{upto} 条，摘要 \{desktop_char_count(summary)} 字",
                  )
                  desktop_persist_sessions(ctx)
                  desktop_repaint(ctx)
                }
              },
              no_wait=true,
              allow_failure=true,
            )
            @mooncoder.log_append("会话压缩(模型): sid=\{sid} 已排队，待摘要返回")
            return 2
          }
          None => ()
        }
      None => ()
    }
  }
  // ---- 本地摘要：同步完成，离线可用 ----
  let summary = desktop_local_summary_for(ctx, sid, upto, cap)
  if desktop_apply_summary(ctx, sid, upto, summary) {
    @mooncoder.log_append(
      "会话压缩: sid=\{sid} 折叠前 \{upto} 条，摘要 \{desktop_char_count(summary)} 字，总字符 \{total}",
    )
    1
  } else {
    0
  }
}

///|
/// 会话过大时自动压缩：把较早消息折叠成摘要，最近 N 条保留原文。
/// 原始消息仍完整保留在会话记录里（转录区可查看），只是不再全部发给模型。
fn desktop_maybe_compress(ctx : DesktopCtx, session_id : Int) -> Unit {
  if !desktop_ctx_bool(ctx.ui.val.context, "auto_compress") {
    return
  }
  let threshold = desktop_ctx_int(ctx.ui.val.context, "threshold")
  let idx = desktop_session_index(ctx.state.val, session_id)
  if idx < 0 {
    return
  }
  let total = desktop_session_chars(ctx.state.val.sessions[idx].msgs) +
    desktop_char_count(ctx.state.val.sessions[idx].summary)
  if total <= threshold {
    return
  }
  ignore(desktop_compress_session(ctx, session_id))
}

///|
/// 统计某主会话下的子智能体会话数量。
fn desktop_child_count(st : AppState, parent_id : Int) -> Int {
  let mut n = 0
  for s in st.sessions {
    if s.parent == parent_id {
      n += 1
    }
  }
  n
}

///|
/// 某个父会话是否处于折叠状态（默认展开）。
fn desktop_sidebar_collapsed(collapsed : Map[Int, Bool], id : Int) -> Bool {
  match collapsed.get(id) {
    Some(v) => v
    None => false
  }
}

///|
/// 递归收集某会话的所有后代（按数组顺序），depth 从 1 开始。
/// 父会话已折叠且未处于搜索展开状态时，跳过其整棵子树。
fn desktop_collect_children(
  sessions : Array[Session],
  pid : Int,
  depth : Int,
  collapsed : Map[Int, Bool],
  expand_all : Bool,
  out : Array[(Int, Int)],
  visited : Map[Int, Bool],
) -> Unit {
  // 防御性上限：即使运行期数据被外部因素破坏成环/超深，也绝不无限递归。
  if depth > 64 || out.length() >= 5000 {
    return
  }
  for i, s in sessions {
    if s.parent == pid && !desktop_map_has_int(visited, i) {
      visited.set(i, true)
      out.push((i, depth))
      if expand_all || !desktop_sidebar_collapsed(collapsed, s.id) {
        desktop_collect_children(
          sessions,
          s.id,
          depth + 1,
          collapsed,
          expand_all,
          out,
          visited,
        )
      }
    }
  }
}

///|
/// 侧栏完整树（父子顺序 + 折叠）：不做搜索过滤，供工作区分组复用。
fn desktop_sidebar_tree(
  sessions : Array[Session],
  collapsed : Map[Int, Bool],
  expand_all : Bool,
) -> Array[(Int, Int)] {
  let order : Array[(Int, Int)] = []
  let visited : Map[Int, Bool] = Map([])
  for i, s in sessions {
    if s.parent == 0 && !desktop_map_has_int(visited, i) {
      visited.set(i, true)
      order.push((i, 0))
      // 父会话折叠时整棵子树都不收集（否则 caret 变了但子会话还在）。
      if expand_all || !desktop_sidebar_collapsed(collapsed, s.id) {
        desktop_collect_children(
          sessions,
          s.id,
          1,
          collapsed,
          expand_all,
          order,
          visited,
        )
      }
    }
  }
  // 孤立子会话（父已不存在）仍按根级别显示，避免会话“消失”。
  for i, s in sessions {
    if s.parent != 0 && desktop_session_index_in(sessions, s.parent) < 0 &&
      !desktop_map_has_int(visited, i) {
      visited.set(i, true)
      order.push((i, 0))
    }
  }
  order
}

///|
/// 按 id 查找会话下标（找不到返回 -1）。
fn desktop_session_index_in(sessions : Array[Session], id : Int) -> Int {
  let mut idx = -1
  for i, s in sessions {
    if s.id == id {
      idx = i
    }
  }
  idx
}

fn desktop_session_index(st : AppState, id : Int) -> Int {
  desktop_session_index_in(st.sessions, id)
}

///|
/// 会话的有效工作区：会话自带且仍然存在则用它；否则继承当前全局工作区。
fn desktop_effective_session_workdir(ctx : DesktopCtx, idx : Int) -> String {
  let st = ctx.state.val
  if idx >= 0 && idx < st.sessions.length() {
    let wd = st.sessions[idx].workdir
    if wd != "" && !desktop_is_drive_root(wd) && @mooncoder.js_is_dir(wd) {
      return wd
    }
  }
  ctx.workspace_path.val
}

///|
/// 应用某会话绑定的工作区（切换会话 / 启动恢复 / 新会话）。工作区跟随会话：
/// 每个会话记住自己的工作目录，切回时恢复工具 cwd、插件扫描基准与工作区面板。
fn desktop_apply_session_workdir(ctx : DesktopCtx, idx : Int) -> Unit {
  let st = ctx.state.val
  if idx < 0 || idx >= st.sessions.length() {
    return
  }
  let wd = desktop_effective_session_workdir(ctx, idx)
  if wd == "" || wd == "." || desktop_is_drive_root(wd) {
    return
  }
  // 记录到会话（迁移旧数据：无 workdir 的会话继承当前工作区）。
  st.sessions[idx].workdir = wd
  if wd == ctx.workspace_path.val {
    return
  }
  ctx.workspace_path.val = wd
  ctx.workspace_browse_path.val = wd
  ctx.ui.val = { ..ctx.ui.val, workdir: wd }
  desktop_save_ui(ctx.exe_dir, ctx.ui.val)
  @mooncoder.set_tool_cwd(wd)
  desktop_reload_plugins(ctx)
  desktop_refresh_workspace(ctx)
  desktop_refresh_ws_dirs(ctx)
}

///|
/// 找到或创建某主会话下的子智能体会话（同一 agent 复用同一会话）。
/// 返回子会话 id。调用方随后可继续向该子会话追加消息。
fn desktop_ensure_child_session(ctx : DesktopCtx, parent_id : Int, label : String) -> Int {
  let st = ctx.state.val
  let mut base_wd = ctx.workspace_path.val
  for s in st.sessions {
    if s.parent == parent_id && s.agent_name == label {
      return s.id
    }
    if s.id == parent_id && s.workdir != "" {
      base_wd = s.workdir
    }
  }
  let child = desktop_session_new(label, parent_id, label, base_wd)
  st.sessions.push(child)
  @mooncoder.log_append("创建子智能体会话: \{label} (parent=\{parent_id}, id=\{child.id})")
  child.id
}

///|
/// 把会话转换为请求历史（多轮上下文）。
/// - 若会话已压缩：摘要作为最早的一条 assistant 上下文保留；
/// - 之后只带最近的消息（条数与字符上限由设置 → 上下文决定；0 表示不限制），
///   单条超长截断。
fn desktop_history_msgs(s : Session, max_msgs : Int, max_chars : Int) -> Array[@mooncoder.Msg] {
  let entries : Array[(String, String)] = []
  for i, m in s.msgs {
    if i < s.compressed_upto {
      continue
    }
    entries.push((m.role, m.text))
  }
  let lim_msgs = if max_msgs <= 0 { 1000000 } else { max_msgs }
  let lim_chars = if max_chars <= 0 { 100000000 } else { max_chars }
  let recent = @mooncoder.build_history_msgs(
    entries,
    max_msgs=lim_msgs,
    max_chars=lim_chars,
  )
  let out : Array[@mooncoder.Msg] = []
  if s.summary != "" {
    out.push(@mooncoder.Msg::Assistant("【较早会话摘要】\n" + s.summary))
  }
  for m in recent {
    out.push(m)
  }
  out
}

///|
/// Mask an API key for display (keep the last 4 characters).
fn desktop_mask_key(s : String) -> String {
  let n = desktop_char_count(s)
  if n == 0 {
    return ""
  }
  if n <= 4 {
    return "••••"
  }
  "••••••••" + @mooncoder.js_substr(s, n - 4, 4)
}

///|
/// Last path segment for compact workspace labels.
fn desktop_basename(path : String) -> String {
  let n = desktop_char_count(path)
  if n == 0 {
    return path
  }
  let mut cut = 0
  let mut i = 0
  for ch in path {
    if ch == '\\' || ch == '/' {
      cut = i + 1
    }
    i += 1
  }
  if cut <= 0 {
    path
  } else {
    @mooncoder.js_substr(path, cut, n - cut)
  }
}
