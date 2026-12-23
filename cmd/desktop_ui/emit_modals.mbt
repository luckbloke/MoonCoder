// 模态对话框发射器：删除/帮助/任务/危险确认/退出确认（从 emit.mbt 拆出）。

fn emit_delete_confirm(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let viewport = e.viewport
  // ---- 删除生成中会话确认对话框（模态）----
  if ctx.delete_gen_pending.val >= 0 {
    let overlay_c = @primitives.Color::rgba(0, 0, 0, 150).unwrap()
    let did0 = e.id.val
    e.id.val = did0 + 1UL
    match
      @scene.SceneItem::quad(
        did0,
        viewport,
        overlay_c,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => e.items.push(item)
      Err(_) => ()
    }
    let panel_w = 420.0
    let panel_h = 180.0
    let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
    let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
    e.quad(desktop_rect(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0), theme.border)
    e.quad(desktop_rect(px, py, panel_w, panel_h), theme.bg)
    e.text(
      desktop_rect(px + 24.0, py + 18.0, panel_w - 48.0, 24.0),
      "删除确认",
      17.0,
      theme.danger,
    )
    e.text(
      desktop_rect(px + 24.0, py + 56.0, panel_w - 48.0, LINE_HEIGHT),
      "会话正在生成，删除将停止该任务。",
      FONT_SIZE,
      theme.fg,
    )
    e.text(
      desktop_rect(px + 24.0, py + 82.0, panel_w - 48.0, LINE_HEIGHT),
      "已收到的内容不会保留。",
      SMALL_SIZE,
      theme.dim,
    )
    let send_white = desktop_c(255, 255, 255)
    let bw = 160.0
    let bh = 36.0
    let by = py + panel_h - bh - 20.0
    let stop_r = desktop_rect(px + 32.0, by, bw, bh)
    let cancel_r = desktop_rect(px + panel_w - bw - 32.0, by, bw, bh)
    e.quad(stop_r, if pt_in(stop_r, hp0) { theme.header } else { theme.danger })
    e.text(
      desktop_rect(stop_r.left() + 14.0, by + 8.0, bw - 20.0, 20.0),
      "停止并删除",
      SMALL_SIZE,
      send_white,
    )
    e.quad(cancel_r, if pt_in(cancel_r, hp0) { theme.accent } else { theme.border })
    e.quad(
      desktop_rect(cancel_r.left() + 1.0, by + 1.0, bw - 2.0, bh - 2.0),
      theme.bg,
    )
    e.text(
      desktop_rect(cancel_r.left() + 34.0, by + 8.0, bw - 40.0, 20.0),
      "取消",
      SMALL_SIZE,
      theme.fg,
    )
    let ldg = ctx.layout.val
    ctx.layout.val = {
      ..ldg,
      delgen_stop_rect: stop_r,
      delgen_cancel_rect: cancel_r,
    }
  }
}

