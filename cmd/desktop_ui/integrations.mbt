// External platform integrations for the desktop app.
//
// All platforms are pluggable: the provider registry lives in
// `@clients.integration_providers()`. This module only knows the generic
// `IntegrationInstance` interface, so adding a platform needs no changes here.
//
// Settings live in mooncoder-ui.json (see UiPrefs); saving the dialog calls
// `desktop_restart_integrations`, which rebuilds the runtimes, registers them
// with the core package (so the agent's proactive tools can use them) and
// spawns long-running listeners. Every incoming chat message runs one agent
// turn and the answer is sent back to the originating conversation.

///|
priv struct IntegrationsState {
  generation : Int
  signature : String
  runtimes : Map[String, @clients.IntegrationInstance]
  config : @mooncoder.Config?
  workdir : String
}

///|
let g_integrations : Ref[IntegrationsState] = Ref({
  generation: 0,
  signature: "",
  runtimes: Map([]),
  config: None,
  workdir: "",
})

///|
/// Rolling history per platform conversation, so follow-up questions keep
/// context. Stored as `(role, text)` with roles `"user"` / `"ai"` so the shared
/// `build_history_msgs` trimming (设置 → 上下文 的条数/字符上限) applies.
let g_integration_history : Ref[Map[String, Array[(String, String)]]] = Ref(
  Map([]),
)

///|
/// Hard cap on remembered turns per conversation before the shared limits are
/// applied at read time; keeps memory bounded even with 0 (= unlimited).
const INTEGRATION_HISTORY_MAX : Int = 200

///|
/// Configuration fingerprint: provider id + enabled flag + every field value.
/// Changing any of them restarts the listeners.
fn desktop_integration_signature(ui : UiPrefs) -> String {
  let sb = StringBuilder()
  for p in @clients.integration_providers() {
    sb.write_string(p.id)
    sb.write_string("=")
    sb.write_string(
      if desktop_ui_integration_enabled(ui, p.id) {
        "1"
      } else {
        "0"
      },
    )
    for f in p.fields {
      sb.write_string("|")
      sb.write_string(desktop_ui_integration_value(ui, p.id, f.key))
    }
    sb.write_string(";")
  }
  sb.to_string()
}

///|
/// Resolve the model configuration used for integration replies (same rules as
/// the chat submit path: JSON model entries carry their own base/key/model).
fn desktop_integration_config(ctx : DesktopCtx) -> @mooncoder.Config? {
  let ui = ctx.ui.val
  let mut base = ui.base_url
  let mut key = desktop_effective_key(ctx)
  let mut model_id = ui.model
  for entry in ui.models {
    if desktop_model_display(entry) == model_id && entry.has_prefix("{") {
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
    }
  }
  if model_id == "" || base == "" {
    None
  } else {
    Some(@mooncoder.Config::make(key, base, model_id))
  }
}

///|
/// 取该会话的历史快照（加锁复制）。调用方拿到的是副本，遍历期间不会被
/// 其它平台的线程 push 破坏。
fn desktop_integration_history_snapshot(key : String) -> Array[(String, String)] {
  mc_hist_lock()
  let out = match g_integration_history.val.get(key) {
    Some(h) => h.copy()
    None => []
  }
  mc_hist_unlock()
  out
}

///|
/// Build the request history for one platform conversation, applying the same
/// message-count / char limits as the chat context (0 = unlimited).
fn desktop_integration_history_msgs(
  ui : UiPrefs,
  key : String,
) -> Array[@mooncoder.Msg] {
  let raw = desktop_integration_history_snapshot(key)
  let recent_msgs = desktop_ctx_int(ui.context, "recent_msgs")
  let recent_chars = desktop_ctx_int(ui.context, "recent_chars")
  let lim_msgs = if recent_msgs <= 0 { 1000000 } else { recent_msgs }
  let lim_chars = if recent_chars <= 0 { 100000000 } else { recent_chars }
  @mooncoder.build_history_msgs(raw, max_msgs=lim_msgs, max_chars=lim_chars)
}

///|
/// Append one turn; memory stays bounded by `INTEGRATION_HISTORY_MAX`.
fn desktop_integration_history_push(
  key : String,
  role : String,
  text : String,
) -> Unit {
  mc_hist_lock()
  let h = match g_integration_history.val.get(key) {
    Some(h) => h
    None => {
      let fresh : Array[(String, String)] = []
      g_integration_history.val.set(key, fresh)
      fresh
    }
  }
  h.push((if role == "user" { "user" } else { "ai" }, text))
  while h.length() > INTEGRATION_HISTORY_MAX {
    ignore(h.remove(0))
  }
  mc_hist_unlock()
}

