// 桌面入口：ExternalEventLoop 实现与 desktop_main（从 main.mbt 拆出）。
///|
impl @external_loop_integration.ExternalEventLoop for GpuiLoop with fn poll(
  self,
  timeout?,
) {
  // Apply the window/taskbar icon as soon as the hwnd exists (retry each
  // poll until FindWindowW succeeds; usually the first frame).
  if !self.ctx.icon_done.val {
    self.ctx.icon_done.val = desktop_apply_icon()
  }
  // busy timer: refresh once per elapsed second so "思考中 · Ns" ticks live
  if self.ctx.state.val.busy {
    let secs = ((@mooncoder.js_now_ms() - self.ctx.state.val.busy_started) / 1000.0).to_int()
    if secs != self.ctx.last_timer_sec.val {
      self.ctx.last_timer_sec.val = secs
      self.ctx.dirty.val = true
    }
  } else {
    self.ctx.last_timer_sec.val = -1
  }
  // 自动化任务到期检查：每秒一次（后台触发已开启任务）
  if @mooncoder.js_now_ms() - self.ctx.tasks_last_check.val >= 1000.0 {
    self.ctx.tasks_last_check.val = @mooncoder.js_now_ms()
    desktop_tasks_check_due(self.ctx)
  }
  // Drive the gpui message pump; wake messages posted by the async runtime
  // (Host::wake → PostThreadMessageW) interrupt this wait immediately.
  // Wake messages interrupt this wait immediately, so a 16ms tick is enough
  // for smooth streaming while avoiding a busy 8ms poll loop.
  // 输入光标闪烁：每 500ms 翻转相位并置 dirty（聚焦且非 busy 时才重绘）
  let phase = ((@mooncoder.js_now_ms() / 500.0) % 2.0).to_int()
  if phase != self.ctx.blink_phase.val {
    self.ctx.blink_phase.val = phase
    if (self.ctx.state.val.input_focused && !self.ctx.state.val.busy) ||
      (self.ctx.settings_open.val && self.ctx.settings.val.field >= 0) {
      self.ctx.dirty.val = true
    }
  }
  let default_timeout = 16
  let dispatch_timeout = match timeout {
    Some(t) =>
      if @mooncoder.is_windows() {
        t
      } else if t > default_timeout {
        default_timeout
      } else {
        t
      }
    None => default_timeout
  }
  self.ctx.poll_count.val = self.ctx.poll_count.val + 1
  let pc = self.ctx.poll_count.val
  if pc <= 10 || pc % 100 == 0 {
    @mooncoder.log_debug("poll #\{pc}")
  }
  match self.ctx.host.dispatch(dispatch_timeout) {
    Err(e) => {
      @mooncoder.log_append("dispatch err #\{pc}: \{e.operation()} \{e.code().label()}")
      self.ctx.done.val = true
    }
    Ok(events) => {
      if pc <= 10 || events.length() > 0 {
        let kinds = StringBuilder()
        for ev in events {
          let k = ev.kind()
          let desc = match k {
            @platform.Created => "Created"
            @platform.Resized(..) => "Resized"
            @platform.Moved(..) => "Moved"
            @platform.ScaleChanged => "ScaleChanged"
            @platform.FocusChanged(_) => "Focus"
            @platform.VisibilityChanged(_) => "Visibility"
            @platform.Input(_) => "Input"
            @platform.Composition(_) => "Composition"
            @platform.CloseRequested => "CloseReq"
            @platform.Destroyed => "Destroyed"
            @platform.FrameCompleted => "FrameCompleted"
            @platform.Wake => "Wake"
            @platform.ExitRequested => "ExitReq"
          }
          kinds.write_string(desc + " ")
        }
        @mooncoder.log_debug("dispatch #\{pc} events=\{events.length()}: \{kinds}")
      }
      desktop_handle_events(self.ctx, events)
    }
  }
  // WebView2 异步状态落地（URL/标题/加载/前进后退/失败回落）。
  desktop_browser_poll(self.ctx)
  // 生成结束后自动发送该会话队列里的下一条消息。
  desktop_maybe_flush_queue(self.ctx)
  desktop_present_if_dirty(self.ctx)
}