fn emit_help_modal(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let viewport = e.viewport
  // ---- Help modal (设置式弹窗；菜单「帮助」) ----
  if ctx.help_open.val {
    let overlay_c = @primitives.Color::rgba(0, 0, 0, 150).unwrap()
    let id0 = e.id.val
    e.id.val = id0 + 1UL
    match
      @scene.SceneItem::quad(
        id0,
        viewport,
        overlay_c,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => e.items.push(item)
      Err(_) => ()
    }
    let panel_w = 520.0
    // 内容自适应高度（与设置对话框同一方式）：逐段累加，不再固定 520
    let content_h = 64.0 +
      (26.0 + 6.0 * LINE_HEIGHT + 14.0) +
      (26.0 + 10.0 * LINE_HEIGHT + 14.0) +
      (26.0 + 3.0 * LINE_HEIGHT) +
      (8.0 + 46.0 + 16.0)
    let panel_h = desktop_clamp(content_h, 400.0, state.height - 40.0)
    let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
    let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
    e.quad(desktop_rect(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0), theme.border)
    e.quad(desktop_rect(px, py, panel_w, panel_h), theme.bg)
    e.text(
      desktop_rect(px + 24.0, py + 18.0, panel_w - 48.0, 26.0),
      "帮助",
      17.0,
      theme.header,
    )
    e.quad(
      desktop_rect(px + 24.0, py + 48.0, panel_w - 48.0, 1.0),
      theme.border,
    )
    let mut hy = py + 64.0
    // --- 快捷键 ---
    e.text(
      desktop_rect(px + 24.0, hy, panel_w - 48.0, 20.0),
      "快捷键",
      SMALL_SIZE,
      theme.accent,
    )
    hy += 26.0
    let shortcut_lines : Array[String] = [
      "Ctrl+,          打开设置",
      "Ctrl+N          新建会话",
      "Ctrl+Shift+C    复制回复",
      "PgUp / PgDn     翻页",
      "Shift+Enter     换行",
      "Esc             关闭面板 / 退出",
    ]
    for l in shortcut_lines {
      e.text(
        desktop_rect(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT),
        l,
        SMALL_SIZE,
        theme.fg,
      )
      hy += LINE_HEIGHT
    }
    hy += 14.0
    // --- 斜杠命令 ---
    e.text(
      desktop_rect(px + 24.0, hy, panel_w - 48.0, 20.0),
      "斜杠命令",
      SMALL_SIZE,
      theme.accent,
    )
    hy += 26.0
    let slash_lines : Array[String] = [
      "/model <id>     切换模型",
      "/url <base>     设置 API 端点",
      "/key <key>      设置 API Key",
      "/theme <名>     切换配色",
      "/themes         查看可用配色",
      "/config         查看当前配置",
      "/verify         运行构建与测试",
      "/plugins        查看已接入插件",
      "/collab on|off  切换多 Agent 协同",
      "/agents         查看协作角色",
    ]
    for l in slash_lines {
      e.text(
        desktop_rect(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT),
        l,
        SMALL_SIZE,
        theme.fg,
      )
      hy += LINE_HEIGHT
    }
    hy += 14.0
    // --- 关于 ---
    e.text(
      desktop_rect(px + 24.0, hy, panel_w - 48.0, 20.0),
      "关于",
      SMALL_SIZE,
      theme.accent,
    )
    hy += 26.0
    e.text(
      desktop_rect(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT),
      "mooncoder v\{@mooncoder.app_version}",
      SMALL_SIZE,
      theme.fg,
    )
    hy += LINE_HEIGHT
    e.text(
      desktop_rect(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT),
      "MoonBit + gpui.mbt (win32-d3d11)",
      SMALL_SIZE,
      theme.fg,
    )
    hy += LINE_HEIGHT
    e.text(
      desktop_rect(px + 36.0, hy, panel_w - 60.0, LINE_HEIGHT),
      "API 端点与凭据可在「设置」中按模型分别配置",
      SMALL_SIZE,
      theme.dim,
    )
    // --- footer: 关闭按钮（跟随内容，不再固定 panel 底部遮挡文字）---
    hy += LINE_HEIGHT + 8.0
    let close_w = 116.0
    let close_rect = desktop_rect(px + panel_w - 28.0 - close_w, hy, close_w, 34.0)
    e.quad(
      desktop_rect(px + 1.0, hy - 12.0, panel_w - 2.0, 1.0),
      theme.border,
    )
    e.quad(
      close_rect,
      if pt_in(close_rect, hp0) { theme.header } else { theme.accent },
    )
    e.text(
      desktop_rect(close_rect.left() + 32.0, hy + 7.0, close_w - 40.0, 18.0),
      "关闭",
      SMALL_SIZE,
      desktop_c(255, 255, 255),
    )
    let lh = ctx.layout.val
    ctx.layout.val = {
      ..lh,
      help_panel_rect: desktop_rect(px, py, panel_w, panel_h),
      help_close_rect: close_rect,
    }
  }
}

