// 异步任务执行：危险操作确认、多 Agent 流程、队列插入与提交入口（从 main.mbt 拆出）。

// 工具结果写入界面/会话日志的显示上限（与 session.mbt 的持久化上限对齐）。
// 原为 200 字符，会把搜索结果、网页正文截断到只剩一行，看不到具体内容。
const TOOL_RESULT_LOG_CAP : Int = 4000
///|
/// 危险操作确认（全局串行）：并行执行者 / 后台会话可能同时请求确认，
/// 单一 pending_confirm 槽位若被覆盖，前一个确认会永远等不到结果而卡住。
async fn desktop_confirm_tool(
  ctx : DesktopCtx,
  name : String,
  args : String,
  cancelled~ : () -> Bool = fn() { false },
) -> Bool {
  // 完全权限：不再逐个弹窗确认（用户已在输入区显式授权）。
  if !desktop_sandbox_paths(ctx) {
    @mooncoder.log_append("confirm \{name}: 完全权限模式，直接放行")
    return true
  }
  if ctx.session_allow.val.contains(name) {
    @mooncoder.log_append("confirm \{name}: allowlist 命中，直接放行")
    return true
  }
  // 排队：同一时刻只展示一个确认弹窗，避免并行执行者互相覆盖。
  while ctx.confirm_lock.val && !ctx.done.val && !cancelled() {
    @async.sleep(50)
  }
  if ctx.done.val || cancelled() {
    @mooncoder.log_append("confirm \{name}: 已停止，放弃确认")
    return false
  }
  // 排队期间可能有别的任务选择“总是允许”，拿到锁后重新检查。
  if ctx.session_allow.val.contains(name) {
    @mooncoder.log_append("confirm \{name}: 排队期间已加入 allowlist，直接放行")
    return true
  }
  ctx.confirm_lock.val = true
  defer {
    ctx.pending_confirm.val = None
    ctx.confirm_lock.val = false
  }
  @mooncoder.log_append("confirm \{name}: allowlist 未命中，弹窗确认")
  let decision : Ref[Int] = Ref(0)
  // 给确认弹窗一份人类可读摘要（命令 / 脚本 / 参数 / 超时 / 写入预览），
  // 而不是原始参数 JSON。
  ctx.pending_confirm.val = Some({
    name,
    args: @mooncoder.describe_tool_call(name, args),
    decision,
  })
  desktop_repaint(ctx)
  // All MoonBit code runs on the main thread under the gpui-driven external
  // event loop, so sleeping here lets pointer events flow and the UI writes
  // `decision` — the agent task just suspends. 用户停止或会话删除时立即结束等待，
  // 避免确认弹窗把 agent 永久挂住。
  while decision.val == 0 && !ctx.done.val && !cancelled() {
    @async.sleep(50)
  }
  if decision.val == 0 && (ctx.done.val || cancelled()) {
    @mooncoder.log_append("confirm \{name}: 等待确认期间已停止，视为拒绝")
    desktop_repaint(ctx)
    return false
  }
  if decision.val == 2 {
    ctx.session_allow.val.set(name, true)
    @mooncoder.log_append("confirm \{name}: 总是允许 → allowlist 已写入")
  }
  desktop_repaint(ctx)
  decision.val == 1 || decision.val == 2
}