///|
async fn desktop_integration_reply(
  msg : @clients.PlatformMessage,
  text : String,
) -> Unit {
  let body = if text.trim() == "" {
    "（没有生成回复内容）"
  } else if text.length() > 8000 {
    @mooncoder.js_substr(text, 0, 8000) + "\n…（回复过长，已截断）"
  } else {
    text
  }
  match g_integrations.val.runtimes.get(msg.platform) {
    Some(instance) => {
      let mut sent = false
      if msg.reply_to != "" {
        sent = (instance.send_text)(msg.conversation_id, body, msg.reply_to)
      }
      if !sent {
        ignore((instance.send_text)(msg.conversation_id, body, ""))
      }
    }
    None => ()
  }
}

///|
/// Platform conversation mirror key (Feishu chat_id / Weaver JID), stable across
/// restarts so the desktop session can be re-bound.
fn desktop_integration_mirror_key(
  platform : String,
  conversation_id : String,
) -> String {
  platform + ":" + conversation_id
}

///|
/// Mirror session title: platform name + conversation id tail, so multiple
/// conversations stay distinguishable in the sidebar.
fn desktop_integration_mirror_title(
  platform_name : String,
  conversation_id : String,
) -> String {
  let n = conversation_id.length()
  let tail = if n > 8 {
    @mooncoder.js_substr(conversation_id, n - 6, 6)
  } else {
    conversation_id
  }
  platform_name + " · " + tail
}

///|
/// Find the mirrored desktop session for a platform conversation (-1 = none).
fn desktop_integration_mirror_find(ctx : DesktopCtx, key : String) -> Int {
  for i, s in ctx.state.val.sessions {
    if s.integration == key {
      return i
    }
  }
  -1
}

///|
/// Find or create the mirrored session (never switches the active view).
/// 只在 UI 线程调用（事件消费路径），因此这里可以安全地 push 会话。
fn desktop_integration_mirror_ensure(
  ctx : DesktopCtx,
  key : String,
  title : String,
) -> Int? {
  let found = desktop_integration_mirror_find(ctx, key)
  if found >= 0 {
    return Some(found)
  }
  let st = ctx.state.val
  let s = desktop_session_new_mirror(title, key, ctx.workspace_path.val)
  s.msgs.push(
    desktop_msg(
      "sys",
      "此会话镜像自外部平台（\{title}）。平台消息与 AI 回复会同步显示在此；在桌面端直接提问不会自动发回外部平台。",
    ),
  )
  st.sessions.push(s)
  let idx = st.sessions.length() - 1
  desktop_persist_sessions(ctx)
  desktop_repaint(ctx)
  Some(idx)
}

///|
/// 集成消息是「无人值守」入口：只暴露只读工作区工具，禁用写入、命令执行、
/// 插件工具、主动发送/发文件工具（审计 P0-1）。
let integration_tool_allowlist : Array[String] = [
  "read_file",
  "list_dir",
  "path_exists",
  "read_office_document",
]

///|
fn desktop_integration_confirm(name : String, _args : String) -> Bool {
  @mooncoder.log_append("集成受限模式自动拒绝高危操作: \{name}")
  false
}