fn emit_tasks_modal(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let viewport = e.viewport
  // ---- 自动化任务弹窗（侧栏菜单「⏱ 自动化任务」）----
  if ctx.tasks_open.val {
    let overlay_c = @primitives.Color::rgba(0, 0, 0, 150).unwrap()
    let id0 = e.id.val
    e.id.val = id0 + 1UL
    match
      @scene.SceneItem::quad(
        id0,
        viewport,
        overlay_c,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => e.items.push(item)
      Err(_) => ()
    }
    let panel_w = (state.width - 40.0).clamp(min=520.0, max=980.0)
    let panel_h = (state.height - 40.0).clamp(min=480.0, max=780.0)
    let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
    let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
    e.quad(desktop_rect(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0), theme.border)
    e.quad(desktop_rect(px, py, panel_w, panel_h), theme.bg)
    // 表单未展开时列表占满整宽；展开时右列让位（列表收窄）
    let has_draft = ctx.tasks_draft.val is Some(_)
    let lw = if has_draft {
      (panel_w * 0.54).clamp(min=300.0, max=560.0)
    } else {
      panel_w
    }
    let left_l = px + 24.0
    let left_w = lw - 48.0
    let blink_on = ((@mooncoder.js_now_ms() / 500.0) % 2.0) < 1.0
    // ===== 左列：任务列表 =====
    e.text(
      desktop_rect(left_l, py + 20.0, 200.0, 26.0),
      "自动化任务",
      17.0,
      theme.header,
    )
    let new_rect = desktop_rect(px + lw - 140.0, py + 16.0, 100.0, 32.0)
    e.quad(new_rect, if pt_in(new_rect, hp0) { theme.fg } else { theme.header })
    e.text(
      desktop_rect(new_rect.left() + 16.0, py + 23.0, 84.0, 18.0),
      "＋ 新建",
      SMALL_SIZE,
      desktop_c(255, 255, 255),
    )
    // 弹窗右上角 ✕：关闭自动化任务窗口
    let pclose_rect = desktop_rect(px + lw - 34.0, py + 16.0, 26.0, 26.0)
    e.text(
      desktop_rect(pclose_rect.left() + 6.0, py + 18.0, 16.0, 20.0),
      "✕",
      13.0,
      if pt_in(pclose_rect, hp0) { theme.header } else { theme.dim },
    )
    // 状态页签
    let tab_rects : Array[(Int, @primitives.Rect)] = []
    let mut tx = left_l
    let tab_y = py + 60.0
    for tabi in [0, 1, 2, 3] {
      let label = desktop_tasks_tab_label(tabi)
      let tw = desktop_text_width(label, SMALL_SIZE) + 24.0
      let tr = desktop_rect(tx, tab_y, tw, 26.0)
      if ctx.tasks_tab.val == tabi {
        e.quad(tr, theme.msg_user_bg)
      }
      e.text(
        desktop_rect(tx + 12.0, tab_y + 5.0, tw - 16.0, 18.0),
        label,
        SMALL_SIZE,
        if ctx.tasks_tab.val == tabi { theme.header } else { theme.dim },
      )
      tab_rects.push((tabi, tr))
      tx += tw + 6.0
    }
    // 搜索框
    let search_r = desktop_rect(left_l, py + 94.0, left_w, 30.0)
    e.quad(
      desktop_rect(search_r.left() - 1.0, search_r.top() - 1.0, search_r.size().width() + 2.0, search_r.size().height() + 2.0),
      if ctx.tasks_search_focus.val { theme.accent } else { theme.border },
    )
    e.quad(search_r, theme.panel)
    let q = ctx.tasks_query.val
    e.text(
      desktop_rect(search_r.left() + 10.0, search_r.top() + 7.0, left_w - 20.0, 18.0),
      if q == "" { "搜索自动化任务" } else { q },
      SMALL_SIZE,
      if q == "" { theme.dim } else { theme.fg },
    )
    if ctx.tasks_search_focus.val && blink_on {
      e.quad(
        desktop_rect(search_r.left() + 10.0 + desktop_measured_prefix_width(q, desktop_char_count(q), SMALL_SIZE), search_r.top() + 7.0, 1.5, 18.0),
        theme.fg,
      )
    }
    // 任务列表
    let list_top = py + 134.0
    let list_bottom = py + panel_h - 16.0
    let list_h = (list_bottom - list_top).clamp(min=40.0, max=100000.0)
    let vis_idx = desktop_tasks_visible(ctx)
    let item_rects : Array[(Int, @primitives.Rect)] = []
    let del_rects : Array[(Int, @primitives.Rect)] = []
    let toggle_rects : Array[(Int, @primitives.Rect)] = []
    if vis_idx.length() > 0 {
      let item_h = 78.0
      let max_scroll = (vis_idx.length() - (list_h / item_h).to_int()).clamp(min=0, max=10000)
      let start = ctx.tasks_scroll.val.clamp(min=0, max=max_scroll)
      let mut cy = list_top
      for k in start..<vis_idx.length() {
        let ti = vis_idx[k]
        let t = ctx.tasks.val[ti]
        if cy + item_h > list_bottom {
          break
        }
        let r = desktop_rect(left_l, cy, left_w, item_h - 6.0)
        e.quad(desktop_rect(r.left() - 1.0, r.top() - 1.0, r.size().width() + 2.0, r.size().height() + 2.0), theme.border)
        e.quad(r, theme.panel)
        e.text(
          desktop_rect(r.left() + 12.0, cy + 8.0, left_w - 130.0, 18.0),
          t.name,
          SMALL_SIZE,
          theme.header,
        )
        let meta = "\{desktop_tasks_repeat_label(t.repeat_idx)} · \{t.date} \{t.time} · \{desktop_tasks_status_label(t.status)}"
        e.text(
          desktop_rect(r.left() + 12.0, cy + 30.0, left_w - 130.0, 16.0),
          meta,
          11.0,
          theme.dim,
        )
        let snippet = if t.content.length() > 46 {
          @mooncoder.js_substr(t.content, 0, 46) + "…"
        } else {
          t.content
        }
        e.text(
          desktop_rect(r.left() + 12.0, cy + 48.0, left_w - 130.0, 16.0),
          snippet,
          11.0,
          theme.dim,
        )
        let tog_label = if t.status == 0 { "暂停" } else if t.status == 1 { "开启" } else { "已结束" }
        let tog_r = desktop_rect(r.left() + r.size().width() - 100.0, cy + 10.0, 44.0, 24.0)
        if t.status != 2 {
          e.quad(tog_r, if pt_in(tog_r, hp0) { theme.border } else { theme.msg_user_bg })
          e.text(
            desktop_rect(tog_r.left() + 6.0, cy + 15.0, 34.0, 16.0),
            tog_label,
            11.0,
            theme.fg,
          )
          toggle_rects.push((ti, tog_r))
        } else {
          e.text(
            desktop_rect(tog_r.left() + 2.0, cy + 15.0, 48.0, 16.0),
            "已结束",
            11.0,
            theme.dim,
          )
        }
        let del_r = desktop_rect(r.left() + r.size().width() - 44.0, cy + 10.0, 24.0, 24.0)
        e.text(
          desktop_rect(del_r.left() + 6.0, cy + 13.0, 14.0, 18.0),
          "✕",
          12.0,
          if pt_in(del_r, hp0) { theme.danger } else { theme.dim },
        )
        del_rects.push((ti, del_r))
        item_rects.push((ti, r))
        cy += item_h
      }
    } else {
      let label = if ctx.tasks_tab.val == 0 {
        "没有已开启的自动化任务"
      } else {
        "暂无自动化任务"
      }
      e.text(
        desktop_rect(left_l, list_top + list_h * 0.32, left_w, 20.0),
        label,
        SMALL_SIZE,
        theme.dim,
      )
      let btn = desktop_rect(
        left_l + (left_w - 128.0) * 0.5,
        list_top + list_h * 0.32 + 34.0,
        128.0,
        32.0,
      )
      e.quad(desktop_rect(btn.left() - 1.0, btn.top() - 1.0, 130.0, 34.0), theme.border)
      e.quad(btn, if pt_in(btn, hp0) { theme.border } else { theme.panel })
      e.text(
        desktop_rect(btn.left() + 18.0, btn.top() + 7.0, 100.0, 18.0),
        "新建自动化任务",
        SMALL_SIZE,
        theme.fg,
      )
      let lh2 = ctx.layout.val
      ctx.layout.val = { ..lh2, tasks_empty_new_rect: btn }
    }
    // ===== 右列：手动创建表单（新建/编辑时才展开）=====
    if ctx.tasks_draft.val is Some(d) {
      e.quad(
        desktop_rect(px + lw, py + 1.0, 1.0, panel_h - 2.0),
        theme.border,
      )
      let rx = px + lw + 24.0
      let rw = panel_w - lw - 48.0
      e.text(
        desktop_rect(rx, py + 18.0, rw - 40.0, 24.0),
        if d.edit_id >= 0 { "编辑任务" } else { "手动创建" },
        15.0,
        theme.header,
      )
      let field_rects : Array[(Int, @primitives.Rect)] = []
      let mut fy = py + 56.0
      // 名称
      e.text(
        desktop_rect(rx, fy, rw, 18.0),
        "自动化任务名称",
        SMALL_SIZE,
        theme.header,
      )
      fy += 24.0
      let name_r = desktop_rect(rx, fy, rw, 34.0)
      e.quad(desktop_rect(name_r.left() - 1.0, name_r.top() - 1.0, name_r.size().width() + 2.0, name_r.size().height() + 2.0), if d.field == 0 { theme.accent } else { theme.border })
      e.quad(name_r, theme.panel)
      // 选区先画（在文字之下，不遮挡文字，同设置窗口）
      if d.field == 0 {
        let (a, b) = desktop_tasks_sel_range(d)
        if a != b {
          let x1 = name_r.left() + 10.0 + desktop_measured_prefix_width(d.name, a, SMALL_SIZE)
          let x2 = name_r.left() + 10.0 + desktop_measured_prefix_width(d.name, b, SMALL_SIZE)
          e.quad(
            desktop_rect(x1, name_r.top() + 8.0, (x2 - x1).clamp(min=1.0, max=100000.0), 18.0),
            theme.selection,
          )
        }
      }
      let name_show = if d.name == "" { "例如：每日阅读摘要" } else { d.name }
      e.text(
        desktop_rect(name_r.left() + 10.0, fy + 8.0, rw - 20.0, 18.0),
        name_show,
        SMALL_SIZE,
        if d.name == "" { theme.dim } else { theme.fg },
      )
      // 光标画在文字之上
      if d.field == 0 && blink_on {
        let (cpx, cpy) = desktop_tasks_caret_xy(d.name, d.field_caret, name_r)
        e.quad(desktop_rect(cpx, cpy, 1.5, 18.0), theme.fg)
      }
      field_rects.push((0, name_r))
      fy += 46.0
      // 内容
      e.text(
        desktop_rect(rx, fy, rw, 18.0),
        "自动化任务内容",
        SMALL_SIZE,
        theme.header,
      )
      fy += 24.0
      let content_h = 96.0
      let content_r = desktop_rect(rx, fy, rw, content_h)
      e.quad(desktop_rect(content_r.left() - 1.0, content_r.top() - 1.0, content_r.size().width() + 2.0, content_r.size().height() + 2.0), if d.field == 1 { theme.accent } else { theme.border })
      e.quad(content_r, theme.panel)
      // 选区先画（在文字之下，不遮挡文字，同设置窗口）
      if d.field == 1 {
        let (a, b) = desktop_tasks_sel_range(d)
        if a != b {
          let (x1, y1) = desktop_tasks_caret_xy(d.content, a, content_r)
          let (x2, y2) = desktop_tasks_caret_xy(d.content, b, content_r)
          if y1 == y2 {
            e.quad(
              desktop_rect(x1, y1, (x2 - x1).clamp(min=1.0, max=100000.0), 18.0),
              theme.selection,
            )
          } else {
            // 跨行选区：起点行尾 → 中间整行 → 终点行首
            let row_h = LINE_HEIGHT
            let y_mid_top = y1 + row_h
            if y2 > y_mid_top {
              e.quad(
                desktop_rect(content_r.left() + 10.0, y_mid_top, rw - 20.0, y2 - y_mid_top),
                theme.selection,
              )
            }
            e.quad(
              desktop_rect(x1, y1, content_r.left() + rw - 10.0 - x1, 18.0),
              theme.selection,
            )
            e.quad(
              desktop_rect(content_r.left() + 10.0, y2, (x2 - content_r.left() - 10.0).clamp(min=1.0, max=100000.0), 18.0),
              theme.selection,
            )
          }
        }
      }
      if d.content == "" {
        e.text(
          desktop_rect(content_r.left() + 10.0, fy + 10.0, rw - 20.0, 18.0),
          "说明任务内容和预期结果",
          SMALL_SIZE,
          theme.dim,
        )
        e.text(
          desktop_rect(content_r.left() + 10.0, fy + 32.0, rw - 20.0, 18.0),
          "例如：汇总阅读清单中的新文章，并附原文链接",
          SMALL_SIZE,
          theme.dim,
        )
      } else {
        let lines = desktop_tasks_lines(d.content)
        let mut ly = fy + 8.0
        for ln in lines {
          if ly > fy + content_h - LINE_HEIGHT {
            break
          }
          e.text(
            desktop_rect(content_r.left() + 10.0, ly, rw - 20.0, LINE_HEIGHT),
            ln,
            SMALL_SIZE,
            theme.fg,
          )
          ly += LINE_HEIGHT
        }
      }
      // 光标画在文字之上
      if d.field == 1 && blink_on {
        let (cpx, cpy) = desktop_tasks_caret_xy(d.content, d.field_caret, content_r)
        e.quad(desktop_rect(cpx, cpy, 1.5, 18.0), theme.fg)
      }
      field_rects.push((1, content_r))
      fy += content_h + 16.0
      // 执行位置 / 关联工作区卡片
      let card_r = desktop_rect(rx, fy, rw, 84.0)
      e.quad(desktop_rect(card_r.left() - 1.0, card_r.top() - 1.0, card_r.size().width() + 2.0, card_r.size().height() + 2.0), theme.border)
      e.quad(card_r, theme.panel)
      let ws_label = if d.ws_idx == 0 {
        "默认工作区"
      } else {
        desktop_basename(ctx.workspace_path.val)
      }
      let rows : Array[(String, String, Bool)] = [
        ("执行位置", desktop_tasks_exec_label(d.exec_idx), true),
        ("关联工作区", ws_label, true),
      ]
      let mut ry = fy + 8.0
      for row in rows {
        let (label, value, arrow) = row
        e.text(
          desktop_rect(rx + 14.0, ry + 12.0, rw * 0.4, 18.0),
          label,
          SMALL_SIZE,
          theme.header,
        )
        e.text(
          desktop_rect(rx + rw * 0.4, ry + 12.0, rw * 0.5, 18.0),
          value,
          SMALL_SIZE,
          theme.fg,
        )
        if arrow {
          e.text(
            desktop_rect(rx + rw - 34.0, ry + 12.0, 20.0, 18.0),
            "▾",
            11.0,
            theme.dim,
          )
        }
        ry += 42.0
      }
      let loc_r = desktop_rect(rx, fy, rw, 42.0)
      let ws_r = desktop_rect(rx, fy + 42.0, rw, 42.0)
      e.quad(desktop_rect(rx + 1.0, fy + 41.0, rw - 2.0, 1.0), theme.border)
      fy += 84.0 + 16.0
      // 运行时间
      e.text(
        desktop_rect(rx, fy, rw, 18.0),
        "运行时间",
        SMALL_SIZE,
        theme.header,
      )
      fy += 24.0
      let tz_label = desktop_tasks_tz_label(d.tz_idx)
      let time_rows : Array[(String, String, Int)] = [
        ("重复", desktop_tasks_repeat_label(d.repeat_idx), -1),
        ("日期", d.date, 2),
        ("时间", d.time, 3),
        ("时区", tz_label, -1),
      ]
      let card_h = 4.0 * 42.0
      let tcard = desktop_rect(rx, fy, rw, card_h)
      e.quad(desktop_rect(tcard.left() - 1.0, tcard.top() - 1.0, tcard.size().width() + 2.0, tcard.size().height() + 2.0), theme.border)
      e.quad(tcard, theme.panel)
      let repeat_r = desktop_rect(rx, fy, rw, 42.0)
      let mut tz_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let mut ty = fy
      for row in time_rows {
        let (label, value, fidx) = row
        let row_r = desktop_rect(rx, ty, rw, 42.0)
        let focused = fidx >= 0 && d.field == fidx
        let caret_r = desktop_rect(rx + rw * 0.3 - 10.0, ty, rw, 42.0)
        if focused {
          e.quad(desktop_rect(rx + 1.0, ty + 1.0, rw - 2.0, 40.0), theme.selection)
          // 选区先画（在文字之下，不遮挡文字）
          let (a, b) = desktop_tasks_sel_range(d)
          if a != b {
            let (x1, y1) = desktop_tasks_caret_xy(value, a, caret_r)
            let (x2, _y2) = desktop_tasks_caret_xy(value, b, caret_r)
            e.quad(
              desktop_rect(x1, y1, (x2 - x1).clamp(min=1.0, max=100000.0), 18.0),
              theme.selection,
            )
          }
        }
        e.text(
          desktop_rect(rx + 14.0, ty + 12.0, rw * 0.25, 18.0),
          label,
          SMALL_SIZE,
          theme.header,
        )
        e.text(
          desktop_rect(rx + rw * 0.3, ty + 12.0, rw * 0.55, 18.0),
          value,
          SMALL_SIZE,
          if value == "" { theme.dim } else { theme.fg },
        )
        if fidx != -1 || label == "重复" || label == "时区" {
          e.text(
            desktop_rect(rx + rw - 34.0, ty + 12.0, 20.0, 18.0),
            "▾",
            11.0,
            theme.dim,
          )
        }
        if focused && blink_on {
          let (cpx, cpy) = desktop_tasks_caret_xy(value, d.field_caret, caret_r)
          e.quad(desktop_rect(cpx, cpy, 1.5, 18.0), theme.fg)
        }
        if fidx >= 0 {
          field_rects.push((fidx, desktop_rect(rx + rw * 0.3 - 10.0, ty, rw, 42.0)))
        }
        if label == "时区" {
          tz_rect = row_r
        }
        if ty > fy {
          e.quad(desktop_rect(rx + 1.0, ty - 1.0, rw - 2.0, 1.0), theme.border)
        }
        ty += 42.0
      }
      fy += card_h + 16.0
      // 校验提示（创建/保存失败原因）
      if ctx.tasks_notice.val != "" {
        e.text(
          desktop_rect(rx, fy, rw, 18.0),
          ctx.tasks_notice.val,
          SMALL_SIZE,
          theme.danger,
        )
      }
      // 下拉选项面板（最后绘制保证置顶；点外部由点击处理收起）
      if ctx.tasks_dd.val >= 0 {
        let anchor = match ctx.tasks_dd.val {
          0 => loc_r
          1 => ws_r
          2 => repeat_r
          _ => tz_rect
        }
        let sel_idx = match ctx.tasks_dd.val {
          0 => d.exec_idx
          1 => d.ws_idx
          2 => d.repeat_idx
          _ => d.tz_idx
        }
        let options : Array[String] = match ctx.tasks_dd.val {
          0 => ["新建会话并复用", "新建会话"]
          1 => ["默认工作区", desktop_basename(ctx.workspace_path.val)]
          2 => ["仅一次", "每天", "每周"]
          _ => [
            "UTC+08:00 · 中国标准时间",
            "UTC+09:00 · 日本标准时间",
            "UTC+00:00 · 格林尼治标准时间",
            "UTC-05:00 · 美国东部时间",
          ]
        }
        let row_h = 34.0
        let dd_h = options.length().to_double() * row_h
        let mut dd_y = anchor.bottom() + 2.0
        if dd_y + dd_h > py + panel_h - 12.0 {
          dd_y = (anchor.top() - dd_h - 2.0).clamp(min=py + 40.0, max=100000.0)
        }
        let dd_r = desktop_rect(rx, dd_y, rw, dd_h)
        e.quad(desktop_rect(dd_r.left() - 1.0, dd_r.top() - 1.0, dd_r.size().width() + 2.0, dd_r.size().height() + 2.0), theme.border)
        e.quad(dd_r, theme.panel)
        let dd_items : Array[(Int, @primitives.Rect)] = []
        let mut dy = dd_y
        for oi in 0..<options.length() {
          let ir = desktop_rect(rx + 1.0, dy, rw - 2.0, row_h)
          if oi == sel_idx {
            e.quad(ir, theme.msg_user_bg)
          } else if pt_in(ir, hp0) {
            e.quad(ir, theme.msg_ai_bg)
          }
          e.text(
            desktop_rect(rx + 14.0, dy + 8.0, rw - 28.0, 18.0),
            options[oi],
            SMALL_SIZE,
            if oi == sel_idx { theme.header } else { theme.fg },
          )
          dd_items.push((oi, ir))
          dy += row_h
        }
        let lh5 = ctx.layout.val
        ctx.layout.val = {
          ..lh5,
          tasks_dd_item_rects: dd_items,
        }
      } else {
        let lh5 = ctx.layout.val
        ctx.layout.val = {
          ..lh5,
          tasks_dd_item_rects: [],
        }
      }
      // footer：放弃 / 创建
      let foot_y = py + panel_h - 52.0
      e.quad(desktop_rect(rx, foot_y - 10.0, panel_w - lw - 26.0, 1.0), theme.border)
      let create_r = desktop_rect(px + panel_w - 24.0 - 96.0, foot_y + 2.0, 96.0, 34.0)
      let cancel_r = desktop_rect(create_r.left() - 90.0, foot_y + 2.0, 80.0, 34.0)
      e.text(
        desktop_rect(cancel_r.left() + 26.0, foot_y + 9.0, 40.0, 18.0),
        "放弃",
        SMALL_SIZE,
        if pt_in(cancel_r, hp0) { theme.header } else { theme.dim },
      )
      e.quad(
        create_r,
        if pt_in(create_r, hp0) { theme.header } else { theme.accent },
      )
      e.text(
        desktop_rect(create_r.left() + 32.0, foot_y + 9.0, 56.0, 18.0),
        if d.edit_id >= 0 { "保存" } else { "创建" },
        SMALL_SIZE,
        desktop_c(255, 255, 255),
      )
      let lh3 = ctx.layout.val
      ctx.layout.val = {
        ..lh3,
        tasks_cancel_rect: cancel_r,
        tasks_create_rect: create_r,
        tasks_loc_rect: loc_r,
        tasks_ws_rect: ws_r,
        tasks_repeat_rect: repeat_r,
        tasks_tz_rect: tz_rect,
        tasks_field_rects: field_rects,
      }
    } else {
      let lh3 = ctx.layout.val
      ctx.layout.val = {
        ..lh3,
        tasks_field_rects: [],
        tasks_loc_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
        tasks_ws_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
        tasks_repeat_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
        tasks_tz_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
        tasks_create_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
        tasks_cancel_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      }
    }
    let lh4 = ctx.layout.val
    ctx.layout.val = {
      ..lh4,
      tasks_panel_rect: desktop_rect(px, py, panel_w, panel_h),
      tasks_panel_close_rect: pclose_rect,
      tasks_tab_rects: tab_rects,
      tasks_search_rect: search_r,
      tasks_new_rect: new_rect,
      tasks_item_rects: item_rects,
      tasks_del_rects: del_rects,
      tasks_toggle_rects: toggle_rects,
      tasks_list_rect: desktop_rect(left_l, list_top, left_w, list_h),
    }
  }
}

