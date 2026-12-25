// 指针与事件处理：滚动钳制、命中测试、鼠标处理与键盘事件分发（从 main.mbt 拆出）。
///|
/// Scroll offset clamped against the cached wrap results.
fn desktop_clamp_scroll(ctx : DesktopCtx) -> Unit {
  let state = ctx.state.val
  let side = if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }
  let wsp = desktop_workspace_layout_width(ctx)
  let text_w = desktop_layout_text_width(state.width, side, wsp)
  let total = desktop_total_lines(ctx, state, text_w)
  let input_w = desktop_input_box_width(state, side, wsp)
  let queue_h = desktop_queue_height(desktop_queue_active(ctx).length())
  let queue_gap = if queue_h > 0.0 { 8.0 } else { 0.0 }
  let visible = ((state.height - STATUS_H - desktop_input_height(state, input_w) -
    queue_h - queue_gap - 46.0 - TOOLBAR_H - WELCOME_H) / LINE_HEIGHT)
    .to_int()
    .clamp(min=1, max=10000)
  let max_scroll = if total > visible { total - visible } else { 0 }
  // 新消息/流式增长使总行数增加时：scroll > 0（正在回看历史）则同步增加
  // 回看偏移，保持视口里的旧内容不动；scroll == 0（滚动条在底部）继续贴底跟随。
  // prev_total <= 0 表示刚切换会话/尚未建过帧，不做跨会话补偿。
  let prev_total = ctx.scroll_total_cache.val
  let adjusted = if state.scroll > 0 && prev_total > 0 && total > prev_total {
    state.scroll + (total - prev_total)
  } else {
    state.scroll
  }
  ctx.scroll_total_cache.val = total
  ctx.state.val = { ..state, scroll: adjusted.clamp(min=0, max=max_scroll) }
}

///|
/// Hit-test transcript text lines: return (message index, code-unit offset).
fn desktop_msg_hit_test(
  ctx : DesktopCtx,
  p : @primitives.Point,
) -> (Int, Int)? {
  let l = ctx.layout.val
  for _, (mi, start, end, r) in l.msg_line_rects {
    if p.y() >= r.top() && p.y() < r.top() + r.size().height() {
      if mi < 0 || mi >= ctx.state.val.msgs.length() {
        return None
      }
      let msg = ctx.state.val.msgs[mi]
      let text = msg.text
      let line_txt = @mooncoder.js_substr(text, start, (end - start).clamp(min=0, max=1000000))
      let size = if msg.role == "sys" { SMALL_SIZE } else { FONT_SIZE }
      let at = desktop_index_at_x(line_txt, p.x() - r.left(), size)
      return Some((mi, (start + at).clamp(min=start, max=end)))
    }
  }
  None
}

///|
/// Like `desktop_msg_hit_test`, but clamps to the nearest visible line when the
/// pointer is above/below the transcript (used while dragging a selection).
fn desktop_msg_hit_clamped(
  ctx : DesktopCtx,
  p : @primitives.Point,
) -> (Int, Int)? {
  match desktop_msg_hit_test(ctx, p) {
    Some(hit) => Some(hit)
    None => {
      let rects = ctx.layout.val.msg_line_rects
      if rects.length() == 0 {
        return None
      }
      let mut top_i = 0
      let mut bot_i = 0
      let mut top_y = rects[0].3.top()
      let mut bot_y = rects[0].3.top() + rects[0].3.size().height()
      for i, (_mi, _s, _e, r) in rects {
        if r.top() < top_y {
          top_y = r.top()
          top_i = i
        }
        if r.top() + r.size().height() > bot_y {
          bot_y = r.top() + r.size().height()
          bot_i = i
        }
      }
      if p.y() < top_y {
        let (mi, start, _e, _r) = rects[top_i]
        Some((mi, start))
      } else if p.y() >= bot_y {
        let (mi, _s, e, _r) = rects[bot_i]
        Some((mi, e))
      } else {
        None
      }
    }
  }
}

///|
/// Hit-test the main input box and return the nearest caret offset.
fn desktop_input_hit_test(ctx : DesktopCtx, p : @primitives.Point) -> Int {
  let state = ctx.state.val
  let l = ctx.layout.val
  let rects = l.input_line_rects
  if rects.length() == 0 {
    return state.input.length()
  }
  let mut chosen = -1
  for i, (_start, _txt, r) in rects {
    if p.y() >= r.top() && p.y() < r.top() + r.size().height() {
      chosen = i
    }
  }
  if chosen < 0 {
    let top = rects[0].2.top()
    let idx = ((p.y() - top) / LINE_HEIGHT).to_int()
    chosen = idx.clamp(min=0, max=rects.length() - 1)
  }
  let (start, line_txt, r) = rects[chosen]
  let at = desktop_index_at_x(line_txt, p.x() - r.left(), FONT_SIZE)
  start + at.clamp(min=0, max=line_txt.length())
}

