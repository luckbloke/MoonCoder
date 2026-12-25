// 场景构建与呈现：sanitize、desktop_scene、present、repaint 与脏帧呈现（从 main.mbt 拆出）。
///|
/// present 遇到 DirectWrite UNSUPPORTED（缺字形/彩色字形等）时切到仅 ASCII
/// 文本兜底，保证任何环境下至少还能显示界面骨架而不是整窗白屏。
let g_text_ascii_fallback : Ref[Bool] = Ref(false)

///|
/// 单行文本可安全栅格化的字符白名单（Segoe UI + 中文回退字体、单色字形）。
/// DirectWrite 只要遇到一个缺字形（glyph index 0）或彩色字形，整帧 present
/// 就会返回 unsupported_capability 导致白屏。因此不放行私有区、非 BMP、
/// 未分配码位、emoji 和组合控制符。
fn desktop_char_displayable(code : Int) -> Bool {
  // ASCII 可打印 + Latin-1（含 · ± × 等）
  (code >= 0x20 && code <= 0x7E) ||
  (code >= 0xA0 && code <= 0xFF) ||
  // General Punctuation：“ ” … — – • 等
  (code >= 0x2010 && code <= 0x2027) ||
  // 界面箭头 / 数学符号 / 图标（cmd/desktop_ui 源码里实际用到的字符）
  code == 0x2139 ||
  (code >= 0x2190 && code <= 0x2193) ||
  code == 0x21B0 ||
  code == 0x21B5 ||
  code == 0x21BB ||
  code == 0x21C4 ||
  code == 0x2212 ||
  code == 0x221E ||
  code == 0x2264 ||
  code == 0x2265 ||
  code == 0x2295 ||
  code == 0x22EF ||
  code == 0x2302 ||
  code == 0x2315 ||
  (code >= 0x23F1 && code <= 0x23F3) ||
  code == 0x23F9 ||
  // Geometric Shapes（▤ ▸ ▾ ◇ ◈ ○ ● 等）
  (code >= 0x25A0 && code <= 0x25FF) ||
  code == 0x2630 ||
  code == 0x2699 ||
  code == 0x26A0 ||
  code == 0x26F6 ||
  code == 0x270E ||
  code == 0x2713 ||
  code == 0x2715 ||
  code == 0x2726 ||
  code == 0x27A4 ||
  code == 0x27F3 ||
  // CJK 标点、汉字、全角符号（中文回退字体）
  (code >= 0x3000 && code <= 0x303F) ||
  (code >= 0x4E00 && code <= 0x9FFF) ||
  (code >= 0xFF00 && code <= 0xFFEF)
}