fn emit_danger_confirm(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let viewport = e.viewport
  // ---- Dangerous-operation confirm overlay (topmost, id = largest) ----
  match ctx.pending_confirm.val {
    Some(req) => {
      // full-screen translucent dim
      let overlay_c = @primitives.Color::rgba(0, 0, 0, 150).unwrap()
      let id0 = e.id.val
      e.id.val = id0 + 1UL
      match
        @scene.SceneItem::quad(
          id0,
          viewport,
          overlay_c,
          @scene.AffineTransform::identity(),
          1.0,
          None,
        ) {
        Ok(item) => e.items.push(item)
        Err(_) => ()
      }
      // central panel
      let panel_w = 560.0
      let panel_h = 380.0
      let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
      let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
      e.quad(desktop_rect(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0), theme.danger)
      e.quad(desktop_rect(px, py, panel_w, panel_h), theme.bg)
      e.text(
        desktop_rect(px + 18.0, py + 14.0, panel_w - 36.0, 24.0),
        "⚠ 危险操作确认",
        17.0,
        theme.danger,
      )
      e.quad(
        desktop_rect(px + 18.0, py + 42.0, panel_w - 36.0, 1.0),
        theme.border,
      )
      e.text(
        desktop_rect(px + 18.0, py + 52.0, panel_w - 36.0, 20.0),
        "工具：\{req.name}",
        FONT_SIZE,
        theme.header,
      )
      // args, wrapped, at most 10 lines + ellipsis
      let args_units = ((panel_w - 56.0) / (SMALL_SIZE * 0.62)).to_int().clamp(min=10, max=300)
      let all_lines = desktop_wrap(req.args, args_units)
      let shown : Array[String] = []
      let mut truncated = false
      for l in all_lines {
        if shown.length() >= 10 {
          truncated = true
          break
        }
        shown.push(l)
      }
      let mut ay = py + 80.0
      if shown.length() == 0 {
        e.text(
          desktop_rect(px + 28.0, ay, panel_w - 56.0, LINE_HEIGHT),
          "（无参数）",
          SMALL_SIZE,
          theme.dim,
        )
        ay += LINE_HEIGHT
      }
      for l in shown {
        e.text(
          desktop_rect(px + 28.0, ay, panel_w - 56.0, LINE_HEIGHT),
          l,
          SMALL_SIZE,
          theme.fg,
        )
        ay += LINE_HEIGHT
      }
      if truncated {
        e.text(
          desktop_rect(px + 28.0, ay, panel_w - 56.0, LINE_HEIGHT),
          "…（参数过长，已省略 \{all_lines.length() - shown.length()} 行）",
          SMALL_SIZE,
          theme.dim,
        )
      }
      // buttons: 允许（accent 填充+白字） / 总是允许（描边） / 拒绝（红填充+白字）
      let send_white = desktop_c(255, 255, 255)
      let bw = 160.0
      let bh = 34.0
      let by = py + panel_h - bh - 18.0
      let gap = SP_3
      let total_w = bw * 3.0 + gap * 2.0
      let bx0 = px + (panel_w - total_w) * 0.5
      let allow_r = desktop_rect(bx0, by, bw, bh)
      let always_r = desktop_rect(bx0 + bw + gap, by, bw, bh)
      let deny_r = desktop_rect(bx0 + (bw + gap) * 2.0, by, bw, bh)
      let hovered_allow = pt_in(allow_r, hp0)
      let hovered_always = pt_in(always_r, hp0)
      let hovered_deny = pt_in(deny_r, hp0)
      // 允许：accent 填充
      e.quad(allow_r, if hovered_allow { theme.header } else { theme.accent })
      e.text(
        desktop_rect(bx0 + 8.0, by + 7.0, bw - 16.0, 20.0),
        "允许",
        FONT_SIZE,
        send_white,
      )
      // 总是允许：描边（边框 quad + 内部 bg quad）
      e.quad(always_r, if hovered_always { theme.accent } else { theme.border })
      e.quad(
        desktop_rect(bx0 + bw + gap + 1.0, by + 1.0, bw - 2.0, bh - 2.0),
        theme.bg,
      )
      e.text(
        desktop_rect(bx0 + bw + gap + 8.0, by + 7.0, bw - 16.0, 20.0),
        "总是允许（本会话）",
        SMALL_SIZE,
        if hovered_always { theme.accent } else { theme.fg },
      )
      // 拒绝：danger 红填充
      e.quad(deny_r, if hovered_deny { theme.header } else { theme.danger })
      e.text(
        desktop_rect(bx0 + (bw + gap) * 2.0 + 8.0, by + 7.0, bw - 16.0, 20.0),
        "拒绝",
        FONT_SIZE,
        send_white,
      )
      let lfin = ctx.layout.val
      ctx.layout.val = {
        ..lfin,
        confirm_allow_rect: allow_r,
        confirm_always_rect: always_r,
        confirm_deny_rect: deny_r,
      }
    }
    None => ()
  }
}