///|
/// Multi-agent submission: planner → executor → verify/fix → reviewer.
/// Each stage streams into its own sub-agent message so the transcript of every
/// sub-agent (text, reasoning, tool calls) stays independently viewable.
async fn desktop_run_multi_agent(
  ctx : DesktopCtx,
  config : @mooncoder.Config,
  prompt : String,
  origin_alive~ : () -> Bool,
  origin_is_active~ : () -> Bool,
  origin_stop~ : () -> Bool,
  origin_msgs : Array[ChatMsg],
  history : Array[@mooncoder.Msg],
  task_session_id : Int,
  task_workdir : String,
) -> Unit {
  // 兜底清理：无论 pipeline 正常结束、报错还是被取消，都必须清掉主会话与
  // 所有子会话的 generating / stop_requested，否则执行者子会话会一直显示“生成中”。
  let finish_cleanup = fn() {
    let st = ctx.state.val
    for s in st.sessions {
      if s.id == task_session_id || s.parent == task_session_id {
        s.generating = false
        s.stop_requested = false
      }
    }
    ctx.state.val = {
      ..ctx.state.val,
      busy: desktop_active_generating(ctx.state.val),
    }
    desktop_persist_sessions(ctx)
    desktop_repaint(ctx)
  }
  defer finish_cleanup()
  // 清理旧版本并行路径残留的空占位「执行者」子会话（没有任何 AI 输出/工具记录），
  // 避免侧栏出现一个永远空白、让人看不懂的执行者条目。
  let clean_st = ctx.state.val
  let act_id = if clean_st.active_session >= 0 &&
    clean_st.active_session < clean_st.sessions.length() {
    clean_st.sessions[clean_st.active_session].id
  } else {
    -1
  }
  let kept_sessions : Array[Session] = []
  let mut removed_stale = false
  for s in clean_st.sessions {
    let mut drop = false
    if s.parent == task_session_id && !s.generating && s.agent_name == "执行者" {
      let mut has_ai = false
      for m in s.msgs {
        if m.role == "ai" &&
          (m.text.trim().to_owned() != "" ||
            m.reasoning.trim().to_owned() != "" ||
            m.tool_log.length() > 0 ||
            m.diffs.length() > 0) {
          has_ai = true
        }
      }
      if !has_ai {
        drop = true
      }
    }
    if drop {
      removed_stale = true
    } else {
      kept_sessions.push(s)
    }
  }
  if removed_stale {
    let new_idx = if act_id >= 0 {
      desktop_session_index_in(kept_sessions, act_id)
    } else {
      clean_st.active_session
    }
    ctx.state.val = {
      ..clean_st,
      sessions: kept_sessions,
      active_session: if new_idx >= 0 { new_idx } else { 0 },
    }
    desktop_persist_sessions_throttled(ctx)
  }
  // 上一次异常退出的执行者子会话可能残留生成态，本轮开始前先清一遍。
  for s in ctx.state.val.sessions {
    if s.parent == task_session_id {
      s.generating = false
      s.stop_requested = false
    }
  }
  // 稳定寻址（审计 P1）：只持有 (会话 id, 消息 id)，写入时重新解析。
  // 会话被压缩（msgs 数组被重建）/ 被删除后写不中 → 丢弃，绝不落到别的消息上。
  let stage_mid = Ref(0)
  let got_output = Ref(false)
  // 当前阶段对应的子智能体会话（跨会话管理：侧栏可见 / 可打开 / 可续聊）。
  let child_id = Ref(-1)
  let child_mid = Ref(0)
  // 并行执行者视图：执行者下标 → (origin 消息 mid, 子会话 id, 子会话消息 mid)。
  // 每名执行者有独立的侧栏子会话与转录，互不交错。
  let exec_views : Ref[Map[Int, (Int, Int, Int)]] = Ref(Map([]))
  // 每名执行者最近一次文件写入前的快照（按执行者下标隔离，避免并行错配）。
  let exec_pending : Ref[Map[Int, PendingFileEdit]] = Ref(Map([]))
  // 规划者/单执行者路径的待结算文件编辑快照。
  let planner_pending : Ref[PendingFileEdit?] = Ref(None)
  // 写入原语：mid <= 0 或目标已消失返回 false（调用方据此跳过持久化 / 重绘）。
  let write_msg = fn(sid : Int, mid : Int, f : (ChatMsg) -> Unit) -> Bool {
    if mid <= 0 {
      return false
    }
    desktop_msg_with(ctx.state.val.sessions, sid, mid, f)
  }
  // 规划阶段先按普通 mooncoder 回复展示：只有确认是实际任务（规划者调用工具，
  // 或流水线进入执行/验证/审查阶段）才升级为「协作 · 规划者」消息并创建规划者子会话。
  // 这样开启多 Agent 时的简单问答不会出现规划横幅与空的子会话。
  let planner_provisional = Ref(false)
  let planner_agent_title = Ref("")
  let promote_planner = fn() {
    if !planner_provisional.val {
      return
    }
    planner_provisional.val = false
    if stage_mid.val <= 0 {
      return
    }
    let title = planner_agent_title.val
    let copy_text = Ref("")
    let copy_reasoning = Ref("")
    let copy_tools : Array[String] = []
    let copy_diffs : Array[FileDiff] = []
    let main_ok = write_msg(task_session_id, stage_mid.val, fn(m) {
      if m.agent == "" {
        m.agent = title
      }
      copy_text.val = m.text
      copy_reasoning.val = m.reasoning
      for t in m.tool_log {
        copy_tools.push(t)
      }
      for d in m.diffs {
        copy_diffs.push(d)
      }
    })
    if !main_ok {
      return
    }
    let label = desktop_collab_agent_label("规划")
    let cid = desktop_ensure_child_session(ctx, task_session_id, label)
    child_id.val = cid
    child_mid.val = 0
    let st = ctx.state.val
    let ci = desktop_session_index(st, cid)
    if ci >= 0 {
      let cs = st.sessions[ci]
      // 其他子会话不再显示生成中
      for s2 in st.sessions {
        if s2.parent == task_session_id && s2.id != cid {
          s2.generating = false
        }
      }
      if cs.msgs.length() == 0 {
        cs.msgs.push(desktop_msg("user", "任务：\{prompt}"))
      }
      cs.msgs.push(desktop_msg("sys", "—— " + title + " ——"))
      let cm = desktop_msg("ai", copy_text.val)
      cm.reasoning = copy_reasoning.val
      for t in copy_tools {
        cm.tool_log.push(t)
      }
      for d in copy_diffs {
        cm.diffs.push(d)
      }
      child_mid.val = cm.mid
      cs.msgs.push(cm)
      cs.title = label
      cs.generating = true
    }
    desktop_persist_sessions_throttled(ctx)
    if origin_is_active() {
      desktop_repaint(ctx)
    }
  }
  // 每个阶段同时写入两条转录：主会话（带子 Agent 标签）与独立子会话。
  let begin_stage = fn(name : String, desc : String) {
    if !origin_alive() {
      return
    }
    if name == "规划" && stage_mid.val == 0 && !planner_provisional.val {
      let label = desktop_collab_agent_label(name)
      let title = if desc == "" { label } else { label + " · " + desc }
      planner_agent_title.val = title
      planner_provisional.val = true
      let stage_msg = desktop_msg("ai", "")
      stage_mid.val = stage_msg.mid
      origin_msgs.push(stage_msg)
      got_output.val = false
      child_id.val = -1
      child_mid.val = 0
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
      return
    }
    if planner_provisional.val {
      promote_planner()
    }
    if stage_mid.val > 0 {
      ignore(write_msg(task_session_id, stage_mid.val, fn(prev) {
        if prev.text == "" && prev.reasoning == "" && prev.tool_log.length() == 0 {
          prev.text = "（本阶段无输出）"
        }
      }))
    }
    let label = desktop_collab_agent_label(name)
    let title = if desc == "" { label } else { label + " · " + desc }
    let stage_msg = desktop_agent_msg(title, "")
    stage_mid.val = stage_msg.mid
    origin_msgs.push(stage_msg)
    got_output.val = false
    // 为当前阶段准备一个可独立打开的 child session。
    let cid = desktop_ensure_child_session(ctx, task_session_id, label)
    child_id.val = cid
    child_mid.val = 0
    let st = ctx.state.val
    let ci = desktop_session_index(st, cid)
    if ci >= 0 {
      let cs = st.sessions[ci]
      // 其他子会话不再显示生成中
      for s2 in st.sessions {
        if s2.parent == task_session_id && s2.id != cid {
          s2.generating = false
        }
      }
      if cs.msgs.length() == 0 {
        cs.msgs.push(desktop_msg("user", "任务：\{prompt}"))
      }
      cs.msgs.push(desktop_msg("sys", if desc == "" { "—— \{label} ——" } else { "—— \{label} · \{desc} ——" }))
      let cm = desktop_msg("ai", "")
      child_mid.val = cm.mid
      cs.msgs.push(cm)
      cs.title = label
      cs.generating = true
    }
    desktop_persist_sessions_throttled(ctx)
    if origin_is_active() {
      desktop_repaint(ctx)
    }
  }
  let append = fn(s : String) {
    if !origin_alive() || stage_mid.val <= 0 {
      return
    }
    if s != "" {
      got_output.val = true
      ignore(write_msg(task_session_id, stage_mid.val, fn(m) { m.text = m.text + s }))
      // 同步写入子智能体会话转录
      ignore(write_msg(child_id.val, child_mid.val, fn(m) { m.text = m.text + s }))
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
    }
  }
  // ---- 并行执行者回调（多执行者时每人有独立子会话与消息）----
  let exec_begin = fn(
    idx : Int,
    total : Int,
    desc : String,
    task_brief : String,
    full_prompt : String,
  ) -> Unit {
    if !origin_alive() {
      return
    }
    // 并行执行者路径不会先触发 on_stage("执行")，这里同样把暂存的规划阶段升级为协作消息。
    if planner_provisional.val {
      promote_planner()
    }
    let label = "执行者 \{idx + 1}/\{total}"
    let title = if desc == "" { label } else { label + " · " + desc }
    // 主会话与子会话都先显示规划者分配的任务清单，避免打开执行者只见空内容、
    // 不知道自己在执行什么；随后流式输出接在清单之后。
    let assignment = if task_brief.trim().to_owned() == "" {
      ""
    } else {
      "📋 规划者分配的任务：\n" + task_brief + "\n\n"
    }
    let om = desktop_agent_msg(title, assignment)
    let omid = om.mid
    origin_msgs.push(om)
    let cid = desktop_ensure_child_session(ctx, task_session_id, label)
    let mut cmid = 0
    let st = ctx.state.val
    let ci = desktop_session_index(st, cid)
    if ci >= 0 {
      let cs = st.sessions[ci]
      // 子会话保留执行者实际收到的完整任务说明（用户目标 + 计划 + 分工任务）。
      cs.msgs.push(desktop_msg("user", "任务：\n" + full_prompt))
      cs.msgs.push(desktop_msg("sys", "—— \{title} ——"))
      let cm = desktop_msg("ai", assignment)
      cmid = cm.mid
      cs.msgs.push(cm)
      cs.title = label
      cs.generating = true
    }
    exec_views.val.set(idx, (omid, cid, cmid))
    desktop_persist_sessions_throttled(ctx)
    if origin_is_active() {
      desktop_repaint(ctx)
    }
  }
  let exec_view = fn(idx : Int) -> (Int, Int, Int)? {
    exec_views.val.get(idx)
  }
  let exec_append = fn(idx : Int, s : String) -> Unit {
    if !origin_alive() || s == "" {
      return
    }
    if exec_view(idx) is Some(v) {
      let (omid, cid, cmid) = v
      ignore(write_msg(task_session_id, omid, fn(m) { m.text = m.text + s }))
      ignore(write_msg(cid, cmid, fn(m) { m.text = m.text + s }))
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
    }
  }
  let exec_reasoning = fn(idx : Int, s : String) -> Unit {
    if !origin_alive() || s == "" {
      return
    }
    if exec_view(idx) is Some(v) {
      let (omid, cid, cmid) = v
      let grow = fn(m : ChatMsg) {
        m.reasoning = m.reasoning + s
        if m.text == "" {
          m.show_reasoning = true
        }
      }
      ignore(write_msg(task_session_id, omid, grow))
      ignore(write_msg(cid, cmid, grow))
      desktop_persist_sessions_throttled(ctx)
      if origin_is_active() {
        desktop_repaint(ctx)
      }
    }
  }
  let exec_tool = fn(idx : Int, name : String, args : String) -> Unit {
    if !origin_alive() {
      return
    }
    let mut a = args
    if a.length() > 60 {
      a = @mooncoder.js_substr(a, 0, 60) + "…"
    }
    let line = "[调用] \{name} \{a}"
    if exec_view(idx) is Some(v) {
      let (omid, cid, cmid) = v
      let push = fn(m : ChatMsg) { m.tool_log.push(line) }
      ignore(write_msg(task_session_id, omid, push))
      ignore(write_msg(cid, cmid, push))
    }
    match desktop_diff_prepare(task_workdir, name, args) {
      Some(p) => exec_pending.val.set(idx, p)
      None => exec_pending.val.remove(idx)
    }
    desktop_repaint(ctx)
  }
  let exec_tool_result = fn(idx : Int, result : String) -> Unit {
    if !origin_alive() {
      return
    }
    let mut r = result
    if r.length() > TOOL_RESULT_LOG_CAP {
      r = @mooncoder.js_substr(r, 0, TOOL_RESULT_LOG_CAP) + "…"
    }
    let line = "[完成] \{r}"
    if exec_view(idx) is Some(v) {
      let (omid, cid, cmid) = v
      let push = fn(m : ChatMsg) { m.tool_log.push(line) }
      ignore(write_msg(task_session_id, omid, push))
      ignore(write_msg(cid, cmid, push))
    }
    match exec_pending.val.get(idx) {
      Some(p) => {
        exec_pending.val.remove(idx)
        match desktop_diff_finish(p, result) {
          Some(d) => {
            let d_copy = d
            if exec_view(idx) is Some(v) {
              let (omid, cid, cmid) = v
              let push = fn(m : ChatMsg) {
                desktop_msg_push_diff(m, d_copy)
              }
              ignore(write_msg(task_session_id, omid, push))
              ignore(write_msg(cid, cmid, push))
            }
            desktop_preview_on_file_changed(ctx, d_copy.abs_path)
            desktop_persist_sessions_throttled(ctx)
          }
          None => ()
        }
      }
      None => ()
    }
    desktop_repaint(ctx)
  }
  let (perm_rules, policy_rules) = desktop_permission_rules_for(ctx, task_workdir)
  @orchestrator.run_pipeline(
    config,
    prompt,
    history~,
    @orchestrator.PipelineOptions::make(
      ctx.ui.val.auto_verify,
      ctx.ui.val.max_fix_rounds,
      executors=ctx.ui.val.executors,
      planner_tool_rounds=ctx.ui.val.planner_tool_rounds,
      tool_rounds=ctx.ui.val.tool_rounds,
      context_tokens=desktop_ctx_int(ctx.ui.val.context, "context_window"),
    ),
    should_stop=origin_stop,
    on_stage=fn(name, desc) {
      begin_stage(name, desc)
    },
    on_delta=fn(s) { append(s) },
    on_executor_stage=fn(i, t, d, b, p) { exec_begin(i, t, d, b, p) },
    on_executor_delta=fn(i, s) { exec_append(i, s) },
    on_executor_reasoning=fn(i, s) { exec_reasoning(i, s) },
    on_executor_tool=fn(i, n, a) { exec_tool(i, n, a) },
    on_executor_tool_result=fn(i, r) { exec_tool_result(i, r) },
    on_reasoning=fn(s) {
      if !origin_alive() || stage_mid.val <= 0 { return }
      let grow = fn(m : ChatMsg) {
        m.reasoning = m.reasoning + s
        if !got_output.val {
          m.show_reasoning = true
        }
      }
      ignore(write_msg(task_session_id, stage_mid.val, grow))
      ignore(write_msg(child_id.val, child_mid.val, fn(m) { m.reasoning = m.reasoning + s }))
      desktop_persist_sessions_throttled(ctx)
      desktop_repaint(ctx)
    },
    on_tool=fn(name, args) {
      if !origin_alive() || stage_mid.val <= 0 { return }
      // 规划者开始调用工具说明这确实是需要执行的任务：先升级为协作消息/子会话。
      if planner_provisional.val {
        promote_planner()
      }
      let mut a = args
      if a.length() > 60 {
        a = @mooncoder.js_substr(a, 0, 60) + "…"
      }
      let line = "[调用] \{name} \{a}"
      let push = fn(m : ChatMsg) { m.tool_log.push(line) }
      ignore(write_msg(task_session_id, stage_mid.val, push))
      ignore(write_msg(child_id.val, child_mid.val, push))
      planner_pending.val = desktop_diff_prepare(task_workdir, name, args)
      desktop_repaint(ctx)
    },
    on_tool_result=fn(result) {
      if !origin_alive() || stage_mid.val <= 0 { return }
      let mut r = result
      if r.length() > TOOL_RESULT_LOG_CAP {
        r = @mooncoder.js_substr(r, 0, TOOL_RESULT_LOG_CAP) + "…"
      }
      let line = "[完成] \{r}"
      let push = fn(m : ChatMsg) { m.tool_log.push(line) }
      ignore(write_msg(task_session_id, stage_mid.val, push))
      ignore(write_msg(child_id.val, child_mid.val, push))
      match planner_pending.val {
        Some(p) => {
          planner_pending.val = None
          match desktop_diff_finish(p, result) {
            Some(d) => {
              let d_copy = d
              let push_diff = fn(m : ChatMsg) {
                desktop_msg_push_diff(m, d_copy)
              }
              ignore(write_msg(task_session_id, stage_mid.val, push_diff))
              ignore(write_msg(child_id.val, child_mid.val, push_diff))
              desktop_preview_on_file_changed(ctx, d_copy.abs_path)
            }
            None => ()
          }
        }
        None => ()
      }
      desktop_persist_sessions_throttled(ctx)
      desktop_repaint(ctx)
    },
    on_done=fn(result) {
      let alive = origin_alive()
      let stopped = origin_stop()
      // 规划阶段尚未升级 = 模型判定为可直接回答的简单问答（或规划阶段失败）。
      let direct_answer = planner_provisional.val
      match result {
        Ok(reply) => {
          if !got_output.val && alive {
            let placeholder = if stopped {
              "（已停止，无文本输出）"
            } else if reply == "" {
              if direct_answer {
                "（模型返回了空回复）"
              } else {
                "（协作流程结束，无文本输出）"
              }
            } else {
              reply
            }
            if stage_mid.val > 0 {
              ignore(write_msg(task_session_id, stage_mid.val, fn(m) { m.text = placeholder }))
            } else {
              origin_msgs.push(desktop_agent_msg("协作", placeholder))
            }
            ignore(write_msg(child_id.val, child_mid.val, fn(m) {
              if m.text == "" {
                m.text = placeholder
              }
            }))
          }
          @mooncoder.log_append("collab done ok=true stopped=\{stopped}")
        }
        Err(err) => {
          if stopped {
            // 用户主动停止不是失败：保留已收内容，只追加停止说明，不弹失败提示。
            if stage_mid.val > 0 {
              append("\n\n⏹ 已停止（保留以上已收内容）")
            }
            if alive {
              origin_msgs.push(
                desktop_msg("sys", if direct_answer { "已停止当前请求。" } else { "已停止当前协作任务。" }),
              )
            }
            @mooncoder.log_append("collab stopped")
          } else {
            let hint = @mooncoder.collaboration_error_hint(err)
            let detail = if hint != "" { err + "\n" + hint } else { err }
            if direct_answer {
              // 简单问答走的是普通回复外观，失败时也按普通请求失败展示。
              if stage_mid.val > 0 {
                ignore(write_msg(task_session_id, stage_mid.val, fn(m) {
                  m.text = if m.text.trim() == "" {
                    "（请求失败：\{detail}）"
                  } else {
                    m.text + "\n\n（请求失败：\{detail}）"
                  }
                }))
              }
              if alive {
                origin_msgs.push(desktop_msg("sys", "请求失败: \{detail}"))
              }
              @mooncoder.log_append("多 Agent 规划阶段（直接回答）失败: \{err}")
            } else {
              append("\n\n（协作失败：\{detail}）")
              if alive {
                origin_msgs.push(desktop_msg("sys", "协作失败: \{detail}"))
              }
              @mooncoder.log_append("多 Agent 协作失败: \{err}")
              @mooncoder.log_append("collab done ok=false")
            }
          }
        }
      }
      // 关键修复：协作 pipeline 结束后（成功 / 失败 / 停止）必须清掉发起会话的
      // generating 与 stop_requested。否则发送按钮一直显示「⏹ 停止」、状态栏
      // 一直「生成中」，用户点停止也没有任务可响应，界面卡在生成态。
      let st = ctx.state.val
      for s in st.sessions {
        if s.id == task_session_id || s.parent == task_session_id {
          s.generating = false
          s.stop_requested = false
        }
      }
      ctx.state.val = {
        ..ctx.state.val,
        busy: desktop_active_generating(ctx.state.val),
      }
      desktop_maybe_compress(ctx, task_session_id)
      desktop_persist_sessions(ctx)
      desktop_repaint(ctx)
    },
    dangerous=ctx.ui.val.dangerous,
    workdir=task_workdir,
    sandbox_paths=desktop_sandbox_paths(ctx),
    rules=perm_rules,
    policy_rules=policy_rules,
    confirm=async fn(name, args) {
      desktop_confirm_tool(ctx, name, args, cancelled=origin_stop)
    },
  )
}