///|
fn desktop_sanitize_line_impl(s : String, ascii_only : Bool) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c : Char = ch
    let code = c.to_int()
    if code == 0x0A || code == 0x0D || code == 0x09 {
      sb.write_char(' ')
    } else if ascii_only {
      if code >= 0x20 && code <= 0x7E {
        sb.write_char(ch)
      }
    } else if desktop_char_displayable(code) {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Sanitize one line of text for the gpui legacy ABI / DirectWrite raster:
/// - 控制字符（\n \r \0 \t 及 U+2028/2029）→ 空格（present UNSUPPORTED）
/// - emoji / 变体选择符 / ZWJ（彩色字体回退 → UNSUPPORTED_COLOR）→ 删除
/// - 私有区（U+E000..U+F8FF，损坏文件/二进制读取结果里常见）→ 删除，
///   否则缺字形导致整帧 present 失败。
/// - 白名单之外的非常用字符 → 删除
fn desktop_sanitize_line(s : String) -> String {
  desktop_sanitize_line_impl(s, g_text_ascii_fallback.val)
}

///|
/// Build the whole frame: header bar, transcript, scrollbar, input + send.
///|
fn desktop_scene(ctx : DesktopCtx) -> @scene.SceneSnapshot {
  let state = ctx.state.val
  // P1-3 第一步：算布局 / 发射 items 分开。几何单测见 layout_wbtest.mbt。
  let layout = desktop_scene_layout(ctx)
  let items = desktop_scene_emit(ctx, layout)
  let viewport = desktop_rect(0.0, 0.0, state.width, state.height)
  // 设置正文的裁剪链（id 0）：滚动时正文内容必须被关在可视区里，否则会盖到
  // 头部/底栏上。只有设置弹窗打开时才会有 item 引用它。
  let chains : Array[@scene.ClipChain] = if ctx.settings_open.val {
    [@scene.ClipChain::new(0, [ctx.layout.val.settings_body_rect])]
  } else {
    []
  }
  match @scene.SceneSnapshot::new(viewport, state.scale, [], chains, items) {
    Ok(s) => s
    // 极端尺寸下某一项可能校验失败（NaN / 非有限变换）。整帧校验不通过时
    // 宁可退化成空场景（这一帧空白，下一帧重试），也不 abort 整进程。
    Err(_) =>
      match @scene.SceneSnapshot::new(viewport, state.scale, [], [], []) {
        Ok(empty) => empty
        Err(_) => abort("scene snapshot 无法构造（viewport/scale 非法）")
      }
  }
}

///|
/// 算布局：只读窗口尺寸 / 面板开合 / 消息行数，产出 `SceneLayout`。
/// 几何本身是 layout.mbt 里的纯函数，这里只喂输入（总行数走换行缓存）。
fn desktop_scene_layout(ctx : DesktopCtx) -> SceneLayout {
  let state = ctx.state.val
  let sidebar_open = ctx.sidebar_open.val
  let workspace_open = ctx.workspace_open.val
  let sidebar_w = if sidebar_open { SIDEBAR_W } else { 0.0 }
  let workspace_w = desktop_workspace_layout_width(ctx)
  let input_w = desktop_layout_input_width(state.width, sidebar_w, workspace_w)
  let input_height = desktop_input_height(state, input_w)
  let queue_h = desktop_queue_height(desktop_queue_active(ctx).length())
  let base = desktop_layout_metrics(
    state.width,
    state.height,
    sidebar_open,
    workspace_open,
    state.notice != "",
    input_height,
    queue_h=queue_h,
    workspace_w=workspace_w,
  )
  let total_lines = desktop_total_lines(ctx, state, base.text_w)
  desktop_layout_with_lines(base, total_lines, state.scroll)
}

///|
/// 发射 items：把当前状态画出来。窗口相关尺寸一律来自 `layout`，本函数不再算。
/// 字段先绑定成同名局部量，是为了让下面四千行渲染代码保持原样。
fn desktop_scene_emit(
  ctx : DesktopCtx,
  layout : SceneLayout,
) -> Array[@scene.SceneItem] {
  let state = ctx.state.val
  let (hp0, _) = ctx.hover_pos.val
  // 每帧先重置命中区：谁负责的矩形由谁写（各自 `ctx.layout.val = {.., x}`）。
    ctx.layout.val = UiLayout::{
      input_rect: layout.box_rect,
      input_track_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      input_thumb_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      input_line_rects: [],
      msg_line_rects: [],
      send_rect: layout.send_rect,
      msgs_rect: layout.msgs_rect,
      track_rect: layout.track_rect,
      thumb_rect: layout.thumb_rect,
      scrollable: layout.max_scroll,
      dropdown_items: [],
      panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tb_sessions_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tb_workspace_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_rect: desktop_rect(
        0.0,
        layout.toolbar_top,
        SIDEBAR_W,
        state.height - layout.toolbar_top - STATUS_H,
      ),
      sidebar_items: [],
      sidebar_del_rects: [],
      reasoning_headers: [],
      tool_headers: [],
      tool_entry_headers: [],
      diff_headers: [],
      att_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      inp_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      inp_model_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    inp_perm_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    perm_panel_items: [],
    perm_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      ws_panel_items: [],
      ws_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      model_panel_items: [],
      model_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      model_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      confirm_allow_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      confirm_always_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      confirm_deny_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      exit_stop_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      exit_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      help_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      help_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      quick_prompts: [],
      welcome_actions: [],
      tb_settings_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      menu_rects: [],
      sidebar_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_refresh_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_new_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_search_icon_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    sidebar_ws_toggle_rects: [],
    sidebar_ws_new_rects: [],
      sidebar_menu_rects: [],
      sidebar_more_rects: [],
      sidebar_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_track_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_thumb_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      sidebar_scrollable: 0,
      sidebar_toggle_rects: [],
      workspace_refresh_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_pick_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_back_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_root_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_file_rects: [],
      workspace_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_resize_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_content_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      workspace_tab_rects: [],
      workspace_tab_close_rects: [],
      browser_url_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      browser_back_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      browser_forward_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      browser_reload_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      browser_body_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      preview_body_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      queue_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      queue_remove_rects: [],
      queue_edit_rects: [],
      queue_send_rects: [],
      model_manage_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_nav_rects: [],
      settings_card_edit_rects: [],
      settings_toggle_rects: [],
      settings_rule_del_rects: [],
      settings_rule_add_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_plugin_toggle_rects: [],
      settings_plugin_reload_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_plugin_open_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_plugin_sample_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_search_reload_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_search_plugins_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_search_sample_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_search_toggle_rects: [],
      settings_mode_toggle_rects: [],
      settings_exec_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_exec_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_rounds_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_rounds_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_planner_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_planner_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_tool_minus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_tool_plus_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_context_step_rects: [],
      settings_openfile_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_edit_save_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_edit_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      att_remove_rects: [],
      delgen_stop_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      delgen_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_preset_rects: [],
      settings_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_body_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_field_rects: [],
      settings_theme_rects: [],
      settings_model_rects: [],
      settings_model_del_rects: [],
      settings_provider_del_rects: [],
      settings_add_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_fetch_rects: [],
      settings_form_fetch_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_fetch_item_rects: [],
      settings_fetch_all_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_fetch_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_save_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_panel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_panel_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_tab_rects: [],
      tasks_search_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_empty_new_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_item_rects: [],
      tasks_del_rects: [],
      tasks_toggle_rects: [],
      tasks_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_create_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_field_rects: [],
      tasks_loc_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_repeat_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_tz_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      tasks_dd_item_rects: [],
      tasks_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
    }
  let e = EmitCtx::{
    ctx,
    layout,
    state,
    theme: state.theme,
    hp0,
    viewport: desktop_rect(0.0, 0.0, state.width, state.height),
    items: [],
    id: Ref(2UL),
    clip: Ref(None),
  }
  // 顺序即 z 序：后面的盖住前面的。
  emit_background(e)
  emit_toolbar(e)
  emit_chat_header(e)
  emit_welcome(e)
  emit_compress_notice(e)
  emit_transcript(e)
  emit_queue(e)
  emit_input_box(e)
  emit_scrollbar(e)
  emit_input_tools(e)
  emit_sidebar(e)
  emit_workspace(e)
  emit_status_bar(e)
  emit_model_menu(e)
  emit_input_menus(e)
  emit_settings_dialog(e)
  emit_delete_confirm(e)
  emit_help_modal(e)
  emit_tasks_modal(e)
  emit_danger_confirm(e)
  emit_exit_confirm(e)
  e.items
}

///|
/// Diagnose one text item against every MoonBit-side present precondition.
fn desktop_diag_text(label : String, idx : Int, size : Double) -> Unit {
  let sb = StringBuilder()
  for ch in label {
    let c : Char = ch
    let code = c.to_int()
    if code == 0 || code == 0x0A || code == 0x0D || code == 0x2028 || code == 0x2029 {
      sb.write_string("U+\{code.to_string(radix=16)} ")
    }
  }
  let bad = sb.to_string()
  if bad != "" {
    @mooncoder.log_debug("diag text[\{idx}] 禁字符: \{bad} text=\{@mooncoder.js_substr(label, 0, 60)}")
  }
  let _ = size
}

///|
fn desktop_present(ctx : DesktopCtx) -> Unit {
  let mut snapshot = desktop_scene(ctx)
  let mut items = snapshot.items()
  // Self-diagnostics are expensive (full item scan + string checks), so only
  // run them during the first few frames of a session.
  if ctx.poll_count.val <= 3 {
    let mut text_count = 0
    let mut max_font = 0.0
    for i, it in items {
      match it {
        @scene.TextItem(text~, font_size~, ..) | @scene.TextRunItem(text~, font_size~, ..) => {
          text_count += 1
          if font_size > max_font {
            max_font = font_size
          }
          if text_count <= 200 {
            desktop_diag_text(text, i, font_size)
          }
        }
        _ => ()
      }
    }
    @mooncoder.log_debug("present 诊断: items=\{items.length()} text=\{text_count} max_font=\{max_font} scale=\{snapshot.scale()}")
  }
  let mut result = ctx.host.present(ctx.window, snapshot)
  let mut need_ascii_fallback = false
  match result {
    Err(err) =>
      if err.code().label() == "unsupported_capability" &&
        !g_text_ascii_fallback.val {
        need_ascii_fallback = true
      }
    Ok(_) => ()
  }
  if need_ascii_fallback {
    // DirectWrite 整帧栅格失败（缺字形 / 彩色字形等）时的最后兜底：切到仅
    // ASCII 文本重建当前帧并立即重试，避免整个窗口永久白屏。
    g_text_ascii_fallback.val = true
    @mooncoder.log_append(
      "present unsupported_capability: 切换 ASCII 文本兜底并重试",
    )
    snapshot = desktop_scene(ctx)
    items = snapshot.items()
    result = ctx.host.present(ctx.window, snapshot)
  }
  match result {
    Ok(_) => {
      ctx.present_retry_at.val = 0.0
      if ctx.poll_count.val <= 1 {
        @mooncoder.log_debug("present OK (items=\{items.length()})")
      }
    }
    Err(e) => {
      let label = e.code().label()
      // Busy = 上一帧仍在渲染管线中：保留 dirty，下个 poll 重试，不丢帧。
      // 这类重试可能每帧发生，逐条写日志会把 mooncoder.log 冲成 80% 噪音，
      // 因此按分钟聚合成一条（首次立即记，之后每 60s 报一次累计次数）。
      if label == "busy" {
        ctx.dirty.val = true
        ctx.present_busy_seen.val = ctx.present_busy_seen.val + 1
        let now = @mooncoder.js_now_ms()
        if ctx.present_busy_seen.val == 1 ||
          now - ctx.present_busy_last_ms.val >= 60_000.0 {
          @mooncoder.log_debug(
            "present busy: 累计 \{ctx.present_busy_seen.val} 次（渲染管线忙，已合并重试）",
          )
          ctx.present_busy_seen.val = 0
          ctx.present_busy_last_ms.val = now
        }
      } else {
        // 非 busy 失败也必须重试：之前失败后 dirty 被清掉，窗口会永久停在黑屏。
        // 500ms 退避避免持续失败时空转 / 刷日志。
        let now = @mooncoder.js_now_ms()
        ctx.dirty.val = true
        ctx.present_retry_at.val = now + 500.0
        @mooncoder.log_append("present err: \{e.operation()} \{label}")
        if ctx.poll_count.val > 0 {
          // 每次 present 失败都记录（Bug B：黑色矩形渲染损坏的现场证据）
          @mooncoder.log_append("present 错误: code=\{label} poll=\{ctx.poll_count.val}")
          // 首次非 busy 失败时导出可疑字符，定位 raster UNSUPPORTED 来源
          if !ctx.err_dumped.val {
            ctx.err_dumped.val = true
            let mut shown = 0
            for it in desktop_scene(ctx).items() {
              match it {
                @scene.TextItem(text~, font_size~, ..) | @scene.TextRunItem(text~, font_size~, ..) => {
                  let sb = StringBuilder()
                  for ch in text {
                    let code = ch.to_int()
                    if code >= 0x2000 && code <= 0xFFFF && !(code >= 0x4E00 && code <= 0x9FFF) {
                      sb.write_string("U+\{code.to_string(radix=16)} ")
                    }
                  }
                  let d = sb.to_string()
                  if d != "" && shown < 30 {
                    shown += 1
                    @mooncoder.log_append("errdump f\{font_size}: \{d} | \{@mooncoder.js_substr(text, 0, 50)}")
                  }
                }
                _ => ()
              }
            }
            @mooncoder.log_append("errdump 完成 \{shown} 条")
          }
        }
      }
    }
  }
}

///|
/// Mark dirty and interrupt the dispatch wait so the next frame shows ASAP.
/// Streaming callbacks can fire many times per millisecond; throttle wakeups
/// to ~one per 12ms so the UI stays smooth instead of flooding the message
/// queue. The dispatch timeout still guarantees a frame within one tick.
fn desktop_repaint(ctx : DesktopCtx) -> Unit {
  ctx.dirty.val = true
  let now = @mooncoder.js_now_ms()
  if now - ctx.last_wake_ms.val >= 12.0 {
    ctx.last_wake_ms.val = now
    // 走纯 FFI（与跨线程唤醒同一条路径）：不再每次唤醒构造 Result、也不再
    // 依赖 Host 实例（审计 P2）。
    mc_ui_wake()
  }
}

///|
/// 唤醒 UI 消息泵（集成事件投递用）。纯 C FFI：不分配、不碰 MoonBit 堆，
/// 因此也可用于少数真正跨线程的边界（见 docs/threading-model.md）。
/// 不节流：事件投递本身低频，丢一次唤醒会让消息最多等一个 poll 周期（16ms）；
/// desktop_repaint 的 12ms 节流是为高频流式回调准备的。
fn desktop_wake_ui() -> Unit {
  mc_ui_wake()
}


///|
/// Present a frame if something changed since the last poll.
fn desktop_present_if_dirty(ctx : DesktopCtx) -> Unit {
  if ctx.done.val || ctx.host.state() != DesktopHostState::Running {
    ctx.dirty.val = false
    return
  }
  if ctx.dirty.val {
    // 非 busy present 失败后的退避窗口：保持 dirty，到点自动重试，避免黑屏定格。
    if @mooncoder.js_now_ms() < ctx.present_retry_at.val {
      return
    }
    // B: resize 风暴节流 — 拖动中最多 ~12fps 重建，静默 100ms 后补一帧
    if ctx.resize_pending.val && @mooncoder.js_now_ms() - ctx.last_resize_ms.val < 100.0 {
      mc_ui_wake()
      return
    }
    ctx.resize_pending.val = false
    match ctx.host.window_metrics(ctx.window) {
      Ok((w, h, s)) => {
        if w > 0.0 && h > 0.0 {
          let (vw, vh) = desktop_view_size(w, h)
          ctx.state.val = { ..ctx.state.val, width: vw, height: vh, scale: s }
          desktop_clamp_scroll(ctx)
          desktop_present(ctx)
        }
        // P1: keep the IME composition/candidate window glued to the input
        // caret (fires on focus / input change / resize — every presented
        // frame). imm32 FFI 是确定性方案；set_text_composition_caret 保留兜底。
        // 设置对话框聚焦输入框时同样跟随其光标位置。
        if ctx.settings_open.val && ctx.settings.val.field >= 0 {
          let f = ctx.settings.val.field
          for _, (fidx, fr) in ctx.layout.val.settings_field_rects {
            if fidx == f {
              let hwnd = g_desktop_hwnd.val
              if hwnd != 0L {
                let ftext = desktop_settings_field_value(ctx.settings.val, f)
                let fcaret = desktop_clamp_index(ftext, ctx.settings.val.field_caret)
                let px = ((fr.left() + 10.0 + desktop_measured_prefix_width(ftext, fcaret, SMALL_SIZE)) * ctx.state.val.scale).to_int()
                let py = ((fr.top() + 10.0) * ctx.state.val.scale).to_int()
                let rc = desktop_ime_set_caret(hwnd, px, py)
                if !ctx.ime_logged.val {
                  ctx.ime_logged.val = true
                  @mooncoder.log_debug("settings ime_set_caret 返回 \{rc}（field=\{f}）")
                }
              }
            }
          }
        } else if ctx.tasks_open.val && (ctx.tasks_draft.val is Some(d)) && d.field >= 0 {
          // 自动化任务字段：IME 候选窗跟随光标（与设置窗口一致）
          let f = d.field
          for _, (fidx, fr) in ctx.layout.val.tasks_field_rects {
            if fidx == f {
              let hwnd = g_desktop_hwnd.val
              if hwnd != 0L {
                let ftext = desktop_tasks_field_value(d, f)
                let fcaret = desktop_clamp_index(ftext, d.field_caret)
                // 日期/时间字段的光标按值文本起点计算（字段矩形已含偏移）
                let (cxv, cyv) = desktop_tasks_caret_xy(ftext, fcaret, fr)
                let px = (cxv * ctx.state.val.scale).to_int()
                let py = ((cyv + 18.0) * ctx.state.val.scale).to_int()
                let rc = desktop_ime_set_caret(hwnd, px, py)
                if !ctx.ime_logged.val {
                  ctx.ime_logged.val = true
                  @mooncoder.log_debug("tasks ime_set_caret 返回 \{rc}（field=\{f}）")
                }
              }
            }
          }
        } else if ctx.panel_open.val == 2 {
          // 输入区模型下拉搜索框：IME 候选窗跟随搜索词光标
          let mr = ctx.layout.val.model_search_rect
          if mr.size().width() > 0.0 {
            let qtext = ctx.model_query.val
            let cx = (mr.left() + 10.0 + desktop_text_width(qtext, SMALL_SIZE) + 1.0)
              .clamp(min=mr.left() + 10.0, max=mr.right() - 4.0)
            let cy = mr.top() + 5.0
            ignore(
              ctx.host.set_text_composition_caret(
                ctx.window,
                desktop_rect(cx, cy, 1.0, 18.0),
              ),
            )
            let hwnd = g_desktop_hwnd.val
            if hwnd != 0L {
              let px = (cx * ctx.state.val.scale).to_int()
              let py = ((cy + 18.0) * ctx.state.val.scale).to_int()
              ignore(desktop_ime_set_caret(hwnd, px, py))
            }
          }
        } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
          // 侧栏搜索框：IME 候选窗跟随搜索框光标（原先缺失 → 候选窗飘到
          // 上次输入框位置 / 窗口左上角）。
          let sr = ctx.layout.val.sidebar_search_rect
          if sr.size().width() > 0.0 {
            let stext = ctx.state.val.sidebar_query
            let cx = (sr.left() + 10.0 + desktop_text_width(stext, SMALL_SIZE) + 1.0)
              .clamp(min=sr.left() + 10.0, max=sr.right() - 4.0)
            let cy = sr.top() + 7.0
            ignore(
              ctx.host.set_text_composition_caret(
                ctx.window,
                desktop_rect(cx, cy, 1.0, 18.0),
              ),
            )
            let hwnd = g_desktop_hwnd.val
            if hwnd != 0L {
              let px = (cx * ctx.state.val.scale).to_int()
              let py = ((cy + 18.0) * ctx.state.val.scale).to_int()
              let rc = desktop_ime_set_caret(hwnd, px, py)
              if !ctx.ime_logged.val {
                ctx.ime_logged.val = true
                @mooncoder.log_debug("sidebar ime_set_caret 返回 \{rc}")
              }
            }
          }
        } else if desktop_browser_editing(ctx) {
          // 工作区浏览器地址栏：IME 候选窗必须跟随地址栏光标，而不是停留在
          // 上次聚焦的会话输入框位置。
          let br = ctx.layout.val.browser_url_rect
          if br.size().width() > 0.0 {
            let b = ctx.browser.val
            let bcaret = desktop_clamp_index(b.url_input, b.caret)
            let cx = (br.left() + 10.0 +
              desktop_measured_prefix_width(b.url_input, bcaret, 11.0)).clamp(
              min=br.left() + 10.0,
              max=br.right() - 4.0,
            )
            let cy = br.top() + 4.0
            ignore(
              ctx.host.set_text_composition_caret(
                ctx.window,
                desktop_rect(cx, cy, 1.0, 18.0),
              ),
            )
            let hwnd = g_desktop_hwnd.val
            if hwnd != 0L {
              let px = (cx * ctx.state.val.scale).to_int()
              let py = ((cy + 18.0) * ctx.state.val.scale).to_int()
              ignore(desktop_ime_set_caret(hwnd, px, py))
            }
          }
        } else if ctx.state.val.input_focused {
          let ir = ctx.layout.val.input_rect
          let irows = desktop_input_rows(ctx)
          let (ci, ccol) = desktop_input_caret_loc(irows, ctx.state.val.input_caret)
          let cline = irows[ci].0
          let att_row_h = if ctx.state.val.attachments.length() > 0 { 30.0 } else { 0.0 }
          let vis_row = (ci - ctx.state.val.input_view_row).clamp(min=0, max=5)
          let cx = ir.left() + 12.0 + desktop_line_prefix_width(cline, ccol, FONT_SIZE, ctx.state.val.input.length() <= 4000)
          let cy_phys = ir.top() + 36.0 + att_row_h + vis_row.to_double() * LINE_HEIGHT
          match @primitives.Rect::new(cx, cy_phys + 2.0, 2.0, LINE_HEIGHT) {
            Ok(caret) => ignore(ctx.host.set_text_composition_caret(ctx.window, caret))
            Err(_) => ()
          }
          let hwnd = g_desktop_hwnd.val
          if hwnd != 0L {
            // IMM 需要物理像素客户区坐标
            let px = (cx * ctx.state.val.scale).to_int()
            let py = ((cy_phys + 18.0) * ctx.state.val.scale).to_int()
            let rc = desktop_ime_set_caret(hwnd, px, py)
            if !ctx.ime_logged.val {
              ctx.ime_logged.val = true
              @mooncoder.log_debug("ime_set_caret 首次返回 \{rc}（1=成功, hwnd=\{hwnd}, pt=\{px},\{py}）")
            }
          }
        }
      }
      Err(_) => ctx.done.val = true
    }
    // present 失败会设置未来的重试时间；此时保留 dirty，到点再重试。
    if @mooncoder.js_now_ms() >= ctx.present_retry_at.val {
      ctx.dirty.val = false
    }
  }
}
