// 工作区运行时：会话操作、侧栏行、队列、工作目录切换、附件与剪贴板（从 main.mbt 拆出）。
///|
/// Push a system notice line into the transcript.
fn desktop_sys_msg(ctx : DesktopCtx, text : String) -> Unit {
  ctx.state.val.msgs.push(desktop_msg("sys", text))
  desktop_repaint(ctx)
}

///|
/// Persist the session list (silent on failure).
/// 走增量：只把变化追加到 sessions.json.journal，不再每次重写整份会话文件。
fn desktop_persist_sessions(ctx : DesktopCtx) -> Unit {
  let st = ctx.state.val
  ctx.last_session_save.val = @mooncoder.js_now_ms()
  desktop_persist_incremental(st.sessions, st.active_session)
}

///|
/// H3: 流式期间的节流持久化（距上次落盘 >3s 才写盘），不只 on_done。
fn desktop_persist_sessions_throttled(ctx : DesktopCtx) -> Unit {
  let now = @mooncoder.js_now_ms()
  if now - ctx.last_session_save.val > 3000.0 {
    desktop_persist_sessions(ctx)
  }
}

///|
/// Toolbar "新建会话": title + keep the current session, open a fresh one.
fn desktop_new_session(ctx : DesktopCtx) -> Unit {
  let st0 = ctx.state.val
  if st0.sessions[st0.active_session].agent_name == "" &&
    st0.sessions[st0.active_session].integration == "" {
    st0.sessions[st0.active_session].title = desktop_session_title(st0.msgs)
  }
  st0.sessions.push(desktop_session_new("新会话", 0, "", ctx.workspace_path.val))
  let idx = st0.sessions.length() - 1
  ctx.state.val = {
    ..st0,
    msgs: st0.sessions[idx].msgs,
    active_session: idx,
    busy: false,
    busy_started: 0.0,
    scroll: 0,
    sidebar_search_focus: false,
    sel_msg_a: -1,
    sel_msg_b: -1,
  }
  ctx.scroll_total_cache.val = 0
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// 侧栏工作区头「＋」：在该工作区下新建会话并切换过去。
fn desktop_new_session_in_workdir(ctx : DesktopCtx, workdir : String) -> Unit {
  desktop_new_session(ctx)
  let st0 = ctx.state.val
  let idx = st0.active_session
  if idx < 0 || idx >= st0.sessions.length() {
    return
  }
  st0.sessions[idx].workdir = workdir
  // 工作区跟随会话：应用该工作区（目录不存在时回退到当前工作区）。
  desktop_apply_session_workdir(ctx, idx)
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// Sidebar click: swap the live transcript with the target session snapshot.
fn desktop_switch_session(
  ctx : DesktopCtx,
  idx : Int,
  hint~ : Bool = true,
) -> Unit {
  let st0 = ctx.state.val
  if idx < 0 || idx >= st0.sessions.length() || idx == st0.active_session {
    return
  }
  // 后台生成模型：切走生成中的会话 → 任务继续在后台写回原会话
  let old_gen = desktop_session_generating(st0, st0.active_session)
  if st0.sessions[st0.active_session].agent_name == "" &&
    st0.sessions[st0.active_session].integration == "" {
    st0.sessions[st0.active_session].title = desktop_session_title(st0.msgs)
  }
  ctx.state.val = {
    ..st0,
    msgs: st0.sessions[idx].msgs,
    active_session: idx,
    busy: desktop_session_generating(st0, idx),
    busy_started: if desktop_session_generating(st0, idx) { st0.busy_started } else { 0.0 },
    scroll: 0,
    sidebar_search_focus: false,
    sel_msg_a: -1,
    sel_msg_b: -1,
  }
  ctx.scroll_total_cache.val = 0
  ctx.wrap_cache.val.clear()
  // 工作区跟随会话：切到目标会话时恢复它自己的工作目录。
  desktop_apply_session_workdir(ctx, idx)
  if old_gen && hint && !ctx.desktop_bg_hint_shown.val {
    ctx.desktop_bg_hint_shown.val = true
    desktop_sys_msg(ctx, "任务已转入后台继续生成，可随时切回查看。")
  }
  ctx.dirty.val = true
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// Sidebar ✕: delete a session; always keep at least one session and stay
/// on a valid one (the neighbor after deletion, or a fresh empty session).
fn desktop_delete_session(ctx : DesktopCtx, idx : Int) -> Unit {
  let st0 = ctx.state.val
  if idx < 0 || idx >= st0.sessions.length() {
    return
  }
  // 生成中的会话删除 → 确认对话框（停止任务 + 删除）
  if desktop_session_generating(st0, idx) {
    ctx.delete_gen_pending.val = idx
    ctx.dirty.val = true
    return
  }
  // 级联删除：删除主会话时一并删除它的子智能体会话（可多层）。
  let doomed : Array[Int] = [st0.sessions[idx].id]
  let mut grew = true
  while grew {
    grew = false
    for s in st0.sessions {
      if doomed.contains(s.parent) && !doomed.contains(s.id) {
        doomed.push(s.id)
        grew = true
      }
    }
  }
  // 被删掉的会话不再需要排队消息 / 折叠状态。
  for did in doomed {
    desktop_queue_forget(ctx, did)
    ctx.sidebar_collapsed.val.remove(did)
  }
  let active_id = st0.sessions[st0.active_session].id
  let kept : Array[Session] = []
  for _, s in st0.sessions {
    if !doomed.contains(s.id) {
      kept.push(s)
    }
  }
  if kept.length() == 0 {
    kept.push(desktop_session_new("新会话", 0, "", ctx.workspace_path.val))
  }
  let mut new_active = -1
  for i, s in kept {
    if s.id == active_id {
      new_active = i
    }
  }
  if new_active < 0 {
    new_active = if idx < kept.length() { idx } else { kept.length() - 1 }
  }
  if new_active < 0 {
    new_active = 0
  }
  ctx.state.val = {
    ..st0,
    msgs: kept[new_active].msgs,
    sessions: kept,
    active_session: new_active,
    scroll: 0,
    sidebar_search_focus: false,
  }
  ctx.scroll_total_cache.val = 0
  // busy 反映新激活会话的生成状态
  ctx.state.val = { ..ctx.state.val, busy: desktop_active_generating(ctx.state.val) }
  ctx.wrap_cache.val.clear()
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
}

///|
/// Sidebar ↻: reload the session list from disk and keep the first valid
/// active session. Unsaved in-memory drafts are discarded intentionally.
fn desktop_reload_sessions(ctx : DesktopCtx) -> Unit {
  // 后台生成模型：重载会丢弃内存中的会话（含生成中任务的任务状态）
  let (sessions, active) = desktop_load_sessions()
  let safe_active = if active < 0 || active >= sessions.length() { 0 } else { active }
  ctx.state.val = {
    ..ctx.state.val,
    msgs: sessions[safe_active].msgs,
    sessions,
    active_session: safe_active,
    busy: false, // 载入的会话 generating 均为 false
    scroll: 0,
    sidebar_search_focus: false,
  }
  ctx.scroll_total_cache.val = 0
  ctx.wrap_cache.val.clear()
  desktop_sys_msg(ctx, "会话列表已刷新。")
}

///|
/// Re-read the listing for the workspace panel (browse path, read-only).
fn desktop_refresh_workspace(ctx : DesktopCtx) -> Unit {
  let mut path = ctx.workspace_browse_path.val
  if path == "" || path == "." || !@mooncoder.js_is_dir(path) {
    path = ctx.workspace_path.val
    ctx.workspace_browse_path.val = path
  }
  let listing = @mooncoder.list_dir_public(path)
  let files : Array[String] = []
  for line in desktop_split_lines(listing) {
    let t = line.trim().to_owned()
    if t != "" && files.length() < 40 {
      files.push(t)
    }
  }
  ctx.workspace_files.val = files
}

///|
/// 工作区面板「浏览」到某个目录：只改变面板显示，不碰 tool cwd / 会话 workdir。
fn desktop_browse_workspace(ctx : DesktopCtx, full : String) -> Unit {
  let trimmed = full.trim().to_owned()
  if trimmed == "" {
    return
  }
  if !@mooncoder.js_is_dir(trimmed) {
    desktop_refresh_workspace(ctx)
    return
  }
  ctx.workspace_browse_path.val = trimmed
  desktop_refresh_workspace(ctx)
  ctx.dirty.val = true
}

///|
/// 侧栏会话列表的行高（条目 rect 42 + 间距，与 emit_sidebar 保持一致）。
const SIDEBAR_ROW_H : Double = 48.0

///|
/// 工作区分组头的高度。
const SIDEBAR_GROUP_H : Double = 34.0

///|
/// 执行者小组折叠头的高度。
const SIDEBAR_SUBGROUP_H : Double = 30.0

///|
/// 是否是多执行者并行产生的执行者子会话。
fn desktop_is_executor_session(s : Session) -> Bool {
  s.agent_name.has_prefix("执行者") || s.title.has_prefix("执行者")
}

///|
/// 侧栏搜索框是否可见：聚焦中或已有搜索词（有词时不收起，避免看不到内容）。
fn desktop_sidebar_search_visible(state : AppState) -> Bool {
  state.sidebar_search_focus || state.sidebar_query != ""
}

///|
/// 侧栏会话列表的视口矩形（与 emit_sidebar 用同一套几何）。
fn desktop_sidebar_list_rect(state : AppState) -> @primitives.Rect {
  let panel_top = HEADER_H + TOOLBAR_H
  let search_h = if desktop_sidebar_search_visible(state) { 38.0 } else { 0.0 }
  let top = panel_top + 178.0 + search_h
  let bottom = state.height - STATUS_H - 6.0
  desktop_rect(
    0.0,
    top,
    SIDEBAR_W,
    (bottom - top).clamp(min=0.0, max=100000.0),
  )
}

///|
/// 会话是否匹配当前搜索词（标题 / 智能体名，大小写不敏感）。
fn desktop_sidebar_match(s : Session, q : String) -> Bool {
  q == "" ||
  desktop_ascii_lower(s.title).contains(q) ||
  desktop_ascii_lower(s.agent_name).contains(q)
}

///|
/// 一条侧栏行：工作区分组头（kind 0）、会话条目（kind 1）或执行者小组头（kind 2）。
priv struct SidebarRow {
  kind : Int
  idx : Int // kind 1: 会话数组下标
  depth : Int // kind 1/2: 父子缩进层级
  key : String // 折叠状态 key（工作区或 #exec:<父会话id>）
  label : String // kind 0/2: 显示名
  count : Int // kind 0/2: 组内会话/执行者数量
  collapsed : Bool // kind 0/2: 是否收起
  workdir : String // kind 0: 工作区路径（保留原始大小写；其它行为空）
}

///|
/// 会话所属工作区（跟随根会话的 workdir；为空则用当前全局工作区）。
fn desktop_sidebar_root_workdir(
  sessions : Array[Session],
  base_workdir : String,
  idx : Int,
) -> String {
  if idx < 0 || idx >= sessions.length() {
    return base_workdir
  }
  let mut root = sessions[idx]
  let mut pid = root.parent
  let mut hops = 0
  while pid != 0 && hops < 64 {
    let ri = desktop_session_index_in(sessions, pid)
    if ri < 0 {
      break
    }
    root = sessions[ri]
    pid = root.parent
    hops += 1
  }
  if root.workdir != "" {
    root.workdir
  } else {
    base_workdir
  }
}

///|
/// 工作区分组的 key（小写路径；空串表示默认工作区）。
fn desktop_sidebar_ws_key(
  sessions : Array[Session],
  base_workdir : String,
  idx : Int,
) -> String {
  desktop_ascii_lower(desktop_sidebar_root_workdir(sessions, base_workdir, idx))
}

///|
/// 工作区分组的显示名。
fn desktop_sidebar_ws_label(
  sessions : Array[Session],
  base_workdir : String,
  idx : Int,
) -> String {
  let wd = desktop_sidebar_root_workdir(sessions, base_workdir, idx)
  if wd == "" {
    "默认工作区"
  } else {
    desktop_basename(wd)
  }
}

///|
/// 按工作区分组后的侧栏行（工作区头 + 会话）。
/// 搜索同时匹配工作区名与会话标题；命中工作区时整组会话都显示。
/// 工作区折叠仅在无搜索词时生效（否则匹配项会被藏起来）。
fn desktop_sidebar_rows(
  sessions : Array[Session],
  base_workdir : String,
  query : String,
  collapsed : Map[Int, Bool],
  ws_collapsed : Map[String, Bool],
) -> Array[SidebarRow] {
  let q = desktop_ascii_lower(query)
  let tree = desktop_sidebar_tree(sessions, collapsed, q != "")
  let keys : Array[String] = []
  let labels : Array[String] = []
  let groups : Array[Array[(Int, Int)]] = []
  for item in tree {
    let (i, _depth) = item
    let key = desktop_sidebar_ws_key(sessions, base_workdir, i)
    let mut gi = -1
    for k, existing in keys {
      if existing == key {
        gi = k
      }
    }
    if gi < 0 {
      keys.push(key)
      labels.push(desktop_sidebar_ws_label(sessions, base_workdir, i))
      groups.push([])
      gi = keys.length() - 1
    }
    groups[gi].push(item)
  }
  let rows : Array[SidebarRow] = []
  for gi, entries in groups {
    let key = keys[gi]
    let label = labels[gi]
    let ws_match = q != "" && desktop_ascii_lower(label).contains(q)
    let item_matches = fn(idx : Int) -> Bool {
      q == "" || ws_match || desktop_sidebar_match(sessions[idx], q)
    }
    // 把同一父会话下连续出现的多个执行者子会话合成一个可点击折叠的小组，
    // 折叠状态复用 ws_collapsed（键为 #exec:<父会话id>），搜索时临时展开。
    let inner_rows : Array[SidebarRow] = []
    let mut ei = 0
    let n_entries = entries.length()
    while ei < n_entries {
      let (i, depth) = entries[ei]
      if depth >= 1 && desktop_is_executor_session(sessions[i]) {
        let parent_id = sessions[i].parent
        let mut run_end = ei + 1
        while run_end < n_entries {
          let (j, d2) = entries[run_end]
          if d2 == depth && sessions[j].parent == parent_id &&
            desktop_is_executor_session(sessions[j]) {
            run_end += 1
          } else {
            break
          }
        }
        let kept : Array[Int] = []
        for k in ei..<run_end {
          let (j, _d) = entries[k]
          if item_matches(j) {
            kept.push(j)
          }
        }
        if kept.length() >= 2 {
          let exec_key = "#exec:" + parent_id.to_string()
          let stored_exec = match ws_collapsed.get(exec_key) {
            Some(v) => v
            None => false
          }
          let exec_collapsed = stored_exec && q == ""
          inner_rows.push({
            kind: 2,
            idx: 0,
            depth,
            key: exec_key,
            label: "执行者",
            count: kept.length(),
            collapsed: exec_collapsed,
            workdir: "",
          })
          if !exec_collapsed {
            for j in kept {
              inner_rows.push({
                kind: 1,
                idx: j,
                depth: depth + 1,
                key: exec_key,
                label: "",
                count: 0,
                collapsed: false,
                workdir: "",
              })
            }
          }
        } else {
          for j in kept {
            inner_rows.push({
              kind: 1,
              idx: j,
              depth,
              key: "",
              label: "",
              count: 0,
              collapsed: false,
              workdir: "",
            })
          }
        }
        ei = run_end
        continue
      }
      if item_matches(i) {
        inner_rows.push({
          kind: 1,
          idx: i,
          depth,
          key: "",
          label: "",
          count: 0,
          collapsed: false,
          workdir: "",
        })
      }
      ei += 1
    }
    if inner_rows.length() == 0 {
      continue
    }
    let mut session_count = 0
    for r in inner_rows {
      if r.kind == 1 {
        session_count += 1
      }
    }
    let stored = match ws_collapsed.get(key) {
      Some(v) => v
      None => false
    }
    let group_collapsed = stored && q == ""
    rows.push({
      kind: 0,
      idx: 0,
      depth: 0,
      key,
      label,
      count: session_count,
      collapsed: group_collapsed,
      workdir: desktop_sidebar_root_workdir(sessions, base_workdir, entries[0].0),
    })
    if !group_collapsed {
      for r in inner_rows {
        rows.push(r)
      }
    }
  }
  rows
}

///|
/// 侧栏内容总高度（像素），用于滚动条与滚动范围。
fn desktop_sidebar_content_height(rows : Array[SidebarRow]) -> Double {
  let mut h = 0.0
  for row in rows {
    h += if row.kind == 0 {
      SIDEBAR_GROUP_H
    } else if row.kind == 2 {
      SIDEBAR_SUBGROUP_H
    } else {
      SIDEBAR_ROW_H
    }
  }
  h
}

///|
/// 排队消息面板的固定高度（最多显示 QUEUE_MAX_CARDS 张卡片）。
const QUEUE_HEADER_H : Double = 18.0
const QUEUE_CARD_H : Double = 30.0
const QUEUE_MAX_CARDS : Int = 3

fn desktop_queue_height(count : Int) -> Double {
  if count <= 0 {
    0.0
  } else {
    let shown = count.clamp(min=1, max=QUEUE_MAX_CARDS)
    QUEUE_HEADER_H + shown.to_double() * QUEUE_CARD_H + 2.0
  }
}

///|
/// 当前激活会话的排队消息（按加入顺序）。
fn desktop_queue_active(ctx : DesktopCtx) -> Array[String] {
  let st = ctx.state.val
  let out : Array[String] = []
  if st.active_session < 0 || st.active_session >= st.sessions.length() {
    return out
  }
  let sid = st.sessions[st.active_session].id
  for pair in ctx.session_queue.val {
    let (qid, text) = pair
    if qid == sid {
      out.push(text)
    }
  }
  out
}

///|
/// 往某会话的队列尾部追加一条消息。
fn desktop_queue_add(ctx : DesktopCtx, sid : Int, text : String) -> Unit {
  let q = ctx.session_queue.val
  q.push((sid, text))
  ctx.session_queue.val = q
}

///|
/// 插到某会话队列最前面（Ctrl+Enter 插话优先发送）。
fn desktop_queue_prepend(ctx : DesktopCtx, sid : Int, text : String) -> Unit {
  let q : Array[(Int, String)] = [(sid, text)]
  for pair in ctx.session_queue.val {
    q.push(pair)
  }
  ctx.session_queue.val = q
}

///|
/// 删除某会话队列中第 index 条（index 为该会话内的序号）。
fn desktop_queue_remove(ctx : DesktopCtx, sid : Int, index : Int) -> Unit {
  let q : Array[(Int, String)] = []
  let mut seen = 0
  for pair in ctx.session_queue.val {
    let (qid, _) = pair
    if qid == sid {
      if seen == index {
        seen += 1
        continue
      }
      seen += 1
    }
    q.push(pair)
  }
  ctx.session_queue.val = q
}

///|
/// 取出某会话队列中第 index 条并从队列移除（index 为该会话内的序号）。
fn desktop_queue_take(ctx : DesktopCtx, sid : Int, index : Int) -> String? {
  let q : Array[(Int, String)] = []
  let mut found : String? = None
  let mut seen = 0
  for pair in ctx.session_queue.val {
    let (qid, text) = pair
    if qid == sid {
      if seen == index {
        found = Some(text)
        seen += 1
        continue
      }
      seen += 1
    }
    q.push(pair)
  }
  ctx.session_queue.val = q
  found
}

///|
/// 编辑排队消息：把它从队列取出放到输入框（输入框非空时不动，避免吞掉草稿）。
fn desktop_queue_edit(ctx : DesktopCtx, sid : Int, index : Int) -> Unit {
  if ctx.state.val.input.trim() != "" {
    desktop_sys_msg(ctx, "输入框已有内容；请先清空或发送，再编辑排队消息。")
    return
  }
  match desktop_queue_take(ctx, sid, index) {
    Some(text) => {
      ctx.state.val = {
        ..ctx.state.val,
        input: text,
        input_caret: text.length(),
        input_anchor: text.length(),
        input_view_row: 0,
        input_view_manual: false,
        input_manual_caret: 0,
        input_focused: true,
      }
      ctx.dirty.val = true
      desktop_repaint(ctx)
    }
    None => ()
  }
}

///|
/// 立即发送某条排队消息：生成中则请求停止当前生成并把它插到队首（停止后
/// 由 `desktop_maybe_flush_queue` 先发它）；空闲时直接提交。
fn desktop_queue_send_now(ctx : DesktopCtx, sid : Int, index : Int) -> Unit {
  let st = ctx.state.val
  if st.active_session < 0 || st.active_session >= st.sessions.length() ||
    st.sessions[st.active_session].id != sid {
    return
  }
  match desktop_queue_take(ctx, sid, index) {
    Some(text) => {
      if desktop_active_generating(st) {
        desktop_queue_prepend(ctx, sid, text)
        st.sessions[st.active_session].stop_requested = true
        ctx.state.val = { ..ctx.state.val, busy: true }
        desktop_sys_msg(ctx, "已请求停止当前生成；停止后立即发送这条排队消息。")
      } else {
        let cur = ctx.state.val
        ctx.state.val = {
          ..cur,
          input: text,
          input_caret: text.length(),
          input_anchor: text.length(),
          input_view_row: 0,
          input_view_manual: false,
          input_manual_caret: 0,
        }
        desktop_submit(ctx)
        ctx.dirty.val = true
      }
      desktop_repaint(ctx)
    }
    None => ()
  }
}

///|
/// 清空某会话的全部排队消息。
fn desktop_queue_clear(ctx : DesktopCtx, sid : Int) -> Unit {
  let q : Array[(Int, String)] = []
  for pair in ctx.session_queue.val {
    let (qid, _) = pair
    if qid != sid {
      q.push(pair)
    }
  }
  ctx.session_queue.val = q
}

///|
/// 取出某会话队列的第一条（没有则返回 None）。
fn desktop_queue_take_first(ctx : DesktopCtx, sid : Int) -> String? {
  let q : Array[(Int, String)] = []
  let mut found : String? = None
  for pair in ctx.session_queue.val {
    let (qid, text) = pair
    if qid == sid && found is None {
      found = Some(text)
    } else {
      q.push(pair)
    }
  }
  ctx.session_queue.val = q
  found
}

///|
/// 会话被删除后清掉它的队列，避免内存里残留永远不会发送的消息。
fn desktop_queue_forget(ctx : DesktopCtx, sid : Int) -> Unit {
  desktop_queue_clear(ctx, sid)
}

///|
/// 生成结束后自动发送该会话队列里的下一条消息。
fn desktop_maybe_flush_queue(ctx : DesktopCtx) -> Unit {
  let st = ctx.state.val
  let sid = if st.active_session >= 0 && st.active_session < st.sessions.length() {
    st.sessions[st.active_session].id
  } else {
    -1
  }
  let gen = desktop_active_generating(st)
  // 只给「当前激活会话」发：后台会话的队列等用户切回来再继续。
  if sid < 0 || gen || desktop_queue_active(ctx).length() == 0 {
    return
  }
  match desktop_queue_take_first(ctx, sid) {
    Some(text) => {
      let cur = ctx.state.val
      ctx.state.val = {
        ..cur,
        input: text,
        input_caret: text.length(),
        input_anchor: text.length(),
        input_view_row: 0,
        input_view_manual: false,
        input_manual_caret: 0,
      }
      desktop_submit(ctx)
      ctx.dirty.val = true
    }
    None => ()
  }
}

///|
/// 目录的上级路径；盘符根 / 相对路径 / 无法解析时返回 ""（不显示「上级」）。
fn desktop_parent_dir(path : String) -> String {
  let p = path.trim().to_owned()
  if p == "" || p == "." {
    return ""
  }
  let mut end = p.length()
  while end > 0 {
    let ch = p[end - 1]
    if ch == '\\' || ch == '/' {
      end -= 1
    } else {
      break
    }
  }
  if end <= 0 {
    return ""
  }
  let trimmed = p[:end].to_owned()
  // 盘符根（C: / C:\）没有上级。
  if trimmed.length() <= 2 && trimmed.length() >= 1 &&
    trimmed[trimmed.length() - 1] == ':' {
    return ""
  }
  let mut i = end
  while i > 0 {
    let ch = trimmed[i - 1]
    if ch == '\\' || ch == '/' {
      let parent = trimmed[:i - 1].to_owned()
      // 去掉多余末尾分隔符后仍为盘符根 / 空则视为无上级。
      if parent == "" {
        return ""
      }
      if parent.length() == 2 && parent[1] == ':' {
        return ""
      }
      return parent
    }
    i -= 1
  }
  ""
}

///|
/// Sub-directory candidates for the input-row workspace dropdown.
fn desktop_refresh_ws_dirs(ctx : DesktopCtx) -> Unit {
  let base = ctx.workspace_path.val
  let listing = @mooncoder.list_dir_public(base)
  let dirs : Array[String] = []
  for line in desktop_split_lines(listing) {
    let t = line.trim().to_owned()
    if t == "" || t.has_prefix("$") {
      continue
    }
    let full = desktop_join_path(base, t)
    if @mooncoder.js_is_dir(full) {
      dirs.push(t)
      if dirs.length() >= 30 {
        break
      }
    }
  }
  ctx.workspace_dirs.val = dirs
}

///|
/// 把工作区切换为任意绝对路径（目录选择框 / 子目录跳转共用）。
/// 工作区跟随会话：写入当前会话的 workdir 并持久化。
fn desktop_set_workspace(
  ctx : DesktopCtx,
  full : String,
  quiet~ : Bool = false,
) -> Unit {
  let trimmed = full.trim().to_owned()
  if trimmed == "" {
    return
  }
  if desktop_is_drive_root(trimmed) {
    desktop_sys_msg(ctx, "工作区不能是盘符根目录，请选择具体文件夹。")
    return
  }
  if !@mooncoder.js_is_dir(trimmed) {
    desktop_sys_msg(ctx, "目录不存在: \{trimmed}")
    return
  }
  @mooncoder.set_tool_cwd(trimmed)
  ctx.workspace_path.val = trimmed
  // 显式切换工作区时，浏览路径回到新的根目录。
  ctx.workspace_browse_path.val = trimmed
  ctx.ui.val = { ..ctx.ui.val, workdir: trimmed }
  desktop_save_ui(ctx.exe_dir, ctx.ui.val)
  let st = ctx.state.val
  if st.active_session >= 0 && st.active_session < st.sessions.length() {
    st.sessions[st.active_session].workdir = trimmed
  }
  // 工作目录变化后，插件发现基准也随之变化
  desktop_reload_plugins(ctx)
  desktop_refresh_workspace(ctx)
  desktop_refresh_ws_dirs(ctx)
  desktop_persist_sessions(ctx)
  if !quiet {
    desktop_sys_msg(ctx, "工作区已切换为 \{trimmed}")
  }
}

///|
/// 弹出系统目录选择框，可跳到任意父级 / 其他盘；取消则不改变工作区。
fn desktop_pick_workspace(ctx : DesktopCtx) -> Unit {
  let start = if ctx.workspace_path.val == "." { "" } else { ctx.workspace_path.val }
  @mooncoder.log_append("目录选择: 打开，起点=\{start}")
  let picked = @mooncoder.js_pick_folder(start)
  @mooncoder.log_append("目录选择: 结果=\{picked}")
  if picked.trim() == "" {
    return
  }
  desktop_set_workspace(ctx, picked)
  desktop_repaint(ctx)
}

///|
/// 侧栏「新建工作区」：选择一个目录，并在该目录下新建绑定工作区的会话。
fn desktop_new_workspace(ctx : DesktopCtx) -> Unit {
  let start = if ctx.workspace_path.val == "." { "" } else { ctx.workspace_path.val }
  let picked = @mooncoder.js_pick_folder(start).trim().to_owned()
  if picked == "" {
    return
  }
  if desktop_is_drive_root(picked) {
    desktop_sys_msg(ctx, "工作区不能是盘符根目录，请选择具体文件夹。")
    return
  }
  if !@mooncoder.js_is_dir(picked) {
    desktop_sys_msg(ctx, "目录不存在: \{picked}")
    return
  }
  desktop_new_session(ctx)
  desktop_set_workspace(ctx, picked, quiet=true)
  desktop_sys_msg(ctx, "已新建工作区会话: \{picked}")
  desktop_repaint(ctx)
}

///|
/// Switch the agent working directory (affects run_command / list_dir cwd).
fn desktop_switch_workdir(ctx : DesktopCtx, dir : String) -> Unit {
  let base = ctx.workspace_path.val
  let full = desktop_join_path(base, dir)
  desktop_set_workspace(ctx, full)
}

///|
/// 附件类型分类：0=文本 1=图片 2=其它二进制（按扩展名）。
fn desktop_att_kind(path : String) -> Int {
  let lower = desktop_ascii_lower(path)
  let cur = StringBuilder()
  for ch in lower {
    if ch == '.' {
      cur.reset() // 每个点号重置：只保留最后一个点之后的部分
    } else if ch == '\\' || ch == '/' || ch == '\n' {
      cur.reset()
    } else {
      cur.write_char(ch)
    }
  }
  let e = ".\{cur}"
  if e == ".png" || e == ".jpg" || e == ".jpeg" || e == ".gif" ||
    e == ".bmp" || e == ".webp" || e == ".ico" {
    return 1
  }
  if e == ".docx" || e == ".xlsx" || e == ".pptx" {
    return 3
  }
  if e == ".txt" || e == ".md" || e == ".py" || e == ".js" ||
    e == ".ts" || e == ".json" || e == ".c" || e == ".h" ||
    e == ".cpp" || e == ".mbt" || e == ".yaml" || e == ".yml" ||
    e == ".toml" || e == ".html" || e == ".css" || e == ".csv" ||
    e == ".log" || e == ".bat" || e == ".ps1" || e == ".sh" ||
    e == ".moon_pkg" || e == ".mod" {
    return 0
  }
  2
}

///|
/// 附件 chip 前缀（BMP 内字符，emoji 不用——gpui 拒绝非 BMP）。
fn desktop_att_tag(kind : Int) -> String {
  match kind {
    0 => "[T]"
    1 => "[I]"
    3 => "[O]"
    _ => "[B]"
  }
}

///|
/// 文件名（去目录）。
fn desktop_att_name(path : String) -> String {
  let mut cut = -1
  let mut i = 0
  for ch in path {
    if ch == '\\' || ch == '/' {
      cut = i
    }
    i += 1
  }
  if cut >= 0 && cut + 1 < path.length() {
path[cut + 1:path.length()].to_owned()
  } else {
    path
  }
}

///|
/// 附件按钮: pick a file and record its path only（不读内容——图片/大文件
/// 同步读取会阻塞主线程导致卡死）。发送时按类型处理。
fn desktop_attach_file(ctx : DesktopCtx) -> Unit {
  let path = desktop_pick_file()
  if path == "" {
    return // cancelled
  }
  let st = ctx.state.val
  let mut exists = false
  for a in st.attachments {
    if a == path {
      exists = true
    }
  }
  if !exists {
    st.attachments.push(path)
    ctx.state.val = { ..st }
  }
  desktop_repaint(ctx)
}

///|
/// 移除指定下标的附件。
fn desktop_remove_attachment(ctx : DesktopCtx, idx : Int) -> Unit {
  let st = ctx.state.val
  if idx < 0 || idx >= st.attachments.length() {
    return
  }
  let kept : Array[String] = []
  for i, a in st.attachments {
    if i != idx {
      kept.push(a)
    }
  }
  ctx.state.val = { ..st, attachments: kept }
  desktop_repaint(ctx)
}

///|
/// 发送前把附件内容拼进 prompt：文本类读内容（100KB 截断），
/// 图片/二进制只给路径（agent 可用工具按需处理）。
///|
/// 文本/二进制附件的 prompt 注入（图片走多模态直发，不在此拼路径引用——
/// 仅留一行提示告知模型图片已随消息提供）。
fn desktop_attachments_prompt(atts : Array[String]) -> String {
  let sb = StringBuilder()
  for a in atts {
    let kind = desktop_att_kind(a)
    let name = desktop_att_name(a)
    if kind == 0 {
      let mut content = @mooncoder.js_read_file(a)
      if content.has_prefix("ERROR") {
        content = "（读取失败）"
      }
      if content.length() > 100000 {
        content = @mooncoder.js_substr(content, 0, 100000) + "\n…（截断）"
      }
      sb.write_string("[附件: \{name}]\n\{content}\n\n")
    } else if kind == 1 {
      sb.write_string("[图片: \{name} 已随消息提供（多模态）]\n\n")
    } else if kind == 3 {
      sb.write_string(
        "[Office 文档: \{a}]（agent 可用 read_office_document 工具读取内容）\n\n",
      )
    } else {
      sb.write_string(
        "[二进制文件: \{a}]（二进制文件，无法直接查看内容；不要读取该文件。如需相关信息请直接询问用户）\n\n",
      )
    }
  }
  sb.to_string()
}

///|
/// 收集图片附件路径（多模态直发；>10MB 拒绝并提示）。
fn desktop_collect_image_paths(
  ctx : DesktopCtx,
  atts : Array[String],
) -> Array[String] {
  let out : Array[String] = []
  for a in atts {
    if desktop_att_kind(a) == 1 {
      let size = @mooncoder.js_path_size(a)
      if size > 10_000_000 {
        desktop_sys_msg(ctx, "图片附件过大（\{size} 字节 >10MB），已跳过: \{a}")
        continue
      }
      out.push(a)
    }
  }
  out
}

///|
/// Ctrl+Shift+C: copy the last AI message to the clipboard.
fn desktop_copy_last_ai(ctx : DesktopCtx) -> Unit {
  let mut text = ""
  let msgs = ctx.state.val.msgs
  let mut i = msgs.length()
  while i > 0 {
    i -= 1
    if msgs[i].role == "ai" && msgs[i].text != "" {
      text = msgs[i].text
      break
    }
  }
  if text == "" {
    desktop_sys_msg(ctx, "没有可复制的 AI 消息。")
    return
  }
  match ctx.host.write_clipboard(text) {
    Ok(_) =>
      desktop_sys_msg(ctx, "已复制最后一条 AI 消息（\{desktop_char_count(text)} 字）。")
    Err(_) => desktop_sys_msg(ctx, "复制失败。")
  }
}

///|
/// Ctrl+V: insert clipboard text at the input caret (replacing selection).
fn desktop_paste_clipboard(ctx : DesktopCtx) -> Unit {
  match ctx.host.read_clipboard() {
    Ok(text) =>
      if text != "" {
        if !ctx.state.val.input_focused {
          ctx.state.val = { ..ctx.state.val, input_focused: true }
        }
        desktop_input_insert(ctx, text)
        desktop_repaint(ctx)
      }
    Err(_) => ()
  }
}

///|
/// Copy the input selection (returns false when there is no selection).
fn desktop_input_copy(ctx : DesktopCtx) -> Bool {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  if a == b {
    return false
  }
  let text = @mooncoder.js_substr(state.input, a, b - a)
  match ctx.host.write_clipboard(text) {
    Ok(_) => true
    Err(_) => false
  }
}

///|
/// Ctrl+X: cut the input selection.
fn desktop_input_cut(ctx : DesktopCtx) -> Bool {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  if a == b {
    return false
  }
  let text = @mooncoder.js_substr(state.input, a, b - a)
  match ctx.host.write_clipboard(text) {
    Ok(_) => {
      let next = desktop_splice_text(state.input, a, b, "")
      ctx.state.val = { ..state, input: next, input_caret: a, input_anchor: a }
      ctx.dirty.val = true
      true
    }
    Err(_) => false
  }
}