///|
/// Mouse hit-testing + scrollbar drag.
fn desktop_handle_pointer(
  ctx : DesktopCtx,
  kind : Int, // 7 move, 8 down, 9 up
  position : @primitives.Point,
  pressed : Bool, // primary button down for this event
  ctrl~ : Bool = false, // Ctrl 按下（工作区文件：插入路径而非打开）
) -> Unit {
  let l = ctx.layout.val
  let state = ctx.state.val
  ctx.hover_pos.val = (position, true)
  let mut menu_hover = false
  for _, (_, r) in l.menu_rects {
    if pt_in(r, position) {
      menu_hover = true
    }
  }
  ctx.hover.val = pt_in(l.input_rect, position) ||
    pt_in(l.send_rect, position) ||
    pt_in(l.track_rect, position) ||
    pt_in(l.tb_sessions_rect, position) ||
    pt_in(l.tb_workspace_rect, position) ||
    pt_in(l.tb_settings_rect, position) ||
    pt_in(l.sidebar_search_rect, position) ||
    pt_in(l.sidebar_refresh_rect, position) ||
    pt_in(l.sidebar_track_rect, position) ||
    pt_in(l.queue_rect, position) ||
    pt_in(l.workspace_root_rect, position) ||
    pt_in(l.att_rect, position) ||
    pt_in(l.inp_ws_rect, position) ||
    pt_in(l.inp_model_rect, position) ||
    menu_hover ||
    (ctx.sidebar_open.val && pt_in(l.sidebar_rect, position)) ||
    ctx.dropdown_open.val ||
    ctx.panel_open.val != 0 ||
    ctx.settings_open.val
  // scrollbar dragging: movement while the button is held inside a drag
  if kind == 7 {
    // 工作区左边界拖动调宽：工作区宽度 = 窗口右边缘 - 指针 x，再按上下限收敛。
    if ctx.workspace_resize_drag.val {
      let next_w = desktop_workspace_width_resolve(
        state.width,
        ctx.sidebar_open.val,
        state.width - position.x(),
      )
      if next_w != ctx.workspace_w.val {
        ctx.workspace_w.val = next_w
        desktop_workspace_rewrap_active(ctx)
        desktop_clamp_scroll(ctx)
        ctx.dirty.val = true
      }
      ctx.cursor_kind.val = -1
      desktop_update_cursor(ctx)
      return
    }
    // 输入框滚动条拖拽：指针移动时按 grab 偏移换算视口首行
    if ctx.input_scroll_grab.val is Some(grab) {
      let total = desktop_input_row_count(ctx)
      let visible = 6
      let max_view = if total > visible { total - visible } else { 0 }
      let track_top = l.input_track_rect.top()
      let track_h = l.input_track_rect.size().height()
      let thumb_h = (track_h * visible.to_double() / total.to_double()).clamp(
        min=16.0,
        max=track_h,
      )
      if max_view > 0 && track_h > thumb_h {
        let ratio = ((position.y() - track_top - grab) / (track_h - thumb_h)).clamp(
          min=0.0,
          max=1.0,
        )
        let target = (ratio * max_view.to_double()).to_int()
        if target != ctx.state.val.input_view_row {
          ctx.state.val = {
            ..ctx.state.val,
            input_view_row: target,
            input_view_manual: true,
            input_manual_caret: ctx.state.val.input_caret,
          }
          ctx.dirty.val = true
        }
      }
      desktop_update_cursor(ctx)
      return
    }
    if ctx.settings_drag.val {
      // 设置字段拖选：按位置更新 caret（anchor 保持），高亮随之可见
      let sd = ctx.settings.val
      let l = ctx.layout.val
      for _, (fidx, r) in l.settings_field_rects {
        if fidx == sd.field && position.y() >= r.top() && position.y() <= r.top() + r.size().height() + 8.0 {
          let text = desktop_settings_field_value(sd, fidx)
          let caret = desktop_measured_index_at_x(text, position.x() - (r.left() + 10.0), SMALL_SIZE)
          ctx.settings.val = { ..sd, field_caret: caret }
          ctx.dirty.val = true
          return
        }
      }
    }
    if ctx.tasks_drag.val {
      // 任务字段拖选：按位置更新 caret（anchor 保持）
      if ctx.tasks_draft.val is Some(d) && d.field >= 0 {
        let l = ctx.layout.val
        for _, (fidx, r) in l.tasks_field_rects {
          if fidx == d.field && position.y() >= r.top() - 4.0 &&
            position.y() <= r.top() + r.size().height() + 4.0 {
            let text = desktop_tasks_field_value(d, fidx)
            let caret = desktop_tasks_caret_at(text, r, position)
            ctx.tasks_draft.val = Some({ ..d, field_caret: caret })
            ctx.dirty.val = true
            return
          }
        }
      }
    }
    if ctx.input_drag.val {
      let caret = desktop_input_hit_test(ctx, position)
      ctx.state.val = { ..ctx.state.val, input_caret: caret }
      ctx.dirty.val = true
      return
    }
    if ctx.msg_drag.val {
      match desktop_msg_hit_clamped(ctx, position) {
        Some((mi, off)) =>
          ctx.state.val = { ..ctx.state.val, sel_msg_b: mi, sel_off_b: off }
        None => ()
      }
      ctx.dirty.val = true
      return
    }
    // 侧栏会话列表滚动条拖拽：thumb 顶部对齐（0 = 列表顶部）
    if ctx.sidebar_scroll_drag.val is Some(grab) {
      let track_h = l.sidebar_track_rect.size().height()
      let thumb_h = l.sidebar_thumb_rect.size().height()
      if track_h > thumb_h && l.sidebar_scrollable > 0 {
        let ty = position.y() - grab
        let ratio = ((ty - l.sidebar_track_rect.top()) / (track_h - thumb_h))
          .clamp(min=0.0, max=1.0)
        let target = (ratio * l.sidebar_scrollable.to_double()).to_int()
        if target != ctx.sidebar_scroll.val {
          ctx.sidebar_scroll.val = target
          ctx.dirty.val = true
        }
      }
      desktop_update_cursor(ctx)
      return
    }
    match ctx.scroll_drag.val {
      Some(grab) => {
        let track_h = l.track_rect.size().height()
        let thumb_h = l.thumb_rect.size().height()
        if track_h > thumb_h && l.scrollable > 0 {
          let ty = position.y() - grab
          // thumb 底部=最新：thumb 越靠上 → scroll 越大
          let ratio = (1.0 - (ty - l.track_rect.top()) / (track_h - thumb_h)).clamp(min=0.0, max=1.0)
          let target = (ratio * l.scrollable.to_double()).to_int()
          if target != state.scroll {
            ctx.state.val = { ..state, scroll: target }
            ctx.dirty.val = true
          }
        }
        return
      }
      None => ()
    }
  }
  if kind == 8 && pressed {
    // 点击 gpui 界面（标签栏 / 聊天区 / 输入框等）时把键盘焦点从内嵌 WebView2
    // 子窗口收回主窗口，否则输入事件仍会落到网页里。
    desktop_webview_focus_parent()
    // 点击浏览器地址栏之外的任何位置都让地址栏失焦（命中地址栏时下方会重新聚焦）。
    if ctx.browser.val.focused &&
      !(ctx.workspace_open.val &&
        ctx.workspace_tab.val == "browser" &&
        pt_in(l.browser_url_rect, position)) {
      ctx.browser.val.focused = false
      ctx.dirty.val = true
    }
    // -1. dangerous-operation confirm overlay swallows all clicks
    if ctx.pending_confirm.val is Some(req) {
      if pt_in(l.confirm_allow_rect, position) {
        req.decision.val = 1
      } else if pt_in(l.confirm_always_rect, position) {
        req.decision.val = 2
      } else if pt_in(l.confirm_deny_rect, position) {
        req.decision.val = 3
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // -0.6 输入框滚动条：thumb 拖拽 / 轨道点击（内容超封顶时）
    // 轨道只有 4px 宽，命中区向左右各放宽 6px，方便鼠标抓住拖动。
    let inp_track_hit = desktop_rect(
      l.input_track_rect.left() - 6.0,
      l.input_track_rect.top(),
      l.input_track_rect.size().width() + 12.0,
      l.input_track_rect.size().height(),
    )
    let inp_thumb_hit = desktop_rect(
      inp_track_hit.left(),
      l.input_thumb_rect.top() - 2.0,
      inp_track_hit.size().width(),
      (l.input_thumb_rect.size().height() + 4.0).clamp(min=1.0, max=100000.0),
    )
    let inp_scroll_active = l.input_track_rect.size().height() > 0.0 &&
      !ctx.settings_open.val &&
      !ctx.help_open.val &&
      !ctx.exit_confirm_open.val &&
      ctx.delete_gen_pending.val < 0
    if inp_scroll_active && pt_in(inp_thumb_hit, position) {
      // 抓住 thumb：记录 grab 偏移（指针相对 thumb 顶部的行比例）
      let track_h = l.input_track_rect.size().height()
      let total = desktop_input_row_count(ctx)
      let visible = 6
      let thumb_h = desktop_clamp(
        track_h * visible.to_double() / total.to_double(),
        16.0,
        track_h,
      )
      let grab_ratio = ((position.y() - l.input_thumb_rect.top()) / thumb_h).clamp(min=0.0, max=1.0)
      ctx.input_scroll_grab.val = Some(grab_ratio)
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if inp_scroll_active && pt_in(inp_track_hit, position) {
      // 轨道点击：视口跳到点击位置
      let track_top = l.input_track_rect.top()
      let track_h = l.input_track_rect.size().height()
      let total = desktop_input_row_count(ctx)
      let visible = 6
      let max_view = if total > visible { total - visible } else { 0 }
      let ratio = ((position.y() - track_top) / track_h).clamp(min=0.0, max=1.0)
      ctx.state.val = {
        ..ctx.state.val,
        input_view_row: (ratio * max_view.to_double()).to_int(),
        input_view_manual: true,
        input_manual_caret: ctx.state.val.input_caret,
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // -0.55 删除生成中会话确认对话框（模态）
    if ctx.delete_gen_pending.val >= 0 {
      if pt_in(l.delgen_stop_rect, position) {
        desktop_confirm_delete_generating(ctx)
      } else if pt_in(l.delgen_cancel_rect, position) {
        ctx.delete_gen_pending.val = -1
        ctx.dirty.val = true
      }
      desktop_update_cursor(ctx)
      return
    }
    // -0.5 settings dialog is modal
    if ctx.settings_open.val {
      desktop_handle_settings_click(ctx, position)
      desktop_update_cursor(ctx)
      return
    }
    // -0.6 help modal is modal（点关闭或面板外关闭）
    if ctx.help_open.val {
      if pt_in(l.help_close_rect, position) || !pt_in(l.help_panel_rect, position) {
        desktop_close_help(ctx)
      }
      desktop_update_cursor(ctx)
      return
    }
    // -0.55 自动化任务弹窗（模态：点面板外关闭）
    if ctx.tasks_open.val {
      desktop_tasks_click(ctx, position)
      desktop_update_cursor(ctx)
      return
    }
    // -1. exit confirmation overlay (modal)
    if ctx.exit_confirm_open.val {
      if pt_in(l.exit_stop_rect, position) {
        ctx.exit_confirm_open.val = false
        ctx.done.val = true
        ctx.dirty.val = true
      } else if pt_in(l.exit_cancel_rect, position) {
        ctx.exit_confirm_open.val = false
        ctx.dirty.val = true
      }
      // 点击面板外不关闭（模态）
      desktop_update_cursor(ctx)
      return
    }
    // 工作区左边界：按下开始左右拖动调节宽度
    if ctx.workspace_open.val && pt_in(l.workspace_resize_rect, position) {
      ctx.workspace_resize_drag.val = true
      ctx.cursor_kind.val = -1
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 0. menu bar items（仅 设置 / 帮助 两项）
    let mut menu_hit = false
    for _, (mi, r) in l.menu_rects {
      if !menu_hit && pt_in(r, position) {
        match mi {
          0 => desktop_open_help(ctx)
          1 => desktop_open_settings(ctx)
          _ => ()
        }
        menu_hit = true
      }
    }
    if menu_hit {
      ctx.dropdown_open.val = false
      ctx.panel_open.val = 0
      ctx.model_query.val = ""
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 0. input-row panels: item clicks, then click-away close
    if ctx.panel_open.val == 1 {
      let mut consumed = false
      for _, (i, r) in l.ws_panel_items {
        if !consumed && pt_in(r, position) {
          let dirs = ctx.workspace_dirs.val
          if i >= 0 && i < dirs.length() {
            desktop_switch_workdir(ctx, dirs[i])
          } else if i == dirs.length() {
            // 选择其他目录…（系统目录选择框，可跳出当前目录树）
            ctx.panel_open.val = 0
            ctx.dirty.val = true
            desktop_pick_workspace(ctx)
          }
          ctx.panel_open.val = 0
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.ws_panel_rect, position) && !pt_in(l.inp_ws_rect, position) {
        ctx.panel_open.val = 0
        ctx.dirty.val = true
      }
    } else if ctx.panel_open.val == 2 {
      let mut consumed = false
      for _, (i, r) in l.model_panel_items {
        if !consumed && pt_in(r, position) {
          let models = ctx.ui.val.models
          if i >= 0 && i < models.length() {
            desktop_select_model(ctx, desktop_model_display(models[i]))
          }
          ctx.panel_open.val = 0
          ctx.model_query.val = ""
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      if pt_in(l.model_manage_rect, position) {
        ctx.panel_open.val = 0
        ctx.model_query.val = ""
        desktop_open_settings_at(ctx, 1)
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.model_panel_rect, position) && !pt_in(l.inp_model_rect, position) {
        ctx.panel_open.val = 0
        ctx.model_query.val = ""
        ctx.dirty.val = true
      }
    } else if ctx.panel_open.val == 3 {
      let mut consumed = false
      for _, (i, r) in l.perm_panel_items {
        if !consumed && pt_in(r, position) {
          let mode = if i == 1 { "full" } else { "workspace" }
          ctx.ui.val = { ..ctx.ui.val, permission_mode: mode }
          desktop_save_ui(ctx.exe_dir, ctx.ui.val)
          @mooncoder.log_append("permission mode -> \{mode}")
          ctx.panel_open.val = 0
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.perm_panel_rect, position) && !pt_in(l.inp_perm_rect, position) {
        ctx.panel_open.val = 0
        ctx.dirty.val = true
      }
    }
    // 1. 顶栏模型 chip 已移除（模型管理走设置对话框 / 输入区「模型▾」/ /model）
    // 2. dropdown items / outside click closes it
    if ctx.dropdown_open.val {
      let mut consumed = false
      for _, (i, r) in l.dropdown_items {
        if !consumed && pt_in(r, position) {
          let models = ctx.ui.val.models
          if i >= 0 && i < models.length() {
            desktop_select_model(ctx, desktop_model_display(models[i]))
          }
          ctx.dropdown_open.val = false
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      if pt_in(l.model_manage_rect, position) {
        ctx.dropdown_open.val = false
        desktop_open_settings_at(ctx, 1)
        desktop_update_cursor(ctx)
        return
      }
      if !pt_in(l.panel_rect, position) {
        ctx.dropdown_open.val = false
        ctx.dirty.val = true
      }
    }
    // 3. toolbar buttons: 新建会话 / 会话 ▾ / 工作区
    if pt_in(l.tb_sessions_rect, position) {
      ctx.sidebar_open.val = !ctx.sidebar_open.val
      desktop_workspace_rewrap_active(ctx)
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tb_workspace_rect, position) {
      let opening = !ctx.workspace_open.val
      ctx.workspace_open.val = opening
      if opening {
        desktop_refresh_workspace(ctx)
      } else {
        ctx.browser.val.focused = false
      }
      desktop_workspace_rewrap_active(ctx)
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.tb_settings_rect, position) {
      desktop_open_settings(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if ctx.sidebar_open.val {
      // 「更多」弹出项优先（弹窗在菜单项上层）
      if ctx.more_menu_open.val {
        let mut picked = false
        for _, (ii, r) in l.sidebar_more_rects {
          if !picked && pt_in(r, position) {
            picked = true
            ctx.more_menu_open.val = false
            if ii == 0 {
              desktop_open_plugins_dir(ctx)
            } else {
              desktop_create_plugin_session(ctx)
            }
            desktop_update_cursor(ctx)
            return
          }
        }
        if !picked {
          // 点弹窗外：仅收起弹窗
          ctx.more_menu_open.val = false
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
      }
      for _, (kind, r) in l.sidebar_menu_rects {
        if pt_in(r, position) {
          if kind == 2 {
            ctx.more_menu_open.val = !ctx.more_menu_open.val
            ctx.dirty.val = true
          } else {
            ctx.more_menu_open.val = false
            desktop_sidebar_menu(ctx, kind)
          }
          desktop_update_cursor(ctx)
          return
        }
      }
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_new_rect, position) {
      desktop_new_session(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_search_icon_rect, position) {
      // 点击搜索图标：展开并聚焦；再次点击收起并清空搜索词。
      if desktop_sidebar_search_visible(state) {
        ctx.state.val = {
          ..ctx.state.val,
          sidebar_search_focus: false,
          sidebar_query: "",
          input_focused: false,
        }
        ctx.sidebar_scroll.val = 0
      } else {
        ctx.state.val = { ..ctx.state.val, sidebar_search_focus: true, input_focused: false }
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_new_ws_rect, position) {
      desktop_new_workspace(ctx)
      desktop_update_cursor(ctx)
      return
    }
    for _, (workdir, r) in l.sidebar_ws_new_rects {
      if pt_in(r, position) {
        desktop_new_session_in_workdir(ctx, workdir)
        desktop_update_cursor(ctx)
        return
      }
    }
    for _, (key, r) in l.sidebar_ws_toggle_rects {
      if pt_in(r, position) {
        let cur = match ctx.workspace_collapsed.val.get(key) {
          Some(v) => v
          None => false
        }
        ctx.workspace_collapsed.val.set(key, !cur)
        // 执行者小组折叠不重置侧栏滚动位置，避免列表跳回顶部。
        if !key.has_prefix("#exec:") {
          ctx.sidebar_scroll.val = 0
        }
        ctx.dirty.val = true
        desktop_update_cursor(ctx)
        return
      }
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_refresh_rect, position) {
      desktop_reload_sessions(ctx)
      desktop_update_cursor(ctx)
      return
    }
    // 侧栏滚动条：命中区左右各放宽 6px；thumb 内按下=拖拽，轨道=跳转
    let sb_track_hit = desktop_rect(
      l.sidebar_track_rect.left() - 6.0,
      l.sidebar_track_rect.top(),
      l.sidebar_track_rect.size().width() + 12.0,
      l.sidebar_track_rect.size().height(),
    )
    if ctx.sidebar_open.val && l.sidebar_scrollable > 0 &&
      l.sidebar_track_rect.size().height() > 0.0 &&
      pt_in(sb_track_hit, position) {
      let track_top = l.sidebar_track_rect.top()
      let track_h = l.sidebar_track_rect.size().height()
      let thumb_h = l.sidebar_thumb_rect.size().height()
      if track_h > thumb_h {
        let grab = if pt_in(l.sidebar_thumb_rect, position) {
          position.y() - l.sidebar_thumb_rect.top()
        } else {
          let half = thumb_h * 0.5
          let ty = (position.y() - half).clamp(
            min=track_top,
            max=track_top + track_h - thumb_h,
          )
          let ratio = ((ty - track_top) / (track_h - thumb_h)).clamp(
            min=0.0,
            max=1.0,
          )
          ctx.sidebar_scroll.val = (ratio * l.sidebar_scrollable.to_double()).to_int()
          half
        }
        ctx.sidebar_scroll_drag.val = Some(grab)
        ctx.dirty.val = true
        desktop_update_cursor(ctx)
        return
      }
    }
    if ctx.sidebar_open.val && pt_in(l.sidebar_search_rect, position) {
      ctx.state.val = {
        ..ctx.state.val,
        sidebar_search_focus: true,
        input_focused: false,
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val {
      // 顶部标签页：浏览器 / 已打开的文件预览 / 文件列表
      // 先判预览标签的 ✕ 关闭按钮（命中区在标签矩形内部，需优先于标签切换）。
      let mut close_consumed = false
      for _, (key, r) in l.workspace_tab_close_rects {
        if !close_consumed && pt_in(r, position) {
          desktop_workspace_close_tab(ctx, key)
          close_consumed = true
        }
      }
      if close_consumed {
        desktop_update_cursor(ctx)
        return
      }
      let mut tab_consumed = false
      for _, (key, r) in l.workspace_tab_rects {
        if !tab_consumed && pt_in(r, position) {
          desktop_workspace_select_tab(ctx, key)
          tab_consumed = true
        }
      }
      if tab_consumed {
        desktop_update_cursor(ctx)
        return
      }
      if ctx.workspace_tab.val == "browser" {
        if pt_in(l.browser_back_rect, position) {
          desktop_browser_back(ctx)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
        if pt_in(l.browser_forward_rect, position) {
          desktop_browser_forward(ctx)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
        if pt_in(l.browser_reload_rect, position) {
          desktop_browser_reload(ctx)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
        if pt_in(l.browser_url_rect, position) {
          desktop_browser_focus_at(ctx, position)
          desktop_update_cursor(ctx)
          return
        }
      }
    }
    if ctx.workspace_open.val && pt_in(l.workspace_pick_rect, position) {
      desktop_pick_workspace(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val && pt_in(l.workspace_refresh_rect, position) {
      desktop_refresh_workspace(ctx)
      desktop_sys_msg(ctx, "工作区已刷新。")
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val && pt_in(l.workspace_root_rect, position) {
      desktop_browse_workspace(ctx, ctx.workspace_path.val)
      desktop_repaint(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val && pt_in(l.workspace_back_rect, position) {
      let parent = desktop_parent_dir(ctx.workspace_browse_path.val)
      if parent != "" {
        desktop_browse_workspace(ctx, parent)
        desktop_repaint(ctx)
      }
      desktop_update_cursor(ctx)
      return
    }
    if ctx.workspace_open.val {
      for _, (f, r) in l.workspace_file_rects {
        if pt_in(r, position) {
          let browse = ctx.workspace_browse_path.val
          let full = desktop_join_path(browse, f)
          if ctrl {
            // Ctrl+点击：沿用旧行为，把路径插入输入框
            let st = ctx.state.val
            let added = (if st.input == "" { "" } else { " " }) + full
            ctx.state.val = {
              ..st,
              input: st.input + added,
              input_caret: st.input.length() + added.length(),
              input_anchor: st.input.length() + added.length(),
              input_focused: true,
            }
          } else if @mooncoder.js_is_dir(full) {
            // 文件夹：只改变面板浏览路径，不改变代理工作目录
            desktop_browse_workspace(ctx, full)
          } else {
            // 文件：在右侧面板内打开预览标签页
            desktop_open_preview(ctx, full)
          }
          desktop_repaint(ctx)
          desktop_update_cursor(ctx)
          return
        }
      }
    }
    // 3d. input-row tool buttons: 附件 / 工作区▾ / 模型▾ (mutually exclusive)
    if pt_in(l.att_rect, position) {
      desktop_attach_file(ctx)
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.inp_ws_rect, position) {
      if ctx.panel_open.val == 1 {
        ctx.panel_open.val = 0
      } else {
        ctx.panel_open.val = 1
        ctx.model_query.val = ""
        ctx.dropdown_open.val = false
        desktop_refresh_ws_dirs(ctx)
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.inp_model_rect, position) {
      if ctx.panel_open.val == 2 {
        ctx.panel_open.val = 0
      } else {
        ctx.panel_open.val = 2
        ctx.model_query.val = ""
        ctx.dropdown_open.val = false
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    if pt_in(l.inp_perm_rect, position) {
      if ctx.panel_open.val == 3 {
        ctx.panel_open.val = 0
      } else {
        ctx.panel_open.val = 3
        ctx.model_query.val = ""
        ctx.dropdown_open.val = false
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 3c. transcript fold headers: reasoning 思考过程 / 工具调用
    // 3d. 空状态快捷键胶囊：设置 / 新建 / 复制
    if ctx.state.val.msgs.length() == 0 && l.welcome_actions.length() > 0 {
      let mut wa_consumed = false
      for _, (ai, r) in l.welcome_actions {
        if !wa_consumed && pt_in(r, position) {
          match ai {
            0 => desktop_open_settings(ctx)
            1 => desktop_new_session(ctx)
            2 => desktop_copy_last_ai(ctx)
            _ => ()
          }
          wa_consumed = true
        }
      }
      if wa_consumed {
        desktop_update_cursor(ctx)
        return
      }
    }
    // 3e. 空状态快捷提示胶囊：点击填入示例提示词
    if ctx.state.val.msgs.length() == 0 && l.quick_prompts.length() > 0 {
      let mut qp_consumed = false
      for _, (prompt, r) in l.quick_prompts {
        if !qp_consumed && pt_in(r, position) {
          ctx.state.val = {
            ..ctx.state.val,
            input: prompt,
            input_focused: true,
            input_caret: prompt.length(),
            input_anchor: prompt.length(),
          }
          ctx.dirty.val = true
          qp_consumed = true
        }
      }
      if qp_consumed {
        desktop_update_cursor(ctx)
        return
      }
    }
    let mut fold_consumed = false
    // 单条工具执行结果折叠头（在整组工具区内部，必须先于整组头判断）
    for _, (mi, ei, r) in l.tool_entry_headers {
      if !fold_consumed && pt_in(r, position) {
        let msgs = ctx.state.val.msgs
        if mi >= 0 && mi < msgs.length() {
          let m = msgs[mi]
          let cur = desktop_tool_entry_expanded(m, ei)
          m.tool_open.set(ei, !cur)
          ctx.dirty.val = true
        }
        fold_consumed = true
      }
    }
    for _, (mi, r) in l.reasoning_headers {
      if !fold_consumed && pt_in(r, position) {
        let m = ctx.state.val.msgs[mi]
        m.show_reasoning = !m.show_reasoning
        ctx.dirty.val = true
        fold_consumed = true
      }
    }
    for _, (mi, r) in l.tool_headers {
      if !fold_consumed && pt_in(r, position) {
        let m = ctx.state.val.msgs[mi]
        m.show_tools = !m.show_tools
        ctx.dirty.val = true
        fold_consumed = true
      }
    }
    for _, (mi, di, r) in l.diff_headers {
      if !fold_consumed && pt_in(r, position) {
        let msgs = ctx.state.val.msgs
        if mi >= 0 && mi < msgs.length() && di >= 0 && di < msgs[mi].diffs.length() {
          let d = msgs[mi].diffs[di]
          msgs[mi].diffs[di] = FileDiff::{
            path: d.path,
            abs_path: d.abs_path,
            tool: d.tool,
            additions: d.additions,
            deletions: d.deletions,
            expanded: !d.expanded,
            lines: d.lines,
          }
          ctx.dirty.val = true
        }
        fold_consumed = true
      }
    }
    if fold_consumed {
      desktop_update_cursor(ctx)
      return
    }
    // 3c. transcript text selection: click a content line to place the caret,
    //     then drag to select. Clicking blank transcript clears the selection.
    if pt_in(l.msgs_rect, position) {
      match desktop_msg_hit_test(ctx, position) {
        Some((mi, off)) =>
          ctx.state.val = {
            ..ctx.state.val,
            sel_msg_a: mi,
            sel_off_a: off,
            sel_msg_b: mi,
            sel_off_b: off,
            input_focused: false,
          }
        None => ctx.state.val = { ..ctx.state.val, sel_msg_a: -1, sel_msg_b: -1 }
      }
      ctx.msg_drag.val = true
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 3a-0. 附件 chip ✕ 移除
    for _, (ai, r) in l.att_remove_rects {
      if pt_in(r, position) {
        desktop_remove_attachment(ctx, ai)
        desktop_update_cursor(ctx)
        return
      }
    }
    // 3a-1. 排队消息卡片：✎ 编辑 / ➤ 立即发送 / ✕ 移除（只作用于当前会话）
    if ctx.state.val.active_session >= 0 &&
      ctx.state.val.active_session < ctx.state.val.sessions.length() &&
      (l.queue_edit_rects.length() > 0 ||
        l.queue_send_rects.length() > 0 ||
        l.queue_remove_rects.length() > 0) {
      let qsid = ctx.state.val.sessions[ctx.state.val.active_session].id
      for _, (qi, r) in l.queue_edit_rects {
        if pt_in(r, position) {
          desktop_queue_edit(ctx, qsid, qi)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
      }
      for _, (qi, r) in l.queue_send_rects {
        if pt_in(r, position) {
          desktop_queue_send_now(ctx, qsid, qi)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
      }
      for _, (qi, r) in l.queue_remove_rects {
        if pt_in(r, position) {
          desktop_queue_remove(ctx, qsid, qi)
          ctx.dirty.val = true
          desktop_update_cursor(ctx)
          return
        }
      }
    }
    // 队列区域的空白点击不穿透到文稿 / 输入框
    if pt_in(l.queue_rect, position) {
      desktop_update_cursor(ctx)
      return
    }
    // 3b. sidebar session items (✕ delete zones checked first)
    if ctx.sidebar_open.val {
      let mut consumed = false
      for _, (i, r) in l.sidebar_del_rects {
        if !consumed && pt_in(r, position) {
          desktop_delete_session(ctx, i)
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      // 折叠/展开子会话：优先于条目选择
      for _, (pid, r) in l.sidebar_toggle_rects {
        if !consumed && pt_in(r, position) {
          let cur = desktop_sidebar_collapsed(ctx.sidebar_collapsed.val, pid)
          ctx.sidebar_collapsed.val.set(pid, !cur)
          ctx.dirty.val = true
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
      for _, (i, r) in l.sidebar_items {
        if !consumed && pt_in(r, position) {
          desktop_switch_session(ctx, i)
          consumed = true
        }
      }
      if consumed {
        desktop_update_cursor(ctx)
        return
      }
    }
    // 4. send button：空闲=发送；当前会话生成中=⏹ 停止
    if pt_in(l.send_rect, position) {
      if desktop_active_generating(state) {
        // 置停止标志，流式循环下个检查点安全退出（已收内容保留）
        if state.active_session >= 0 && state.active_session < state.sessions.length() {
          state.sessions[state.active_session].stop_requested = true
          ctx.state.val = { ..state }
          desktop_sys_msg(ctx, "已请求停止当前生成任务。")
        }
      } else if state.input != "" {
        desktop_submit(ctx)
      }
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 4. input box focuses the editor and places the caret
    if pt_in(l.input_rect, position) {
      let caret = desktop_input_hit_test(ctx, position)
      ctx.state.val = {
        ..ctx.state.val,
        input_focused: true,
        sidebar_search_focus: false,
        input_caret: caret,
        input_anchor: caret,
        sel_msg_a: -1,
        sel_msg_b: -1,
      }
      ctx.input_drag.val = true
      ctx.dirty.val = true
      desktop_update_cursor(ctx)
      return
    }
    // 5. scrollbar: jump + begin drag
    if pt_in(l.track_rect, position) && l.scrollable > 0 {
      let track_h = l.track_rect.size().height()
      let thumb_h = l.thumb_rect.size().height()
      let grab = if pt_in(l.thumb_rect, position) {
        position.y() - l.thumb_rect.top()
      } else {
        let half = thumb_h * 0.5
        let ty = (position.y() - half).clamp(min=l.track_rect.top(), max=l.track_rect.top() + track_h - thumb_h)
        // thumb 底部=最新：点击轨道按反演映射换算 scroll
        let ratio = if track_h > thumb_h { 1.0 - (ty - l.track_rect.top()) / (track_h - thumb_h) } else { 0.0 }
        let target = (ratio * l.scrollable.to_double()).to_int()
        ctx.state.val = { ..ctx.state.val, scroll: target }
        half
      }
      ctx.scroll_drag.val = Some(grab)
      ctx.dirty.val = true
      ctx.cursor_kind.val = -1 // force cursor refresh
      desktop_update_cursor(ctx)
      return
    }
    // 6. clicking the transcript closes the dropdown (already handled) and
    //    unfocuses nothing; keep focus for typing.
  }
  if kind == 9 && ctx.scroll_drag.val != None {
    ctx.scroll_drag.val = None
    ctx.dirty.val = true
  }
  if kind == 9 {
    if ctx.workspace_resize_drag.val {
      ctx.workspace_resize_drag.val = false
      ctx.cursor_kind.val = -1
      ctx.dirty.val = true
    }
    if ctx.sidebar_scroll_drag.val is Some(_) {
      ctx.sidebar_scroll_drag.val = None
      ctx.dirty.val = true
    }
    if ctx.input_scroll_grab.val is Some(_) {
      ctx.input_scroll_grab.val = None
      ctx.dirty.val = true
    }
    if ctx.input_drag.val {
      ctx.input_drag.val = false
      ctx.dirty.val = true
    }
    if ctx.msg_drag.val {
      ctx.msg_drag.val = false
      ctx.dirty.val = true
    }
    if ctx.settings_drag.val {
      ctx.settings_drag.val = false
      ctx.dirty.val = true
    }
    if ctx.tasks_drag.val {
      ctx.tasks_drag.val = false
      ctx.dirty.val = true
    }
  }
  desktop_update_cursor(ctx)
}

///|
/// Process one batch of gpui events.
///
/// 先消费后台线程投递的集成事件（P1-5）：平台消息 / 流式增量都只在 UI 线程
/// 落地，避免与渲染线程并发改同一个 msgs 数组。事件不产生窗口事件时也要
/// 消费，所以这一句在 for 循环之前、且不依赖 events 是否为空。
fn desktop_handle_events(ctx : DesktopCtx, events : Array[@platform.Event]) -> Unit {
  desktop_apply_integration_events(ctx)
  for event in events {
    if event.window() == ctx.window {
      let kind = event.kind()
      match kind {
        @platform.Resized(width~, height~) => {
          if width > 0.0 && height > 0.0 && !width.is_nan() && !height.is_nan() {
            let (vw, vh) = desktop_view_size(width, height)
            @mooncoder.log_debug(
              "resize: 事件 \{width}x\{height} → 视口 \{vw}x\{vh}",
            )
            ctx.state.val = { ..ctx.state.val, width: vw, height: vh }
            // 窗口宽度变化会改变工作区可用宽度上限：按新宽度重排当前预览/浏览器正文。
            desktop_workspace_rewrap_active(ctx)
            // B: 拖动边框时 WM_SIZE 风暴 — 记录时间戳，present_if_dirty 节流
            ctx.resize_pending.val = true
            ctx.last_resize_ms.val = @mooncoder.js_now_ms()
            ctx.dirty.val = true
          }
        }
        @platform.ScaleChanged =>
          ctx.state.val = { ..ctx.state.val, scale: event.scale() }
        @platform.Input(@primitives.TextInput(text~)) =>
          if ctx.tasks_open.val && ctx.tasks_search_focus.val && text != "\r" {
            ctx.tasks_query.val = ctx.tasks_query.val + text
            ctx.tasks_scroll.val = 0
            ctx.dirty.val = true
          } else if ctx.tasks_open.val {
            desktop_tasks_field_append(ctx, text)
          } else if ctx.settings_open.val {
            desktop_settings_append(ctx, text)
          } else if desktop_browser_editing(ctx) {
            desktop_browser_append(ctx, text)
          } else if ctx.panel_open.val == 2 && text != "\r" {
            ctx.model_query.val = ctx.model_query.val + text
            ctx.dirty.val = true
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val && text != "\r" {
            ctx.state.val = {
              ..ctx.state.val,
              sidebar_query: ctx.state.val.sidebar_query + text,
            }
            ctx.sidebar_scroll.val = 0
            ctx.dirty.val = true
          } else if text != "\r" {
            if !ctx.state.val.input_focused {
              ctx.state.val = { ..ctx.state.val, input_focused: true, sidebar_search_focus: false }
            }
            desktop_input_insert(ctx, text)
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Backspace, ..),
        ) =>
          if ctx.tasks_open.val && ctx.tasks_search_focus.val {
            ctx.tasks_query.val = desktop_drop_last(ctx.tasks_query.val)
            ctx.dirty.val = true
          } else if ctx.tasks_open.val {
            desktop_tasks_field_backspace(ctx)
          } else if ctx.settings_open.val {
            desktop_settings_backspace(ctx)
          } else if desktop_browser_editing(ctx) {
            desktop_browser_backspace(ctx)
          } else if ctx.panel_open.val == 2 {
            ctx.model_query.val = desktop_drop_last(ctx.model_query.val)
            ctx.dirty.val = true
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
            ctx.state.val = {
              ..ctx.state.val,
              sidebar_query: desktop_drop_last(ctx.state.val.sidebar_query),
            }
            ctx.sidebar_scroll.val = 0
            ctx.dirty.val = true
          } else if ctx.state.val.input != "" || desktop_input_has_selection(ctx.state.val) {
            desktop_input_backspace(ctx)
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Delete, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_delete(ctx)
          } else if ctx.settings_open.val {
            desktop_settings_delete(ctx)
          } else if desktop_browser_editing(ctx) {
            desktop_browser_delete(ctx)
          } else if ctx.panel_open.val == 2 {
            ignore(ctx.model_query.val)
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_delete(ctx)
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.ArrowLeft, modifiers~, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_move(ctx, -1, modifiers.shift())
          } else if ctx.settings_open.val {
            desktop_settings_move(ctx, -1, modifiers.shift())
          } else if desktop_browser_editing(ctx) {
            desktop_browser_move(ctx, -1, modifiers.shift())
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_move(ctx, -1, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.ArrowRight, modifiers~, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_move(ctx, 1, modifiers.shift())
          } else if ctx.settings_open.val {
            desktop_settings_move(ctx, 1, modifiers.shift())
          } else if desktop_browser_editing(ctx) {
            desktop_browser_move(ctx, 1, modifiers.shift())
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_move(ctx, 1, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.ArrowUp, modifiers~, ..),
        ) =>
          if ctx.settings_open.val {
            ignore(modifiers)
          } else if desktop_browser_editing(ctx) {
            ignore(modifiers)
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_move_vertical(ctx, -1, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.ArrowDown, modifiers~, ..),
        ) =>
          if ctx.settings_open.val {
            ignore(modifiers)
          } else if desktop_browser_editing(ctx) {
            ignore(modifiers)
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_move_vertical(ctx, 1, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Home, modifiers~, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_home_end(ctx, false, modifiers.shift())
          } else if ctx.settings_open.val {
            desktop_settings_home_end(ctx, false, modifiers.shift())
          } else if desktop_browser_editing(ctx) {
            desktop_browser_home_end(ctx, false, modifiers.shift())
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_home_end(ctx, false, modifiers.shift())
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.End, modifiers~, ..),
        ) =>
          if ctx.tasks_open.val {
            desktop_tasks_field_home_end(ctx, true, modifiers.shift())
          } else if ctx.settings_open.val {
            desktop_settings_home_end(ctx, true, modifiers.shift())
          } else if desktop_browser_editing(ctx) {
            desktop_browser_home_end(ctx, true, modifiers.shift())
          } else if !ctx.state.val.sidebar_search_focus {
            desktop_input_home_end(ctx, true, modifiers.shift())
          }
        @platform.Input(@primitives.PointerMoved(position~)) =>
          desktop_handle_pointer(ctx, 7, position, false)
        @platform.Input(
          @primitives.PointerButtonPressed(
            position~,
            button=@primitives.Primary,
            modifiers~,
          ),
        ) => desktop_handle_pointer(ctx, 8, position, true, ctrl=modifiers.control())
        @platform.Input(
          @primitives.PointerButtonReleased(position~, button=@primitives.Primary, ..),
        ) => desktop_handle_pointer(ctx, 9, position, false)
        // 鼠标滚轮：Windows 后端 WM_MOUSEWHEEL 每格 delta.y = ±40，
        // 正值 = 滚轮前推（想回看旧消息）→ scroll 增大（回看偏移）。
        @platform.Input(@primitives.Scroll(position~, delta~, modifiers=_)) => {
          let notches = (delta.y() / 40.0).to_int()
          if ctx.tasks_open.val {
            let lt = ctx.layout.val
            if pt_in(lt.tasks_list_rect, position) {
              let item_h = 78.0
              let list_h = lt.tasks_list_rect.size().height().clamp(min=40.0, max=100000.0)
              let vis = ((list_h / item_h).to_int()).clamp(min=1, max=200)
              let max_s = (desktop_tasks_visible(ctx).length() - vis).clamp(min=0, max=10000)
              ctx.tasks_scroll.val = (ctx.tasks_scroll.val - notches).clamp(min=0, max=max_s)
              ctx.dirty.val = true
            }
          } else if ctx.settings_open.val {
            ignore(desktop_settings_wheel(ctx, notches))
          } else if ctx.workspace_open.val &&
            pt_in(ctx.layout.val.workspace_panel_rect, position) &&
            pt_in(ctx.layout.val.workspace_content_rect, position) {
            // 工作区内容区（浏览器正文 / 文件预览）滚动：前推滚轮 = 向上回看。
            let active = ctx.workspace_tab.val
            if active == "browser" {
              let b = ctx.browser.val
              let max_s = (b.rows.length() - 1).clamp(min=0, max=100000)
              let next = (b.scroll - notches * 3).clamp(min=0, max=max_s)
              if next != b.scroll {
                ctx.browser.val.scroll = next
                ctx.dirty.val = true
              }
            } else if active.has_prefix("file:") {
              let path = @mooncoder.js_substr(active, 5, active.length() - 5)
              let tabs = ctx.workspace_preview_tabs.val
              for i, t in tabs {
                if desktop_same_path(t.path, path) {
                  let tab = tabs[i]
                  let max_s = (tab.rows.length() - 1).clamp(min=0, max=100000)
                  let next = (tab.scroll - notches * 3).clamp(min=0, max=max_s)
                  if next != tab.scroll {
                    tab.scroll = next
                    tabs[i] = tab
                    ctx.dirty.val = true
                  }
                }
              }
            }
          } else if ctx.sidebar_open.val &&
            pt_in(ctx.layout.val.sidebar_list_rect, position) {
            // 侧栏会话列表滚动：前推滚轮 = 往上看更早的会话（偏移减小），
            // 与列表「顶部为起点」的坐标方向一致。
            let max_side = ctx.layout.val.sidebar_scrollable
            let next = (ctx.sidebar_scroll.val - notches * 48).clamp(
              min=0,
              max=max_side,
            )
            if next != ctx.sidebar_scroll.val {
              ctx.sidebar_scroll.val = next
              ctx.dirty.val = true
            }
          } else if position.y() > ctx.state.val.height - STATUS_H - desktop_input_height_of(ctx) - 8.0 &&
            position.x() >= MARGIN + (if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }) &&
            position.x() < ctx.state.val.width - MARGIN - desktop_workspace_layout_width(ctx) {
            // 输入视口滚动（悬停优先）：指针在输入框容器内即滚动输入文本视口，
            // 无论是否聚焦（Bug：旧条件要求聚焦，悬停未聚焦时滚轮无效）。
            // 前推 = 看更早的行；无溢出内容时此分支为空操作（不抢 transcript）。
            let total = desktop_input_row_count(ctx)
            let visible = 6
            let max_view = if total > visible { total - visible } else { 0 }
            let new_view = (ctx.state.val.input_view_row - notches).clamp(min=0, max=max_view)
            let old_view = ctx.state.val.input_view_row
            if new_view != old_view {
              ctx.state.val = {
                ..ctx.state.val,
                input_view_row: new_view,
                input_view_manual: true,
                input_manual_caret: ctx.state.val.input_caret,
              }
              ctx.dirty.val = true
            }
          } else if notches != 0 {
            let before = ctx.state.val.scroll
            ctx.state.val = {
              ..ctx.state.val,
              scroll: (ctx.state.val.scroll + notches).clamp(min=0, max=100000),
            }
            desktop_clamp_scroll(ctx)
            @mooncoder.log_debug("wheel notches=\{notches} scroll \{before} -> \{ctx.state.val.scroll}")
            ctx.dirty.val = true
          }
        }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.PageUp, ..),
        ) =>
          if !ctx.settings_open.val {
            let visible = ((ctx.state.val.height - STATUS_H - desktop_input_height_of(ctx) - 46.0) / LINE_HEIGHT).to_int().clamp(min=1, max=200)
            ctx.state.val = {
              ..ctx.state.val,
              scroll: (ctx.state.val.scroll + visible).clamp(min=0, max=100000),
            }
            desktop_clamp_scroll(ctx)
            ctx.dirty.val = true
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.PageDown, ..),
        ) =>
          if !ctx.settings_open.val {
            let visible = ((ctx.state.val.height - STATUS_H - desktop_input_height_of(ctx) - 46.0) / LINE_HEIGHT).to_int().clamp(min=1, max=200)
            ctx.state.val = {
              ..ctx.state.val,
              scroll: (ctx.state.val.scroll - visible).clamp(min=0, max=100000),
            }
            desktop_clamp_scroll(ctx)
            ctx.dirty.val = true
          }
        @platform.Input(
          @primitives.KeyPressed(key=@primitives.Character(ch), modifiers~, ..),
        ) => {
          let c = desktop_ascii_lower(ch)
          if ctx.tasks_open.val {
            if modifiers.control() && c == "v" {
              desktop_tasks_field_paste(ctx)
            } else if modifiers.control() && c == "c" {
              desktop_tasks_field_copy(ctx)
            } else if modifiers.control() && c == "x" {
              desktop_tasks_field_cut(ctx)
            } else if modifiers.control() && c == "a" {
              desktop_tasks_field_select_all(ctx)
            }
          } else if ctx.settings_open.val {
            if modifiers.control() && c == "v" {
              desktop_settings_paste(ctx)
            } else if modifiers.control() && c == "c" {
              desktop_settings_copy(ctx)
            } else if modifiers.control() && c == "x" {
              desktop_settings_cut(ctx)
            } else if modifiers.control() && c == "a" {
              desktop_settings_select_all(ctx)
            } else if modifiers.control() && c == "s" {
              desktop_close_settings(ctx, true)
            }
          } else if desktop_browser_editing(ctx) {
            if modifiers.control() && c == "v" {
              desktop_browser_paste(ctx)
            } else if modifiers.control() && c == "c" {
              desktop_browser_copy(ctx)
            } else if modifiers.control() && c == "x" {
              desktop_browser_cut(ctx)
            } else if modifiers.control() && c == "a" {
              desktop_browser_select_all(ctx)
            }
          } else if modifiers.control() && c == "v" {
            desktop_paste_clipboard(ctx)
          } else if modifiers.control() && c == "c" {
            if modifiers.shift() {
              desktop_copy_last_ai(ctx)
            } else if !(ctx.state.val.input_focused && desktop_input_copy(ctx)) &&
              !desktop_copy_selection(ctx) {
              desktop_copy_last_ai(ctx)
            }
          } else if modifiers.control() && c == "x" {
            if ctx.state.val.input_focused {
              let _ = desktop_input_cut(ctx)
            }
          } else if modifiers.control() && c == "a" {
            desktop_input_select_all(ctx)
          } else if modifiers.control() && c == "," {
            desktop_open_settings(ctx)
          } else if modifiers.control() && c == "n" {
            desktop_new_session(ctx)
          }
        }
        @platform.Input(
          @primitives.KeyPressed(
            key=@primitives.Enter,
            modifiers~,
            ..,
          ),
        ) => {
          if ctx.tasks_open.val && (ctx.tasks_draft.val is Some(td)) {
            // 内容字段 Shift+Enter 换行；其余情况 Enter 提交创建/保存
            if modifiers.shift() && td.field == 1 {
              desktop_tasks_field_append(ctx, "\n")
            } else {
              desktop_tasks_create(ctx)
            }
            ctx.dirty.val = true
          } else if ctx.settings_open.val {
            let f = ctx.settings.val.field
            if ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
              let _ = desktop_settings_save_edit(ctx)
            } else if f == 2 {
              desktop_settings_add_model(ctx)
            } else if f == 4 {
              desktop_settings_add_rule(ctx)
            } else if f == 3 {
              // M2: 应用工作目录仅更新内存（工具 cwd + 工作区面板刷新）；
              // 持久化统一由「保存设置」完成，取消不落盘可回滚。
              let sd = ctx.settings.val
              let wd = sd.workdir.trim().to_owned()
              let wd2 = if wd == "" || wd == "." || desktop_is_drive_root(wd) ||
                !@mooncoder.js_path_exists(wd) {
                ctx.exe_dir
              } else {
                wd
              }
              @mooncoder.set_tool_cwd(wd2)
              ctx.workspace_path.val = wd2
              ctx.workspace_browse_path.val = wd2
              desktop_refresh_workspace(ctx)
              desktop_refresh_ws_dirs(ctx)
              ctx.settings.val = { ..sd, notice: "工作目录已应用（保存设置后持久化）：\{wd2}" }
            } else {
              desktop_close_settings(ctx, true)
            }
            ctx.dirty.val = true
          } else if desktop_browser_editing(ctx) {
            desktop_browser_submit(ctx)
            ctx.dirty.val = true
          } else if ctx.state.val.sidebar_search_focus && ctx.sidebar_open.val {
            ctx.state.val = { ..ctx.state.val, sidebar_search_focus: false }
            ctx.dirty.val = true
          } else if modifiers.control() {
            // 生成中 Ctrl+Enter = 插话：合并排队消息 + 当前输入，停止后立即发送。
            if desktop_active_generating(ctx.state.val) &&
              (ctx.state.val.input.trim() != "" ||
                desktop_queue_active(ctx).length() > 0) {
              desktop_interject_queue(ctx)
            } else {
              desktop_input_insert(ctx, "\n")
            }
            ctx.dirty.val = true
          } else if modifiers.shift() {
            desktop_input_insert(ctx, "\n")
            ctx.dirty.val = true
          } else {
            desktop_submit(ctx)
            ctx.dirty.val = true
          }
        }
        @platform.Input(@primitives.KeyPressed(key=@primitives.Escape, ..)) => {
          // Esc: dismiss the confirm dialog as 拒绝 first, then close the
          // model dropdown, then the input-row panels, then the sidebar,
          // then the workspace panel; only then exit.
          if ctx.delete_gen_pending.val >= 0 {
            ctx.delete_gen_pending.val = -1
            ctx.dirty.val = true
          } else if ctx.more_menu_open.val {
            ctx.more_menu_open.val = false
            ctx.dirty.val = true
          } else if ctx.exit_confirm_open.val {
            ctx.exit_confirm_open.val = false
            ctx.dirty.val = true
          } else if ctx.tasks_open.val {
            if ctx.tasks_search_focus.val {
              ctx.tasks_search_focus.val = false
            } else if ctx.tasks_draft.val is Some(_) {
              ctx.tasks_draft.val = None
              ctx.tasks_notice.val = ""
              ctx.tasks_dd.val = -1
            } else {
              desktop_close_tasks(ctx)
            }
            ctx.dirty.val = true
          } else if ctx.help_open.val {
            desktop_close_help(ctx)
          } else if ctx.pending_confirm.val is Some(req) {
            req.decision.val = 3
            ctx.dirty.val = true
          } else if ctx.settings_open.val {
            if ctx.settings.val.edit_idx >= 0 || ctx.settings.val.form_new {
              let sd = ctx.settings.val
              ctx.settings.val = {
                ..sd,
                edit_idx: -1,
                form_new: false,
                form_auto_name: "",
                field: -1,
                fetch_open: false,
                fetch_loading: false,
                fetch_ids: [],
                fetch_names: [],
                fetch_checked: [],
                fetch_note: "",
                notice: "",
              }
              ctx.dirty.val = true
            } else {
              desktop_close_settings(ctx, false)
            }
          } else if desktop_browser_editing(ctx) {
            desktop_browser_blur(ctx)
            ctx.dirty.val = true
          } else if ctx.state.val.sidebar_search_focus {
            ctx.state.val = { ..ctx.state.val, sidebar_search_focus: false }
            ctx.dirty.val = true
          } else if ctx.dropdown_open.val {
            ctx.dropdown_open.val = false
            ctx.dirty.val = true
          } else if ctx.panel_open.val != 0 {
            ctx.panel_open.val = 0
            ctx.model_query.val = ""
            ctx.dirty.val = true
          } else if ctx.sidebar_open.val {
            ctx.sidebar_open.val = false
            desktop_workspace_rewrap_active(ctx)
            ctx.dirty.val = true
          } else if ctx.workspace_open.val {
            ctx.workspace_open.val = false
            ctx.browser.val.focused = false
            desktop_workspace_rewrap_active(ctx)
            ctx.dirty.val = true
          } else {
            ctx.done.val = true
          }
        }
        // WM_CLOSE (titlebar ✕): busy 时先弹退出确认，不直接退出。
        // Destroyed 表示窗口已不存在，只能结束。ExitRequested 由宿主发出，
        // 同样走确认路径。不要在这里调 request_exit()（WM_CLOSE ping-pong）。
        @platform.CloseRequested | @platform.ExitRequested =>
          if ctx.state.val.busy && !ctx.exit_confirm_open.val {
            ctx.exit_confirm_open.val = true
            ctx.dirty.val = true
          } else {
            ctx.done.val = true
          }
        @platform.Destroyed => ctx.done.val = true
        @platform.Created | @platform.Wake | @platform.FocusChanged(_) |
        @platform.VisibilityChanged(_) => ctx.dirty.val = true
        // FrameCompleted 只是"上一帧已上屏"的通知。绝不能置 dirty：那会形成
        // present → FrameCompleted → dirty → present 的自激励循环（曾导致
        // busy 风暴与 CPU 空转）。
        @platform.FrameCompleted => ()
        _ => ()
      }
    }
  }
}
