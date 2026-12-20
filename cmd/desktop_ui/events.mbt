// 集成事件队列：把「异步回调随手改界面状态」改成「投递事件 → 主循环统一消费」。
//
// 为什么需要（审计 P1-5）：平台的流式回调（飞书 / 泛微镜像）原本直接在回调里
// 改 `sessions[i].msgs`：用**数组下标**定位镜像会话。下标在用户删会话 / 切换 /
// 新开镜像时就会变，于是流式内容会写进别的会话（实测过的错位问题）；同时写入
// 点散落在回调时机上，一帧之内可能边渲染边写入，滚动量与行数缓存也会读到半更新
// 的状态。
//
// 正确的心智模型（审计 P1-2，**别再按"跨线程共享内存"去读这段代码**）：
// `moonbitlang/core/async` 是**单线程协作式**（README「Runtime model」明写：
// 用户代码只用得到一个硬件核，代码里没有挂起点就是原子的）。设置 external
// event loop 之后，async 任务与 UI 主循环**跑在同一根线程**上，只在 poll 之间
// 被调度。库内部为 IO 等待起的 OS 线程只负责调一次唤醒回调（见 P1-1 的纯 FFI
// 实现），不会执行任何用户代码。
//
// 所以本队列解决的不是数据竞争，而是三件事：
//   1. **写入点收敛**：所有对会话的写入都发生在 `desktop_apply_integration_events`
//      里（每帧一次、渲染之前），等价于"写事务"，帧内状态永远自洽；
//   2. **稳定寻址**：事件带 `key`（platform:conversation_id）而不是下标，
//      会话被删除 / 重排也不会写错位置；
//   3. **发送方零耦合**：回调只构造事件，不碰 ctx / 渲染 / 持久化。
//
// 生产者  int_event_push(ev)  → 锁内 push → mc_ui_wake() 唤醒消息泵
// 消费者  desktop_apply_integration_events(ctx)  → 锁内取走整批 → 逐条应用
// 事件按投递顺序处理；同一批事件在同一帧内生效。锁本身是廉价保险（当前单线程
// 下不是正确性的必要条件），只在「IO 等待线程唤醒」这条边界上真正有用。

///|
/// 增量类型：正文 / 思考链 / 工具条目。
priv enum AiPart {
  Content
  Reasoning
  Tool
}

///|
/// 集成 → UI 的事件。`key` 是镜像会话键（platform:conversation_id），
/// 用它而不是数组下标：会话被删除 / 重排时不会写错位置。
priv enum IntegrationEvent {
  /// 确保镜像会话存在，追加用户消息 + 空 AI 占位（等待增量）
  MirrorUser(key~ : String, title~ : String, text~ : String)
  /// 增量内容（text 由投递方格式化好，UI 只做拼接）
  AiDelta(key~ : String, part~ : AiPart, text~ : String)
  /// 收尾：写入最终文本（空回复占位由 UI 侧补）
  AiDone(key~ : String, text~ : String)
  /// 需要落到日志 / 提示的消息（不进入会话）
  Notice(text~ : String)
}

///|
/// 队列本体。所有访问都在 `mc_event_lock` 临界区内完成（SRWLOCK，见 desktop_stub.c）。
let g_int_events : Ref[Array[IntegrationEvent]] = Ref([])

///|
/// 互斥锁（Windows SRWLOCK，静态初始化，无需成对 init/destroy）。
extern "C" fn mc_event_lock() -> Unit = "mc_event_lock"

///|
extern "C" fn mc_event_unlock() -> Unit = "mc_event_unlock"

///|
/// 历史表互斥锁（与事件队列分开，避免嵌套持锁）。
extern "C" fn mc_hist_lock() -> Unit = "mc_hist_lock"

///|
extern "C" fn mc_hist_unlock() -> Unit = "mc_hist_unlock"

///|
/// 投递一个事件并唤醒 UI 循环（可在任意线程调用）。
fn int_event_push(ev : IntegrationEvent) -> Unit {
  mc_event_lock()
  g_int_events.val.push(ev)
  mc_event_unlock()
  desktop_wake_ui()
}

///|
/// 取走当前整批事件（UI 线程调用）。
fn int_event_drain() -> Array[IntegrationEvent] {
  mc_event_lock()
  let batch = g_int_events.val
  g_int_events.val = []
  mc_event_unlock()
  batch
}

///|
/// 队列里待消费的事件数（诊断 / 测试用）。
fn int_event_pending() -> Int {
  mc_event_lock()
  let n = g_int_events.val.length()
  mc_event_unlock()
  n
}

///|
/// 镜像会话里「当前正在流式写入」的那条 AI 消息：从尾部找第一条 ai 消息。
/// 占位消息是紧跟用户消息 push 的，因此通常一步命中。
fn desktop_mirror_tail(ctx : DesktopCtx, key : String) -> ChatMsg? {
  let idx = desktop_integration_mirror_find(ctx, key)
  if idx < 0 {
    return None
  }
  let msgs = ctx.state.val.sessions[idx].msgs
  let mut i = msgs.length() - 1
  while i >= 0 {
    if msgs[i].role == "ai" {
      return Some(msgs[i])
    }
    i = i - 1
  }
  None
}

///|
/// 应用一条增量；返回是否有可见变化（用于决定是否重绘）。
fn desktop_mirror_apply_delta(
  ctx : DesktopCtx,
  key : String,
  part : AiPart,
  text : String,
) -> Bool {
  match desktop_mirror_tail(ctx, key) {
    Some(m) => {
      match part {
        Content => m.text = m.text + text
        Reasoning => {
          m.reasoning = m.reasoning + text
          // 还没有正文时保持思考展开，收到正文后再折叠（与主会话一致）
          if m.text == "" {
            m.show_reasoning = true
          }
        }
        Tool => m.tool_log.push(text)
      }
      desktop_persist_sessions_throttled(ctx)
      true
    }
    None => false
  }
}

///|
/// UI 线程统一消费集成事件（在主循环每帧调用一次）。
fn desktop_apply_integration_events(ctx : DesktopCtx) -> Unit {
  // 常见路径：没有事件（每帧都会走到这里），先看计数避免取整批。
  if int_event_pending() == 0 {
    return
  }
  let events = int_event_drain()
  if events.length() == 0 {
    return
  }
  let mut touched = false
  for ev in events {
    match ev {
      MirrorUser(key~, title~, text~) =>
        // 会话创建 / 绑定只在这里做，因此只发生在 UI 线程
        match desktop_integration_mirror_ensure(ctx, key, title) {
          Some(idx) => {
            let s = ctx.state.val.sessions[idx]
            s.msgs.push(desktop_msg("user", text))
            s.msgs.push(desktop_msg("ai", ""))
            touched = true
          }
          None => ()
        }
      AiDelta(key~, part~, text~) =>
        if desktop_mirror_apply_delta(ctx, key, part, text) {
          touched = true
        }
      AiDone(key~, text~) =>
        match desktop_mirror_tail(ctx, key) {
          Some(m) => {
            m.text = if text == "" { "（模型返回了空回复）" } else { text }
            desktop_persist_sessions(ctx)
            touched = true
          }
          None => ()
        }
      Notice(text~) => @mooncoder.log_append(text)
    }
  }
  if touched {
    desktop_repaint(ctx)
  }
}