///|
/// Async submit: push the user message, spawn a background agent task that
/// streams the reply into a live "ai" message. Never blocks the UI loop.
///|
/// 拼接多条文本（跳过空白项），用于 Ctrl+Enter 把排队消息 + 当前输入合成一条。
fn desktop_join_messages(parts : Array[String]) -> String {
  let sb = StringBuilder()
  let mut first = true
  for part in parts {
    let t = part.trim().to_owned()
    if t != "" {
      if !first {
        sb.write_string("\n\n")
      }
      sb.write_string(t)
      first = false
    }
  }
  sb.to_string()
}

///|
/// Ctrl+Enter「插话」：把当前输入与所有排队消息合成一条，请求停止当前生成，
/// 并把它插到队列最前面；生成真正结束后由 `desktop_maybe_flush_queue` 发送。
fn desktop_interject_queue(ctx : DesktopCtx) -> Unit {
  let st = ctx.state.val
  if st.active_session < 0 || st.active_session >= st.sessions.length() {
    return
  }
  let parts : Array[String] = []
  for text in desktop_queue_active(ctx) {
    parts.push(text)
  }
  if st.input.trim() != "" {
    parts.push(st.input)
  }
  if parts.length() == 0 {
    return
  }
  let combined = desktop_join_messages(parts)
  if combined == "" {
    return
  }
  let sid = st.sessions[st.active_session].id
  desktop_queue_clear(ctx, sid)
  desktop_queue_prepend(ctx, sid, combined)
  st.sessions[st.active_session].stop_requested = true
  ctx.state.val = {
    ..ctx.state.val,
    input: "",
    input_caret: 0,
    input_anchor: 0,
    input_view_row: 0,
    input_view_manual: false,
    input_manual_caret: 0,
    busy: true,
  }
  desktop_sys_msg(ctx, "已请求停止当前生成；停止后立即发送插话（含排队消息）。")
  ctx.dirty.val = true
}