///|
/// 一条平台消息 → 一轮 agent → 回复原会话。
/// 注意：本函数跑在异步任务线程，所有界面状态（会话 / 消息）都通过事件队列
/// 交给 UI 线程处理，这里只持有本函数自己的局部状态（answer / failed）。
async fn desktop_integration_handle(
  ctx : DesktopCtx,
  generation : Int,
  msg : @clients.PlatformMessage,
) -> Unit {
  // A newer configuration replaced this listener: drop stale traffic.
  if generation != g_integrations.val.generation {
    return
  }
  let state = g_integrations.val
  let platform_name = @clients.integration_display_name(msg.platform)
  let config = match state.config {
    Some(c) => c
    None => {
      desktop_integration_reply(msg, "mooncoder 尚未配置模型，暂时无法回答。")
      int_event_push(Notice(text="集成消息未处理：" + platform_name + " 未配置模型"))
      return
    }
  }
  let history_key = desktop_integration_mirror_key(
    msg.platform,
    msg.conversation_id,
  )
  let history = desktop_integration_history_msgs(ctx.ui.val, history_key)
  let prompt = "【来自" +
    platform_name +
    "的聊天消息，发送者 " +
    msg.sender_id +
    "，会话 " +
    msg.conversation_id +
    "】\n" +
    msg.text
  @mooncoder.log_debug(
    "集成消息: platform=\{msg.platform} from=\{msg.sender_id} conv=\{msg.conversation_id} len=\{msg.text.length()}",
  )
  // ---- 可选镜像：会话创建 / 消息追加全部交给 UI 线程 ----
  let mirror = desktop_ui_integration_mirror(ctx.ui.val, msg.platform)
  if mirror {
    int_event_push(
      MirrorUser(
        key=history_key,
        title=desktop_integration_mirror_title(platform_name, msg.conversation_id),
        text=msg.text,
      ),
    )
  }
  let answer = Ref("")
  let failed = Ref(false)
  let on_delta = fn(chunk : String) {
    answer.val = answer.val + chunk
    if mirror && chunk != "" {
      int_event_push(AiDelta(key=history_key, part=Content, text=chunk))
    }
  }
  let on_reasoning = fn(chunk : String) {
    if mirror && chunk != "" {
      int_event_push(AiDelta(key=history_key, part=Reasoning, text=chunk))
    }
  }
  let on_tool = fn(name : String, args : String) {
    if mirror {
      let mut a = args
      if a.length() > 60 {
        a = @mooncoder.js_substr(a, 0, 60) + "…"
      }
      int_event_push(
        AiDelta(key=history_key, part=Tool, text="▸ " + name + " " + a),
      )
    }
  }
  let on_done = fn(result : Result[String, String]) {
    match result {
      Ok(r) => {
        if r != "" {
          answer.val = r
        }
      }
      Err(e) => {
        failed.val = true
        answer.val = "抱歉，处理这条消息失败：" + e
      }
    }
    if mirror {
      // 空回复占位由 UI 侧补（与主会话文案一致）
      int_event_push(AiDone(key=history_key, text=answer.val))
    }
  }
  @mooncoder.run_once_stream_with_callback(
    config,
    prompt,
    history=history,
    on_delta=on_delta,
    on_reasoning=on_reasoning,
    on_tool=on_tool,
    on_done=on_done,
    confirm=fn(name, args) { desktop_integration_confirm(name, args) },
    dangerous=ctx.ui.val.dangerous,
    workdir=state.workdir,
    allowed_tools=integration_tool_allowlist,
    sandbox_paths=true,
  )
  let reply = answer.val
  desktop_integration_reply(msg, reply)
  if !failed.val {
    desktop_integration_history_push(history_key, "user", msg.text)
    desktop_integration_history_push(history_key, "assistant", reply)
  }
}

///|
/// (Re)start the platform listeners according to the saved settings. Called on
/// startup and after the settings dialog is saved; unchanged settings only
/// refresh the model/workdir snapshot used by the handlers.
fn desktop_restart_integrations(ctx : DesktopCtx) -> Unit {
  let ui = ctx.ui.val
  let signature = desktop_integration_signature(ui)
  let config = desktop_integration_config(ctx)
  let workdir = ctx.workspace_path.val
  if signature == g_integrations.val.signature {
    g_integrations.val = { ..g_integrations.val, config, workdir }
    return
  }
  let tg = match ctx.tg {
    Some(t) => t
    None => return
  }
  let generation = g_integrations.val.generation + 1
  let runtimes : Map[String, @clients.IntegrationInstance] = Map([])
  for p in @clients.integration_providers() {
    @mooncoder.unregister_integration(p.id)
    if desktop_ui_integration_enabled(ui, p.id) {
      let values = desktop_integration_values_for(ui, p.id)
      match (p.create)(values) {
        Some(instance) => {
          @mooncoder.register_integration(instance)
          runtimes.set(p.id, instance)
          @mooncoder.log_append(p.name + " 集成: 启动长连接")
          tg.spawn_bg(
            () => (instance.listen)(async fn(msg) {
              desktop_integration_handle(ctx, generation, msg)
            }),
            no_wait=true,
            allow_failure=true,
          )
          // 把连接状态变化写进日志：泛微这类平台失败后只在后台退避重试，
          // 没有这条日志时只能看到“启动长连接”，无法知道卡在哪一步。
          tg.spawn_bg(
            async fn() {
              let mut last = ""
              while generation == g_integrations.val.generation {
                let s = (instance.status)()
                if s != last {
                  @mooncoder.log_append(p.name + " 集成状态: " + s)
                  last = s
                }
                @async.sleep(3000)
              }
            },
            no_wait=true,
            allow_failure=true,
          )
        }
        None => {
          // 分清“没填”与“填了但解不开”：后者是本机 DPAPI 读不出别处加密的
          // 凭据，用户必须重新输入一次，提示不给出字段名等于让人无从下手。
          let broken = desktop_integration_broken_fields(p.id)
          if broken != "" {
            @mooncoder.log_append(
              p.name + " 集成: 凭据无法解密（" + broken +
              "），配置可能来自其它电脑/账户，请在设置 → 集成中重新输入后保存",
            )
          } else {
            @mooncoder.log_append(p.name + " 集成: 配置不完整，未启动")
          }
        }
      }
    }
  }
  g_integrations.val = {
    generation,
    signature,
    runtimes,
    config,
    workdir,
  }
}