fn emit_exit_confirm(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let viewport = e.viewport
  // ---- Exit confirmation overlay (busy 时点 ✕；最顶层) ----
  if ctx.exit_confirm_open.val {
    let overlay_c = @primitives.Color::rgba(0, 0, 0, 160).unwrap()
    let id0 = e.id.val
    e.id.val = id0 + 1UL
    match
      @scene.SceneItem::quad(
        id0,
        viewport,
        overlay_c,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => e.items.push(item)
      Err(_) => ()
    }
    let panel_w = 420.0
    let panel_h = 180.0
    let px = ((state.width - panel_w) * 0.5).clamp(min=0.0, max=100000.0)
    let py = ((state.height - panel_h) * 0.5).clamp(min=0.0, max=100000.0)
    e.quad(desktop_rect(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0), theme.border)
    e.quad(desktop_rect(px, py, panel_w, panel_h), theme.bg)
    e.text(
      desktop_rect(px + 20.0, py + 18.0, panel_w - 40.0, 24.0),
      "退出确认",
      17.0,
      theme.danger,
    )
    e.text(
      desktop_rect(px + 20.0, py + 54.0, panel_w - 40.0, LINE_HEIGHT),
      "任务正在运行，确定退出吗？",
      FONT_SIZE,
      theme.fg,
    )
    e.text(
      desktop_rect(px + 20.0, py + 80.0, panel_w - 40.0, LINE_HEIGHT),
      "（停止任务并退出将中断当前流式回复）",
      SMALL_SIZE,
      theme.dim,
    )
    let send_white = desktop_c(255, 255, 255)
    let bw = 170.0
    let bh = 36.0
    let by = py + panel_h - bh - 20.0
    let stop_r = desktop_rect(px + 28.0, by, bw, bh)
    let cancel_r = desktop_rect(px + panel_w - bw - 28.0, by, bw, bh)
    e.quad(stop_r, if pt_in(stop_r, hp0) { theme.header } else { theme.danger })
    e.text(
      desktop_rect(px + 36.0, by + 8.0, bw - 16.0, 20.0),
      "停止任务并退出",
      SMALL_SIZE,
      send_white,
    )
    e.quad(cancel_r, if pt_in(cancel_r, hp0) { theme.accent } else { theme.border })
    e.quad(
      desktop_rect(px + panel_w - bw - 27.0, by + 1.0, bw - 2.0, bh - 2.0),
      theme.bg,
    )
    e.text(
      desktop_rect(px + panel_w - bw - 20.0, by + 8.0, bw - 16.0, 20.0),
      "取消",
      SMALL_SIZE,
      theme.fg,
    )
    let lfin = ctx.layout.val
    ctx.layout.val = {
      ..lfin,
      exit_stop_rect: stop_r,
      exit_cancel_rect: cancel_r,
    }
  }
}