fn desktop_submit(ctx : DesktopCtx) -> Unit {
  let prompt = ctx.state.val.input
  let st0 = ctx.state.val
  // 每会话独立生成：仅当当前激活会话正在生成时禁止再次发送
  let active_gen = st0.active_session >= 0 &&
    st0.active_session < st0.sessions.length() &&
    st0.sessions[st0.active_session].generating
  if prompt == "" && st0.attachments.length() == 0 {
    return
  }
  if active_gen {
    // 生成中：斜杠命令仍立即执行；普通消息进入队列，等生成结束自动发送。
    if prompt.trim().has_prefix("/") {
      if desktop_handle_command(ctx, prompt) {
        ctx.state.val = {
          ..ctx.state.val,
          input: "",
          input_caret: 0,
          input_anchor: 0,
        }
        desktop_repaint(ctx)
        return
      }
    }
    if st0.attachments.length() > 0 {
      desktop_sys_msg(ctx, "生成中无法排队附件，请等待当前回复结束后再发送。")
      return
    }
    let sid = st0.sessions[st0.active_session].id
    desktop_queue_add(ctx, sid, prompt)
    ctx.state.val = {
      ..ctx.state.val,
      input: "",
      input_caret: 0,
      input_anchor: 0,
      input_view_row: 0,
      input_view_manual: false,
      input_manual_caret: 0,
    }
    ctx.dirty.val = true
    desktop_repaint(ctx)
    return
  }
  // 附件拼进 prompt（文本读内容 100KB 截断；图片走多模态直发；二进制只提示）
  let att_prefix = desktop_attachments_prompt(st0.attachments)
  let image_paths = desktop_collect_image_paths(ctx, st0.attachments)
  @mooncoder.log_debug("附件收集: 共 \{st0.attachments.length()} 个，图片 \{image_paths.length()} 个")
  let full_prompt = if att_prefix != "" {
    att_prefix + prompt
  } else {
    prompt
  }
  if desktop_handle_command(ctx, prompt) {
    ctx.state.val = { ..ctx.state.val, input: "", input_caret: 0, input_anchor: 0 }
    desktop_repaint(ctx)
    return
  }
  // 集成镜像会话只读：正常消息不会发回外部平台，避免用户误以为已发送。
  if st0.active_session >= 0 && st0.active_session < st0.sessions.length() &&
    st0.sessions[st0.active_session].integration != "" {
    desktop_sys_msg(
      ctx,
      "此会话是外部平台（飞书 / 泛微 OA）的镜像，请在对应客户端中回复；桌面端输入不会发送到外部平台（斜杠命令仍可用）。",
    )
    ctx.state.val = {
      ..ctx.state.val,
      input: "",
      input_caret: 0,
      input_anchor: 0,
    }
    desktop_repaint(ctx)
    return
  }
  ctx.state.val = {
    ..ctx.state.val,
    input: "",
    input_caret: 0,
    input_anchor: 0,
    busy: true,
    busy_started: @mooncoder.js_now_ms(),
    notice: "",
    input_view_row: 0,
    input_view_manual: false,
    input_manual_caret: 0,
  }
  ctx.last_timer_sec.val = -1
  // 会话历史（多轮上下文）：必须在写入本轮 user 消息之前快照，
  // 否则历史里会重复包含当前 prompt。
  let history = desktop_history_msgs(
    st0.sessions[st0.active_session],
    desktop_ctx_int(ctx.ui.val.context, "recent_msgs"),
    desktop_ctx_int(ctx.ui.val.context, "recent_chars"),
  )
  @mooncoder.log_debug("会话历史: \{history.length()} 条（已带上多轮上下文）")
  // 写入发起会话的 msgs（捕获数组引用：切走后任务继续写回原会话）
  let origin_msgs = st0.sessions[st0.active_session].msgs
  origin_msgs.push(desktop_msg("user", full_prompt))
  st0.sessions[st0.active_session].generating = true
  st0.sessions[st0.active_session].stop_requested = false
  // 发送成功 → 清空附件列表
  ctx.state.val = { ..ctx.state.val, attachments: [] }
  // 后续任务使用含附件内容的完整 prompt
  let prompt = full_prompt
  // title the session from its first user message
  let st = ctx.state.val
  if st.sessions[st.active_session].integration == "" &&
    (st.sessions[st.active_session].title == "新会话" ||
      st.sessions[st.active_session].title == "") {
    st.sessions[st.active_session].title = desktop_session_title(st.msgs)
    desktop_persist_sessions(ctx)
  }
  ctx.dirty.val = true
  let tg = match ctx.tg {
    Some(t) => t
    None => {
      ctx.state.val.msgs.push(desktop_msg("sys", "内部错误：任务组未就绪。"))
      ctx.state.val = { ..ctx.state.val, busy: false }
      desktop_repaint(ctx)
      return
    }
  }
  // Rebuild the config from the current prefs on every submission.
  // JSON 条目（含 base_url/api_key/model）严格使用条目自己的凭据：
  // api_key 为空 = 不带 Authorization 头（免 token 端点，如 kilo）；
  // 纯 ID 条目（无 JSON）才回落全局 base_url/api_key。
  let mut base = ctx.ui.val.base_url
  let mut key = desktop_effective_key(ctx)
  let mut model_id = ctx.ui.val.model
  // 选中的 JSON 条目未配置 api_key → 提示免 token 语义
  let mut entry_key_missing = false
  for entry in ctx.ui.val.models {
    if desktop_model_display(entry) == model_id {
      if entry.has_prefix("{") {
        // JSON 条目：字段优先，api_key 空 = 免 token（不回落全局）
        let b = desktop_model_field(entry, "base_url")
        let k = desktop_model_field(entry, "api_key")
        let m = desktop_model_field(entry, "model")
        if b != "" {
          base = b
        }
        key = k
        if m != "" {
          model_id = m
        }
        if k == "" {
          entry_key_missing = true
        }
      }
      // 纯 ID 条目：保持全局 key/base
    }
  }
  @mooncoder.log_append("请求目标: base=\{base} model=\{model_id} key=\{if key == "" { "未配置（免 token 端点）" } else { "已配置" }}")
  if entry_key_missing {
    ctx.state.val.msgs.push(desktop_msg("sys", "ℹ 当前模型条目 API Key 为空 = 免 token 直连（不发送 Authorization 头）。"))
  }
  // 允许空 token（如 kilo 免费模型）：只要 base_url/model 配了就发请求，
  // 不再因 resolve_api_key 返回 None 而阻止发送。
  let config : @mooncoder.Config? = if model_id == "" || base == "" {
    None
  } else {
    Some(@mooncoder.Config::make(key, base, model_id))
  }
  // 防御纵深：流式任务写入发起会话的 msgs 数组（引用捕获，切走后仍有效）。
  // origin_exists 校验发起会话仍在列表中（删除后会话已移除 → 丢弃写入）。
  let task_session_id = if ctx.state.val.active_session >= 0 &&
    ctx.state.val.active_session < ctx.state.val.sessions.length() {
    ctx.state.val.sessions[ctx.state.val.active_session].id
  } else {
    -1
  }
  let origin_msgs = ctx.state.val.sessions[ctx.state.val.active_session].msgs
  // 任务绑定的工作区：取发起会话的 workdir；后台生成期间用户切换会话也不会
  // 改变本任务的工具 cwd（每次工具调用前会重置）。
  let task_workdir = desktop_effective_session_workdir(ctx, ctx.state.val.active_session)
  let origin_alive = fn() -> Bool {
    let st = ctx.state.val
    let mut found = false
    for s in st.sessions {
      if s.id == task_session_id {
        found = true
      }
    }
    found
  }
  let origin_is_active = fn() -> Bool {
    let st = ctx.state.val
    if st.active_session < 0 || st.active_session >= st.sessions.length() {
      return false
    }
    let act = st.sessions[st.active_session]
    // 正在查看主会话或其任一子智能体会话时都需要重绘。
    act.id == task_session_id || act.parent == task_session_id
  }
  let origin_stop_requested = fn() -> Bool {
    // 发起会话被删除后已无接收者：当作「停止」，避免继续白烧 token。
    if !origin_alive() {
      return true
    }
    let st = ctx.state.val
    let mut stop = false
    for s in st.sessions {
      // 主会话或多智能体子会话上的“停止”都终止同一次协作任务。
      if (s.id == task_session_id || s.parent == task_session_id) && s.stop_requested {
        stop = true
      }
    }
    stop
  }
  // 子智能体会话续聊时保持单 Agent：避免在子会话下再嵌套生成一层子 Agent。
  let active_is_child = st0.active_session >= 0 &&
    st0.active_session < st0.sessions.length() &&
    st0.sessions[st0.active_session].parent != 0
  tg.spawn_bg(() => {
    match config {
      None => {
        origin_msgs.push(desktop_msg("sys", "模型或端点未配置，无法发送请求。请在「设置 → 模型」中检查。"))
        if origin_is_active() {
          ctx.state.val = { ..ctx.state.val, busy: false }
        } else {
          for s in ctx.state.val.sessions {
            if s.id == task_session_id {
              s.generating = false
            }
          }
        }
        desktop_repaint(ctx)
      }
      Some(config) => {
        // 是否简单问答 / 是否需要操作本机或代码库，均由模型依据用户需求自行判断，
        // 不再使用关键词/长度等硬编码规则做路由。
        // 未开启多 Agent 时统一走带完整工具的 agent 循环：模型自行决定直接回答还是调用工具。
        // 开启多 Agent 时交给规划者判断：简单问答直接回复，只有实际任务才拆分执行。
        if ctx.ui.val.multi_agent && !active_is_child {
          desktop_run_multi_agent(ctx, config, prompt, origin_alive~, origin_is_active~, origin_stop=origin_stop_requested, origin_msgs, history, task_session_id, task_workdir)
        } else {
        // A live (empty) AI message is appended immediately into the ORIGIN
        // session's msgs — switching away never breaks it.
        // 审计 P1：回调不再持有数组下标（压缩 / 裁剪后会指向别的消息），
        // 只记 (task_session_id, ai_mid)，写入时重新解析；找不到就丢弃。
        let ai_msg = desktop_msg("ai", "")
        let ai_mid = ai_msg.mid
        origin_msgs.push(ai_msg)
        let content = Ref("")
        let got_content = Ref(false)
        let dropped = Ref(false)
        let pending_edit : Ref[PendingFileEdit?] = Ref(None)
        let apply = fn(f : (ChatMsg) -> Unit) -> Bool {
          let ok = desktop_msg_with(ctx.state.val.sessions, task_session_id, ai_mid, f)
          if !ok && !dropped.val {
            dropped.val = true
            @mooncoder.log_append("结果已丢弃：会话 \{task_session_id} 的消息 #\{ai_mid} 已不存在")
          }
          ok
        }
        let on_delta = fn(s : String) {
          // first content delta auto-collapses the reasoning section
          let first = !got_content.val
          got_content.val = true
          content.val = content.val + s
          let text = content.val
          if !apply(fn(m) {
            if first {
              m.show_reasoning = false
            }
            m.text = text
          }) {
            return
          }
          desktop_persist_sessions_throttled(ctx)
          if origin_is_active() {
            desktop_repaint(ctx)
          }
        }
        let on_reasoning = fn(s : String) {
          let expand = !got_content.val
          if !apply(fn(m) {
            m.reasoning = m.reasoning + s
            // while nothing else is visible yet, keep the thinking expanded
            if expand {
              m.show_reasoning = true
            }
          }) {
            return
          }
          desktop_persist_sessions_throttled(ctx)
          if origin_is_active() {
            desktop_repaint(ctx)
          }
        }
        let on_done = fn(result : Result[String, String]) {
          // 清理发起会话的 generating 状态（会话被删除则跳过）
          let st = ctx.state.val
          let mut found = false
          let mut was_active = false
          for s in st.sessions {
            if s.id == task_session_id {
              s.generating = false
              found = true
            }
          }
          if !found {
            @mooncoder.log_append("on_done：发起会话已删除，跳过写入 (task_sid=\{task_session_id})")
            desktop_repaint(ctx)
            return
          }
          if origin_is_active() {
            was_active = true
          }
          let stop_note = fn(base : String) -> String {
            if origin_stop_requested() {
              base + "\n\n⏹ 已停止（保留以上已收内容）"
            } else {
              base
            }
          }
          match result {
            Ok(reply) => {
              let base = if reply == "" {
                // 空回复占位：避免"纯空白块没反应"的观感
                "（模型返回了空回复）"
              } else {
                reply
              }
              let answer = stop_note(base)
              ignore(apply(fn(m) { m.text = answer }))
            }
            Err(err) => {
              // 错误显示在 AI 回复位置（用户视线所在）；后台会话仅写回原会话
              let hint = @mooncoder.collaboration_error_hint(err)
              let detail = if hint != "" { err + "\n" + hint } else { err }
              let failure = stop_note("（请求失败：\{detail}）")
              ignore(apply(fn(m) { m.text = failure }))
              if was_active {
                ctx.state.val.msgs.push(desktop_msg("sys", "请求失败: \{detail}"))
              }
              @mooncoder.log_append("on_done: 失败 \{err}")
            }
          }
          // busy 只反映激活会话的生成状态；后台会话完成不影响当前会话
          ctx.state.val = {
            ..ctx.state.val,
            busy: desktop_active_generating(ctx.state.val),
          }
          // 会话超长时自动压缩（保留最近 8 条原文 + 早期摘要）。
          desktop_maybe_compress(ctx, task_session_id)
          if found {
            desktop_persist_sessions(ctx)
          }
          if was_active || found {
            desktop_repaint(ctx)
          }
        }
        let on_retry = fn(n : Int, total : Int) {
          // 重试进度显示在 AI 消息里（发起会话；激活时才触发重绘）。
          // 关键：重试会重新流式输出，必须清空累计缓冲与旧文本，否则旧内容
          // 会与重试内容拼接，UI/持久化出现重复段落（审计 P1-6）。
          content.val = ""
          got_content.val = false
          let note = "⟳ 瞬时错误重试 (\{n}/\{total})"
          if !apply(fn(m) {
            m.text = note
            m.reasoning = ""
            m.show_reasoning = false
          }) {
            return
          }
          desktop_persist_sessions_throttled(ctx)
          if origin_is_active() {
            desktop_repaint(ctx)
          }
        }
        let on_tool = fn(name : String, args : String) {
            if !origin_alive() {
              return
            }
            let mut a = args
            if a.length() > 60 {
              a = @mooncoder.js_substr(a, 0, 60) + "…"
            }
            ignore(apply(fn(m) { m.tool_log.push("[运行] \{name} \{a}") }))
            pending_edit.val = desktop_diff_prepare(task_workdir, name, args)
            desktop_repaint(ctx)
          }
          let on_tool_result = fn(result : String) {
            if !origin_alive() {
              return
            }
            let mut r = result
            if r.length() > TOOL_RESULT_LOG_CAP {
              r = @mooncoder.js_substr(r, 0, TOOL_RESULT_LOG_CAP) + "…"
            }
            let text = "[完成] \{r}"
            ignore(apply(fn(m) { m.tool_log.push(text) }))
            match pending_edit.val {
              Some(p) => {
                pending_edit.val = None
                match desktop_diff_finish(p, result) {
                  Some(d) => {
                    let d_copy = d
                    ignore(apply(fn(m) { desktop_msg_push_diff(m, d_copy) }))
                    desktop_preview_on_file_changed(ctx, d_copy.abs_path)
                    desktop_persist_sessions_throttled(ctx)
                  }
                  None => ()
                }
              }
              None => ()
            }
            desktop_persist_sessions_throttled(ctx)
            desktop_repaint(ctx)
          }
          let (single_rules, single_policy_rules) = desktop_permission_rules_for(
            ctx,
            task_workdir,
          )
          @mooncoder.run_once_stream_with_callback(
            config,
            prompt,
            history~,
            on_delta~,
            on_reasoning~,
            on_tool~,
            on_tool_result~,
            on_done~,
            dangerous=ctx.ui.val.dangerous,
            should_stop=origin_stop_requested,
            on_retry=on_retry,
            image_paths=image_paths,
            workdir=task_workdir,
            max_rounds=ctx.ui.val.tool_rounds,
            context_tokens=desktop_ctx_int(ctx.ui.val.context, "context_window"),
            sandbox_paths=desktop_sandbox_paths(ctx),
            rules=single_rules,
            policy_rules=single_policy_rules,
            confirm=async fn(name, args) {
              // session-level "always allow" list (memory only)
              desktop_confirm_tool(
                ctx,
                name,
                args,
                cancelled=origin_stop_requested,
              )
            },
          )
        }
      }
    }
  })
}