///|
impl @external_loop_integration.ExternalEventLoop for GpuiLoop with fn get_wakeup_callback_for_foreign_thread(
  _self,
) {
  // Called from the async runtime's dedicated waiting thread.
  // 契约（external_loop.mbt）：回调只能直接调 C FFI，且 FFI 内不得做任何
  // MoonBit 引用计数。这里唯一做的事是 PostThreadMessageW(WM_NULL)：
  // 不读全局、不取 Host、不构造 Result（审计 P1-1）。
  () => mc_ui_wake()
}

///|
impl @external_loop_integration.ExternalEventLoop for GpuiLoop with fn terminate(
  self,
) {
  ignore(self.ctx.host.request_exit())
  self.ctx.done.val = true
}

///|
pub async fn desktop_main(host : &DesktopHost) -> Unit {
  let exe_dir = desktop_exe_dir()
  // 审计 P2-3：日志默认落 exe 旁（不可写时回落 %LOCALAPPDATA%\mooncoder），
  // 用户侧出事才有现场可查。必须在其它 log_append 之前初始化。
  @mooncoder.log_init(exe_dir)
  // 审计 P3：崩溃处理器要在任何窗口 / 异步任务之前装好，否则早期崩溃
  // （比如 Host::start 失败）就没有现场。
  @mooncoder.crash_install()
  @mooncoder.log_append("=== main 开始 ===")
  @mooncoder.log_append("host started")
  // 调试钩子：MOONCODER_WINDOW_SIZE=1180x560 指定初始窗口尺寸（默认 1180x780），
  // 用于在小窗口下核对设置正文滚动等布局。不设置时行为不变。
  let mut win_w = 1180
  let mut win_h = 780
  let size_env = @mooncoder.js_env_get("MOONCODER_WINDOW_SIZE")
  if size_env != "" {
    // "1180x560" → [1180, 560]（复用任务表单的数字扫描，支持 x / X / 逗号分隔）
    let nums = desktop_tasks_scan_ints(size_env)
    if nums.length() > 0 {
      win_w = nums[0].clamp(min=480, max=10000)
    }
    if nums.length() > 1 {
      win_h = nums[1].clamp(min=360, max=10000)
    }
    @mooncoder.log_debug("调试: 初始窗口 \{win_w}x\{win_h}")
  }
  let window = desktop_required(
    host.create_window(win_w, win_h, "mooncoder desktop"),
  )
  let (width, height, scale) = desktop_required(host.window_metrics(window))
  @mooncoder.log_append("window created \{width}x\{height} scale=\{scale}")
  // 会话文件放 exe 旁（兼容旧 dist 路径）；中文目录同样可读写
  let sessions_beside = desktop_join_path(exe_dir, "mooncoder-sessions.json")
  g_sessions_path.val = sessions_beside
  g_sessions_write_path.val = sessions_beside
  let prefs = desktop_load_ui(exe_dir)
  let key = if prefs.api_key != "" {
    Some(prefs.api_key)
  } else {
    @mooncoder.resolve_api_key()
  }
  let fallback_key = match key {
    Some(k) => k
    None => ""
  }
  let notice = if fallback_key != "" || prefs.api_key != "" {
    ""
  } else {
    "未检测到 API key（ZAI_CODING_CN_API_KEY 等），可用 /key <key> 设置"
  }
  let theme = desktop_theme_by_name(prefs.theme)
  let (sessions, active_loaded) = desktop_load_sessions()
  let active_session = if active_loaded < 0 || active_loaded >= sessions.length() {
    0
  } else {
    active_loaded
  }
  // 工作区路径：优先使用真实进程 cwd（即启动时的当前目录），避免继承来的
  // 陈旧 %CD% 环境变量导致「工作区」与实际 list_dir / 插件扫描不一致。
  let proc_cwd = @mooncoder.js_get_cwd()
  let raw_cwd = if proc_cwd != "" { proc_cwd } else { @mooncoder.js_env_get("CD") }
  // 若进程 cwd 恰好是盘符根目录（如从 D:\ 启动），列表会显示整盘根文件，
  // 并非用户期望的工作区；此时回落到 exe 所在目录（dist）。
  let cwd_env = if raw_cwd == "" || desktop_is_drive_root(raw_cwd) {
    exe_dir
  } else {
    raw_cwd
  }
  let ctx = DesktopCtx::{
    host,
    window,
    state: Ref(
      AppState::{
        msgs: sessions[active_session].msgs,
        sessions,
        active_session,
        input: "",
        busy: false,
        busy_started: 0.0,
        notice,
        width,
        height,
        scale,
        scroll: 0,
        theme,
        input_focused: true,
        input_caret: 0,
        input_anchor: 0,
        sel_msg_a: -1,
        sel_off_a: 0,
        sel_msg_b: -1,
        sel_off_b: 0,
        sidebar_query: "",
        sidebar_search_focus: false,
        attachments: [],
        input_view_row: 0,
        input_view_manual: false,
        input_manual_caret: 0,
      },
    ),
    dirty: Ref(true),
    done: Ref(false),
    ui: Ref(prefs),
    fallback_key,
    exe_dir,
    icon_done: Ref(false),
    layout: Ref(desktop_default_layout()),
    hover: Ref(false),
    hover_pos: Ref((@primitives.Point::new(0.0, 0.0).unwrap(), false)),
    dropdown_open: Ref(false),
    scroll_drag: Ref(None),
    scroll_total_cache: Ref(0),
    wrap_cache: Ref(Map([])),
    cursor_kind: Ref(-1),
    sidebar_open: Ref(true),
    workspace_open: Ref(false),
    workspace_w: Ref(WORKSPACE_W),
    workspace_resize_drag: Ref(false),
    workspace_files: Ref([]),
    workspace_tab: Ref("files"),
    workspace_preview_tabs: Ref([]),
    browser: Ref(desktop_browser_default()),
    workspace_path: Ref(if cwd_env == "" { "." } else { cwd_env }),
    workspace_browse_path: Ref(if cwd_env == "" { "." } else { cwd_env }),
    workspace_dirs: Ref([]),
    panel_open: Ref(0),
    model_query: Ref(""),
    settings_open: Ref(false),
    settings: Ref(desktop_settings_draft(prefs)),
    plugins: Ref([]),
    help_open: Ref(false),
    tasks_open: Ref(false),
    tasks: Ref([]),
    tasks_loaded: Ref(false),
    tasks_draft: Ref(None),
    tasks_tab: Ref(0),
    tasks_query: Ref(""),
    tasks_scroll: Ref(0),
    tasks_drag: Ref(false),
    tasks_notice: Ref(""),
    tasks_dd: Ref(-1),
    tasks_search_focus: Ref(false),
    tasks_last_check: Ref(0.0),
    more_menu_open: Ref(false),
    last_timer_sec: Ref(-1),
    last_wake_ms: Ref(0.0),
    poll_count: Ref(0),
    pending_confirm: Ref(None),
    confirm_lock: Ref(false),
    session_allow: Ref(Map([])),
    exit_confirm_open: Ref(false),
    resize_pending: Ref(false),
    last_resize_ms: Ref(0.0),
    err_dumped: Ref(false),
    present_busy_seen: Ref(0),
    present_busy_last_ms: Ref(0.0),
    present_retry_at: Ref(0.0),
    ime_logged: Ref(false),
    blink_phase: Ref(-1),
    input_drag: Ref(false),
    msg_drag: Ref(false),
    sidebar_scroll: Ref(0),
    sidebar_scroll_drag: Ref(None),
    sidebar_collapsed: Ref(Map([])),
    workspace_collapsed: Ref(Map([])),
    session_queue: Ref([]),
    last_session_save: Ref(0.0),
    settings_drag: Ref(false),
    settings_scroll: Ref(0.0),
    delete_gen_pending: Ref(-1),
    input_scroll_grab: Ref(None),
    desktop_bg_hint_shown: Ref(false),
    tg: None,
  }
  // 恢复持久化的工作目录（影响 run_command / list_dir 的 cwd）
  if prefs.workdir != "" && prefs.workdir != "." &&
    !desktop_is_drive_root(prefs.workdir) &&
    @mooncoder.js_path_exists(prefs.workdir) {
    @mooncoder.set_tool_cwd(prefs.workdir)
    ctx.workspace_path.val = prefs.workdir
  } else if ctx.workspace_path.val != "" && ctx.workspace_path.val != "." {
    // 未显式配置工作目录时，把工具 cwd 固定为进程当前目录，使系统提示、
    // list_dir、插件扫描与工作区面板保持一致。
    @mooncoder.set_tool_cwd(ctx.workspace_path.val)
  }
  // 工作区面板默认浏览代理工作区根目录。
  ctx.workspace_browse_path.val = ctx.workspace_path.val
  desktop_refresh_workspace(ctx)
  // 诊断日志：工作区最终取值与列目录来源（排查「列出盘符根目录」问题）。
  let ws_listing = @mooncoder.list_dir_public(ctx.workspace_path.val)
  @mooncoder.log_debug(
    "工作区初始化: proc_cwd=\{proc_cwd} raw=\{raw_cwd} resolved=\{ctx.workspace_path.val} tool_cwd=\{@mooncoder.tool_cwd()} exe=\{exe_dir}",
  )
  @mooncoder.log_debug(
    "工作区列表: " + @mooncoder.js_substr(ws_listing.replace(old="\n", new="|"), 0, 160),
  )
  // 发现插件并把启用的插件工具注入核心工具表
  desktop_reload_plugins(ctx)
  // 调试钩子：MOONCODER_OPEN_SETTINGS=5 或 5@120 启动即打开设置分区（可选指定
  // 正文滚动像素），用于截图核对布局。不设置时完全不生效。
  let open_settings_env = @mooncoder.js_env_get("MOONCODER_OPEN_SETTINGS")
  if open_settings_env != "" {
    let at = match open_settings_env.find("@") {
      Some(i) => i
      None => open_settings_env.length()
    }
    let sec_parts = desktop_tasks_scan_ints(open_settings_env[:at].to_owned())
    let sec = if sec_parts.length() > 0 {
      sec_parts[0].clamp(min=0, max=6)
    } else {
      0
    }
    let scroll_px = if at < open_settings_env.length() {
      let tail = desktop_tasks_scan_ints(
        open_settings_env[at + 1:].to_owned(),
      )
      if tail.length() > 0 {
        tail[0].to_double()
      } else {
        0.0
      }
    } else {
      0.0
    }
    desktop_open_settings_at(ctx, sec)
    ctx.settings_scroll.val = scroll_px.clamp(min=0.0, max=100000.0)
    @mooncoder.log_debug("调试: 打开设置分区 \{sec}（scroll=\{scroll_px}）")
  }
  // Register the external event loop before any real async work starts,
  // as required by moonbitlang/core/async.
  let loop_impl = GpuiLoop::{ ctx }
  mc_ui_bind_wake()
  @async.set_external_event_loop(loop_impl)
  // 工作区跟随会话：启动时恢复激活会话绑定的工作区。
  desktop_apply_session_workdir(ctx, ctx.state.val.active_session)
  desktop_present(ctx)
  // Keeper task: run until the window is closed; agent tasks are spawned
  // into this group from the Enter key handler and stream on the main thread.
  @async.with_task_group(tg => {
    ctx.tg = Some(tg)
    // 启动外部平台集成（设置 → 集成，凭据来自 mooncoder-ui.json）
    desktop_restart_integrations(ctx)
    let mut job_poll_tick = 0
    while !ctx.done.val && host.state() != DesktopHostState::Stopped {
      @async.sleep(16)
      job_poll_tick += 1
      // 每 4 个 16ms tick（约 64ms）轮询一次后台作业完成状态；
      // poll_job_notifications 保证每个作业只通知一次，输出本身由作业工具按需读取。
      if job_poll_tick >= 4 {
        job_poll_tick = 0
        for note in @mooncoder.poll_job_notifications() {
          desktop_sys_msg(ctx, note)
        }
      }
    }
  })
  let state_desc = match host.state() {
    DesktopHostState::Running => "Running"
    DesktopHostState::Quiescing => "Quiescing"
    _ => "Stopped"
  }
  @mooncoder.log_append("keeper 退出, host.state=\{state_desc} done=\{ctx.done.val}")
  ignore(host.destroy_window(window))
  ignore(host.stop())
  @mooncoder.log_append("=== main 结束 ===")
}
