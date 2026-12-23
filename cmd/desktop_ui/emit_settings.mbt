// 设置对话框发射器（从 emit.mbt 拆出，同包共享 EmitCtx）。

fn emit_settings_dialog(e : EmitCtx) -> Unit {
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let viewport = e.viewport
  // ---- Settings dialog (above all panels, below the confirm dialog) ----
  if ctx.settings_open.val {
    let sd = ctx.settings.val
    // dim backdrop
    let dim = @primitives.Color::rgba(0, 0, 0, 170).unwrap()
    let did = e.id.val
    e.id.val = did + 1UL
    match
      @scene.SceneItem::quad(
        did,
        viewport,
        dim,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => e.items.push(item)
      Err(_) => ()
    }
    let m = desktop_settings_metrics(ctx)
    let panel_w = m.panel_w
    let nav_w = m.nav_w
    let panel_h = m.panel_h
    let px = m.px
    let py = m.py
    let form_open0 = sd.edit_idx >= 0 || sd.form_new
    // 正文内部滚动：几何与滚轮共用 desktop_settings_metrics。
    let body_rect = desktop_settings_body_rect(m)
    let scroll = ctx.settings_scroll.val.clamp(min=0.0, max=m.max_scroll)
    ctx.settings_scroll.val = scroll
    ctx.layout.val = { ..ctx.layout.val, settings_body_rect: body_rect }
    // soft shadow + panel shell
    e.quad(
      desktop_rect(px + 5.0, py + 7.0, panel_w, panel_h),
      @primitives.Color::rgba(0, 0, 0, 90).unwrap(),
    )
    e.quad(
      desktop_rect(px - 1.0, py - 1.0, panel_w + 2.0, panel_h + 2.0),
      theme.border,
    )
    e.quad(desktop_rect(px, py, panel_w, panel_h), theme.panel)
    e.text(
      desktop_rect(px + 26.0, py + 15.0, panel_w - 80.0, 28.0),
      "设置",
      20.0,
      theme.fg,
    )
    e.text(
      desktop_rect(px + 27.0, py + 41.0, panel_w - 80.0, 16.0),
      "自定义模型、API 端点与界面主题 · 保存在 mooncoder-ui.json",
      11.0,
      theme.dim,
    )
    let close_rect = desktop_rect(px + panel_w - 48.0, py + 14.0, 30.0, 30.0)
    let close_hover = pt_in(close_rect, hp0)
    e.quad(close_rect, if close_hover { theme.danger } else { theme.msg_user_bg })
    e.text(
      desktop_rect(px + panel_w - 39.0, py + 19.0, 22.0, 20.0),
      "✕",
      15.0,
      if close_hover { desktop_c(255, 255, 255) } else { theme.dim },
    )
    // 打开配置文件按钮（系统默认编辑器）
    let openfile_rect = desktop_rect(px + panel_w - 200.0, py + 14.0, 140.0, 30.0)
    let of_hover = pt_in(openfile_rect, hp0)
    e.quad(openfile_rect, if of_hover { theme.border } else { theme.msg_user_bg })
    e.text(
      desktop_rect(openfile_rect.left() + 14.0, py + 20.0, 120.0, 18.0),
      "打开配置文件",
      11.0,
      if of_hover { theme.header } else { theme.fg },
    )
    e.quad(
      desktop_rect(px + 1.0, py + 62.0, panel_w - 2.0, 1.0),
      theme.border,
    )
    // ---- 左侧分区导航（DSH 风格）----
    let nav_rects : Array[(Int, @primitives.Rect)] = []
    let nav_labels : Array[String] = ["通用", "模型", "权限", "插件", "协作", "集成", "会话", "搜索"]
    let mut ny = py + 78.0
    for ni, label in nav_labels {
      let nr = desktop_rect(px + 8.0, ny, nav_w - 24.0, 36.0)
      let active = sd.section == ni
      let nh = pt_in(nr, hp0)
      if active {
        e.quad(nr, theme.accent)
        e.text(
          desktop_rect(nr.left() + 14.0, ny + 9.0, nav_w - 52.0, 18.0),
          label,
          SMALL_SIZE,
          desktop_c(255, 255, 255),
        )
      } else {
        if nh {
          e.quad(nr, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(nr.left() + 14.0, ny + 9.0, nav_w - 52.0, 18.0),
          label,
          SMALL_SIZE,
          if nh { theme.header } else { theme.fg },
        )
      }
      nav_rects.push((ni, nr))
      ny += 36.0
    }
    e.quad(
      desktop_rect(px + nav_w, py + 70.0, 1.0, panel_h - 70.0),
      theme.border,
    )
    let inner_l = px + nav_w + 20.0
    let inner_w = panel_w - nav_w - 48.0
    // 正文的 y 起点减去滚动偏移；正文内所有控件都是从 cy 往下累加的，
    // 因此一处平移就够，不需要逐个改坐标。
    let mut cy = py + 78.0 - scroll
    // 正文内容一律挂到裁剪链 0（body_rect），滚出可视区的部分由后端裁掉。
    e.clip.val = Some(0)
    let field_rects : Array[(Int, @primitives.Rect)] = []
    let theme_rects : Array[(Int, @primitives.Rect)] = []
    let model_rects : Array[(Int, @primitives.Rect)] = []
    let model_del_rects : Array[(Int, @primitives.Rect)] = []
    let rule_del_rects : Array[(Int, @primitives.Rect)] = []
    let mut rule_add_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    let card_edit_rects : Array[(Int, @primitives.Rect)] = []
    let provider_del_rects : Array[(String, @primitives.Rect)] = []
    let fetch_rects : Array[(String, @primitives.Rect)] = []
    let mut form_fetch_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    let fetch_item_rects : Array[(Int, @primitives.Rect)] = []
    let mut fetch_all_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    let mut fetch_close_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    // 分区切换时清除上一帧的临时命中区，避免悬停在已隐藏控件上。
    ctx.layout.val = {
      ..ctx.layout.val,
      settings_preset_rects: [],
      settings_list_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_fetch_rects: [],
      settings_form_fetch_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_provider_del_rects: [],
      settings_fetch_item_rects: [],
      settings_fetch_all_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
      settings_fetch_close_rect: desktop_rect(0.0, 0.0, 0.0, 0.0),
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
    }
    let mut add_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    let mut es_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    let mut ec_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    if sd.section == 0 {
    // --- theme chips ---
    e.text(
      desktop_rect(inner_l, cy, inner_w, 16.0),
      "界面主题",
      12.0,
      theme.dim,
    )
    let themes = desktop_themes()
    let chip_w = 92.0
    let chip_h = 28.0
    let chip_gap = 8.0
    let per_row = ((inner_w + chip_gap) / (chip_w + chip_gap)).to_int().clamp(min=1, max=10)
    let mut col = 0
    let mut row = 0
    for i, t in themes {
      let x = inner_l + col.to_double() * (chip_w + chip_gap)
      let y = cy + 20.0 + row.to_double() * 36.0
      let r = desktop_rect(x, y, chip_w, chip_h)
      let selected = t.name == sd.theme
      let hovered = pt_in(r, hp0)
      e.quad(
        r,
        if selected { theme.accent } else if hovered { theme.border } else { theme.input_box },
      )
      if selected {
        e.quad(
          desktop_rect(x + 1.0, y + 1.0, chip_w - 2.0, 2.0),
          theme.header,
        )
      }
      e.text(
        desktop_rect(x + 12.0, y + 5.0, chip_w - 18.0, 18.0),
        desktop_theme_label(t.name),
        SMALL_SIZE,
        if selected { desktop_c(255, 255, 255) } else if hovered { theme.header } else { theme.fg },
      )
      theme_rects.push((i, r))
      col += 1
      if col >= per_row {
        col = 0
        row += 1
      }
    }
    let theme_rows = (themes.length() + per_row - 1) / per_row
    cy = cy + 20.0 + theme_rows.to_double() * 36.0 + 8.0
    // --- API endpoint（标签在上，控件在下，流式不重叠）---
    e.text(
      desktop_rect(inner_l, cy, inner_w, 16.0),
      "API 端点",
      12.0,
      theme.dim,
    )
    e.text(
      desktop_rect(inner_l, cy + 17.0, inner_w, 14.0),
      "OpenAI 兼容 base_url",
      10.0,
      theme.dim,
    )
    let base_rect = desktop_rect(inner_l, cy + 34.0, inner_w, 34.0)
    field_rects.push((0, base_rect))
    e.input_field(
      base_rect,
      sd.base_url,
      sd.base_url,
      sd.field_caret,
      sd.field_anchor,
      sd.field == 0,
      "https://api.z.ai/api/coding/paas/v4",
      SMALL_SIZE,
    )
    cy = cy + 34.0 + 36.0 + 12.0
    // --- API key ---
    e.text(
      desktop_rect(inner_l, cy, inner_w, 16.0),
      "API Key",
      12.0,
      theme.dim,
    )
    e.text(
      desktop_rect(inner_l, cy + 17.0, inner_w, 14.0),
      "留空将回退到环境变量（全局默认对话使用）",
      10.0,
      theme.dim,
    )
    let key_rect = desktop_rect(inner_l, cy + 34.0, inner_w, 34.0)
    field_rects.push((1, key_rect))
    let key_display = if sd.field == 1 { sd.api_key } else { desktop_mask_key(sd.api_key) }
    e.input_field(
      key_rect,
      key_display,
      sd.api_key,
      sd.field_caret,
      sd.field_anchor,
      sd.field == 1,
      "（未设置，将回退到环境变量）",
      SMALL_SIZE,
    )
    cy = cy + 34.0 + 36.0 + 12.0
    // --- 工作目录（代理工具执行命令与读写文件的位置）---
    e.text(
      desktop_rect(inner_l, cy, inner_w, 16.0),
      "工作目录",
      12.0,
      theme.dim,
    )
    e.text(
      desktop_rect(inner_l, cy + 17.0, inner_w, 14.0),
      "代理执行命令与读写文件的位置 · Enter 应用",
      10.0,
      theme.dim,
    )
    let wd_rect = desktop_rect(inner_l, cy + 34.0, inner_w, 34.0)
    field_rects.push((3, wd_rect))
    e.input_field(
      wd_rect,
      sd.workdir,
      sd.workdir,
      sd.field_caret,
      sd.field_anchor,
      sd.field == 3,
      "（当前目录）",
      SMALL_SIZE,
    )
    cy = cy + 34.0 + 36.0 + 12.0
    // --- 调试日志开关（默认关闭：仅 INFO；开启后额外写入 DEBUG 诊断）---
    let debug_row = desktop_rect(inner_l, cy, inner_w, 48.0)
    if pt_in(debug_row, hp0) {
      e.quad(debug_row, theme.msg_user_bg)
    }
    e.text(
      desktop_rect(inner_l + 8.0, cy + 6.0, inner_w - 100.0, 16.0),
      "调试日志",
      11.0,
      theme.fg,
    )
    e.text(
      desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 100.0, 14.0),
      "记录流式增量、present busy 等高频诊断信息（保存后生效）",
      9.5,
      theme.dim,
    )
    let dsw = desktop_rect(inner_l + inner_w - 56.0, cy + 15.0, 36.0, 18.0)
    e.quad(dsw, if sd.debug_log { theme.accent } else { theme.border })
    e.quad(
      desktop_rect(
        if sd.debug_log { dsw.left() + 19.0 } else { dsw.left() + 2.0 },
        cy + 17.0,
        14.0,
        14.0,
      ),
      desktop_c(255, 255, 255),
    )
    cy += 52.0
    ctx.layout.val = {
      ..ctx.layout.val,
      settings_mode_toggle_rects: [("debug_log", debug_row)],
    }
    // --- 危险操作说明 ---
    e.text(
      desktop_rect(inner_l, cy, inner_w, 18.0),
      "危险命令与写入操作默认执行前需确认，可在「权限」分区调整。",
      10.0,
      theme.dim,
    )
    }
    if sd.section == 1 {
    let form_open = sd.edit_idx >= 0 || sd.form_new
    if form_open {
      // ---- 添加 / 编辑表单：独立页面，避免与列表、底栏互相遮挡 ----
      let title = if sd.form_new { "添加提供商" } else { "编辑提供商" }
      e.text(
        desktop_rect(inner_l, cy, inner_w, 20.0),
        title,
        14.0,
        theme.fg,
      )
      cy += 24.0
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        if sd.form_new {
          "选择预设后点「获取可用模型」从列表挑模型；留空的字段会回落到全局配置。"
        } else {
          "修改后会立即更新列表，保存设置后写入 mooncoder-ui.json。"
        },
        10.5,
        theme.dim,
      )
      cy += 22.0
      if sd.form_new {
        e.text(
          desktop_rect(inner_l, cy, inner_w, 14.0),
          "快捷填入提供商预设",
          10.0,
          theme.dim,
        )
        cy += 16.0
        let presets = desktop_provider_presets()
        let pchip_w = 92.0
        let pchip_gap = 8.0
        let pper_row = ((inner_w + pchip_gap) / (pchip_w + pchip_gap)).to_int().clamp(min=1, max=8)
        let presets_rects : Array[(Int, @primitives.Rect)] = []
        let mut pcol = 0
        let mut prow = 0
        for pi, preset in presets {
          let (pname, pbase) = preset
          let px = inner_l + pcol.to_double() * (pchip_w + pchip_gap)
          let py = cy + prow.to_double() * 34.0
          let pr = desktop_rect(px, py, pchip_w, 28.0)
          let psel = sd.edit_provider == pname
          let ph = pt_in(pr, hp0)
          e.quad(
            pr,
            if psel { theme.accent } else if ph { theme.border } else { theme.input_box },
          )
          e.text(
            desktop_rect(px + 10.0, py + 5.0, pchip_w - 14.0, 18.0),
            pname,
            10.5,
            if psel { desktop_c(255, 255, 255) } else if ph { theme.header } else { theme.fg },
          )
          presets_rects.push((pi, pr))
          pcol += 1
          if pcol >= pper_row {
            pcol = 0
            prow += 1
          }
          let _ = pbase
        }
        let preset_rows = (presets.length() + pper_row - 1) / pper_row
        cy += preset_rows.to_double() * 34.0 + 8.0
        let l0 = ctx.layout.val
        ctx.layout.val = { ..l0, settings_preset_rects: presets_rects }
      }
      // 表单字段：提供商 / 显示名 / 模型（获取后从列表点选）/ API 地址 / API Key
      let edit_fields : Array[(Int, String, String)] = [
        (14, "提供商名称", sd.edit_provider),
        (10, "显示名（下拉里展示的名字）", sd.edit_name),
        (11, "模型（从可用模型列表选择）", sd.edit_model),
        (12, "API 地址 base_url", sd.edit_base),
        (13, "API Key（留空 = 免 token 直连，不发送 Authorization）", sd.edit_key),
      ]
      for ef in edit_fields {
        let (fidx, flabel, fval) = ef
        if fidx == 11 {
          // ---- 模型：点「获取可用模型」请求 /models，再从列表点选（不再手输模型 ID）----
          e.text(
            desktop_rect(inner_l, cy, inner_w, 14.0),
            flabel,
            10.0,
            theme.dim,
          )
          let row_y = cy + 17.0
          let ffetch_w = 122.0
          let fbox_w = inner_w - ffetch_w - 8.0
          let fbox = desktop_rect(inner_l, row_y, fbox_w, 30.0)
          e.quad(fbox, theme.input_box)
          e.quad(desktop_rect(inner_l, row_y, 1.0, 30.0), theme.border)
          if sd.edit_model.trim() != "" {
            e.quad(
              desktop_rect(inner_l + 10.0, row_y + 7.0, 16.0, 16.0),
              theme.accent,
            )
            e.text(
              desktop_rect(inner_l + 13.0, row_y + 8.0, 12.0, 14.0),
              "✓",
              10.0,
              desktop_c(255, 255, 255),
            )
            e.text(
              desktop_rect(inner_l + 32.0, row_y + 7.0, fbox_w - 40.0, 16.0),
              sd.edit_model,
              SMALL_SIZE,
              theme.fg,
            )
          } else {
            e.text(
              desktop_rect(inner_l + 12.0, row_y + 7.0, fbox_w - 20.0, 16.0),
              "请点击「获取可用模型」后从列表选择",
              SMALL_SIZE,
              theme.dim,
            )
          }
          let ffetch_r = desktop_rect(
            inner_l + inner_w - ffetch_w,
            row_y,
            ffetch_w,
            30.0,
          )
          form_fetch_rect = ffetch_r
          let form_fetching = sd.fetch_loading
          let ffh = pt_in(ffetch_r, hp0)
          e.quad(
            ffetch_r,
            if form_fetching {
              theme.msg_user_bg
            } else if ffh {
              theme.header
            } else {
              theme.accent
            },
          )
          e.text(
            desktop_rect(
              ffetch_r.left() + 14.0,
              row_y + 7.0,
              ffetch_w - 20.0,
              16.0,
            ),
            if form_fetching {
              "获取中…"
            } else if sd.fetch_ids.length() > 0 {
              "重新获取"
            } else {
              "获取可用模型"
            },
            11.0,
            if form_fetching { theme.dim } else { desktop_c(255, 255, 255) },
          )
          if sd.fetch_open {
            let frows_total = sd.fetch_ids.length()
            let frows_visible = frows_total.clamp(min=1, max=8)
            let fpanel_h = desktop_settings_fetch_panel_height(frows_total)
            let fy = cy + 55.0
            let fpanel = desktop_rect(inner_l, fy, inner_w, fpanel_h)
            e.quad(fpanel, theme.msg_user_bg)
            e.quad(
              desktop_rect(inner_l, fy, 3.0, fpanel_h),
              if sd.fetch_loading { theme.border } else { theme.accent },
            )
            let fhead = if sd.fetch_loading {
              "获取可用模型 · 正在请求 \{sd.fetch_base}/models …"
            } else if frows_total > 0 {
              "可用模型 · \{sd.fetch_provider} · 共 \{frows_total} 个" +
              (if frows_total > 8 { "（显示前 8 个）" } else { "" })
            } else {
              "获取可用模型 · \{sd.fetch_provider} · 未获取到模型"
            }
            e.text(
              desktop_rect(inner_l + 14.0, fy + 10.0, inner_w - 28.0, 18.0),
              fhead,
              11.0,
              theme.fg,
            )
            if sd.fetch_loading || frows_total == 0 {
              let fmsg = if sd.fetch_loading {
                "正在连接 \{sd.fetch_base}，请稍候…"
              } else if sd.fetch_note != "" {
                "失败原因：\{sd.fetch_note}"
              } else {
                "接口没有返回任何模型"
              }
              e.text(
                desktop_rect(inner_l + 14.0, fy + 40.0, inner_w - 28.0, 18.0),
                fmsg,
                10.5,
                if sd.fetch_loading { theme.dim } else { theme.danger },
              )
            } else {
              let fshow = frows_total.clamp(min=1, max=8)
              let mut fry = fy + 40.0
              for i in 0..<fshow {
                let frr = desktop_rect(inner_l + 12.0, fry, inner_w - 24.0, 28.0)
                let mid_i = sd.fetch_ids[i]
                let on_i = sd.edit_model == mid_i
                if pt_in(frr, hp0) {
                  e.quad(frr, theme.border)
                }
                let fbox_i = desktop_rect(frr.left() + 6.0, fry + 6.0, 16.0, 16.0)
                e.quad(fbox_i, if on_i { theme.accent } else { theme.input_box })
                if on_i {
                  e.text(
                    desktop_rect(fbox_i.left() + 3.0, fry + 7.0, 12.0, 14.0),
                    "✓",
                    10.0,
                    desktop_c(255, 255, 255),
                  )
                }
                let mname_i = if i < sd.fetch_names.length() && sd.fetch_names[i] != "" {
                  sd.fetch_names[i]
                } else {
                  mid_i
                }
                e.text(
                  desktop_rect(frr.left() + 30.0, fry + 5.0, inner_w - 290.0, 18.0),
                  mname_i,
                  11.0,
                  if on_i { theme.fg } else { theme.dim },
                )
                e.text(
                  desktop_rect(frr.left() + inner_w - 250.0, fry + 6.0, 200.0, 16.0),
                  mid_i,
                  9.5,
                  theme.dim,
                )
                fetch_item_rects.push((i, frr))
                fry += 32.0
              }
            }
            let fbtn_y = fy + 40.0 + frows_visible.to_double() * 32.0 + 4.0
            let fclose_w = 84.0
            fetch_close_rect = desktop_rect(
              inner_l + inner_w - 12.0 - fclose_w,
              fbtn_y,
              fclose_w,
              30.0,
            )
            let fhint = if sd.fetch_loading {
              "正在获取可用模型…"
            } else if frows_total > 0 {
              if sd.edit_model.trim() != "" {
                "点击模型行切换 · 当前已选 \{sd.edit_model}"
              } else {
                "点击模型行即选中并填入模型 ID"
              }
            } else {
              "可修改下方 API 地址 / Key 后点「重新获取」"
            }
            e.text(
              desktop_rect(
                inner_l + 14.0,
                fbtn_y + 7.0,
                inner_w - fclose_w - 50.0,
                16.0,
              ),
              fhint,
              10.0,
              theme.dim,
            )
            e.quad(
              fetch_close_rect,
              if pt_in(fetch_close_rect, hp0) { theme.border } else { theme.msg_ai_bg },
            )
            e.text(
              desktop_rect(
                fetch_close_rect.left() + 26.0,
                fbtn_y + 7.0,
                fclose_w - 34.0,
                18.0,
              ),
              "收起",
              11.0,
              theme.fg,
            )
            cy += 66.0 + fpanel_h
          } else {
            cy += 58.0
          }
        } else {
          e.text(
            desktop_rect(inner_l, cy, inner_w, 14.0),
            flabel,
            10.0,
            theme.dim,
          )
          let fr = desktop_rect(inner_l, cy + 17.0, inner_w, 30.0)
          field_rects.push((fidx, fr))
          let fshow = if fidx == 13 && sd.field != fidx { desktop_mask_key(fval) } else { fval }
          let placeholder = match fidx {
            14 => "例如 Z.ai / DeepSeek / 自定义"
            10 => "例如 智谱-快速版"
            12 => "例如 https://api.z.ai/api/coding/paas/v4"
            _ => "例如 sk-…"
          }
          e.input_field(
            fr,
            fshow,
            fval,
            sd.field_caret,
            sd.field_anchor,
            sd.field == fidx,
            placeholder,
            SMALL_SIZE,
          )
          cy += 58.0
        }
      }
      e.text(
        desktop_rect(inner_l, cy, inner_w, 18.0),
        "兼容 OpenAI Chat Completions 的端点均可直接使用；Key 只保存在本机配置文件。",
        10.0,
        theme.dim,
      )
      cy += 22.0
      let es_w = 128.0
      let ec_w = 92.0
      es_rect = desktop_rect(inner_l + inner_w - es_w, cy, es_w, 34.0)
      ec_rect = desktop_rect(inner_l + inner_w - es_w - 10.0 - ec_w, cy, ec_w, 34.0)
      e.quad(
        ec_rect,
        if pt_in(ec_rect, hp0) { theme.border } else { theme.msg_user_bg },
      )
      e.text(
        desktop_rect(ec_rect.left() + 24.0, cy + 8.0, ec_w - 28.0, 18.0),
        "取消",
        SMALL_SIZE,
        theme.fg,
      )
      e.quad(
        es_rect,
        if pt_in(es_rect, hp0) { theme.header } else { theme.accent },
      )
      e.text(
        desktop_rect(es_rect.left() + 22.0, cy + 8.0, es_w - 32.0, 18.0),
        if sd.form_new { "添加到列表" } else { "保存修改" },
        SMALL_SIZE,
        desktop_c(255, 255, 255),
      )
      cy += 44.0
    } else {
      // ---- 提供商 / 模型卡片（按供应商分组）----
      let configured_count = Ref(0)
      let inherited_count = Ref(0)
      for m in sd.models {
        if desktop_model_field(m, "api_key") != "" {
          configured_count.val = configured_count.val + 1
        } else if ctx.ui.val.api_key != "" || ctx.fallback_key != "" {
          inherited_count.val = inherited_count.val + 1
        }
      }
      e.text(
        desktop_rect(inner_l, cy, inner_w - 180.0, 18.0),
        "模型与提供商 · \{sd.models.length()} 个模型",
        12.0,
        theme.fg,
      )
      e.text(
        desktop_rect(inner_l, cy + 19.0, inner_w - 180.0, 16.0),
        "\{configured_count.val} 个使用独立 Key · \{inherited_count.val} 个跟随全局 Key · 点击模型行切换当前模型",
        10.0,
        theme.dim,
      )
      let add_w = 116.0
      add_rect = desktop_rect(inner_l + inner_w - add_w, cy + 2.0, add_w, 30.0)
      let add_hover = pt_in(add_rect, hp0)
      e.quad(
        add_rect,
        if add_hover { theme.header } else { theme.accent },
      )
      e.text(
        desktop_rect(add_rect.left() + 14.0, cy + 9.0, add_w - 18.0, 18.0),
        "＋ 添加提供商",
        11.0,
        desktop_c(255, 255, 255),
      )
      cy += 36.0
      let groups = desktop_provider_groups(sd.models)
      if groups.length() == 0 {
        e.text(
          desktop_rect(inner_l, cy, inner_w, 36.0),
          "（暂无模型，点击右上角「＋ 添加提供商」开始配置）",
          11.0,
          theme.dim,
        )
        cy += 44.0
      } else {
        for g in groups {
          let provider = g.name
          // 代表条目：组内当前选中的模型，否则取第一条（端点 / Key 状态取它）
          let mut rep_idx = g.indices[0]
          for mi in g.indices {
            if desktop_model_display(sd.models[mi]) == sd.model {
              rep_idx = mi
            }
          }
          let rep_model = sd.models[rep_idx]
          let rep_key = desktop_model_field(rep_model, "api_key")
          let inherited = rep_key == "" && (ctx.ui.val.api_key != "" || ctx.fallback_key != "")
          let status_txt = if rep_key != "" {
            "已配置 Key"
          } else if inherited {
            "跟随全局 Key"
          } else {
            "未配置 Key"
          }
          let status_col = if rep_key != "" {
            desktop_c(22, 163, 74)
          } else if inherited {
            theme.sys
          } else {
            desktop_c(220, 38, 38)
          }
          let fetch_here = sd.fetch_open && sd.fetch_provider == provider
          let fetch_rows_total = if fetch_here { sd.fetch_ids.length() } else { 0 }
          let card_h = desktop_provider_card_height(
            g.indices.length(),
            fetch_here,
            fetch_rows_total,
          )
          let card_top = cy
          let card = desktop_rect(inner_l, card_top, inner_w, card_h)
          let mut group_selected = false
          for mi in g.indices {
            if desktop_model_display(sd.models[mi]) == sd.model {
              group_selected = true
            }
          }
          e.quad(card, theme.input_box)
          e.quad(
            desktop_rect(inner_l, card_top, 3.0, card_h),
            if group_selected { theme.accent } else { theme.border },
          )
          // ---- 卡片头部：供应商 tile / 名称 / 状态点 + 编辑 / 删除 ----
          let hy = card_top + 8.0
          let tile = desktop_rect(inner_l + 12.0, hy + 4.0, 26.0, 26.0)
          e.quad(tile, if group_selected { theme.accent } else { theme.panel })
          let initial = if provider != "" {
            @mooncoder.js_substr(provider, 0, 1)
          } else {
            "M"
          }
          e.text(
            desktop_rect(tile.left() + 8.0, hy + 9.0, 16.0, 16.0),
            initial,
            12.0,
            if group_selected { desktop_c(255, 255, 255) } else { theme.header },
          )
          e.text(
            desktop_rect(tile.right() + 8.0, hy + 3.0, inner_w - 220.0, 18.0),
            provider,
            SMALL_SIZE,
            theme.fg,
          )
          let pname_w = desktop_text_width(provider, SMALL_SIZE)
          let dot_x = (tile.right() + 16.0 + pname_w + 6.0).clamp(
            min=tile.right() + 12.0,
            max=inner_l + inner_w - 180.0,
          )
          e.quad(desktop_rect(dot_x, hy + 11.0, 6.0, 6.0), status_col)
          e.text(
            desktop_rect(dot_x + 10.0, hy + 5.0, 90.0, 16.0),
            status_txt,
            9.5,
            status_col,
          )
          let pedit_r = desktop_rect(inner_l + inner_w - 112.0, hy + 3.0, 48.0, 24.0)
          let pdel_r = desktop_rect(inner_l + inner_w - 58.0, hy + 3.0, 48.0, 24.0)
          let peh = pt_in(pedit_r, hp0)
          e.quad(pedit_r, if peh { theme.header } else { theme.border })
          e.text(
            desktop_rect(pedit_r.left() + 10.0, hy + 8.0, 34.0, 16.0),
            "编辑",
            11.0,
            if peh { desktop_c(255, 255, 255) } else { theme.fg },
          )
          let pdh = pt_in(pdel_r, hp0)
          e.quad(pdel_r, if pdh { theme.danger } else { theme.border })
          e.text(
            desktop_rect(pdel_r.left() + 10.0, hy + 8.0, 34.0, 16.0),
            "删除",
            11.0,
            if pdh { desktop_c(255, 255, 255) } else { theme.danger },
          )
          card_edit_rects.push((rep_idx, pedit_r))
          provider_del_rects.push((provider, pdel_r))
          // ---- API 密钥行 ----
          let ky = card_top + 42.0
          e.quad(
            desktop_rect(inner_l + 12.0, ky, inner_w - 24.0, 26.0),
            theme.msg_user_bg,
          )
          e.text(
            desktop_rect(inner_l + 22.0, ky + 5.0, 64.0, 16.0),
            "API 密钥",
            10.0,
            theme.dim,
          )
          let key_txt = if rep_key != "" {
            desktop_mask_key(rep_key)
          } else if inherited {
            "跟随全局 Key"
          } else {
            "未配置（点模型「编辑」填写）"
          }
          e.text(
            desktop_rect(inner_l + 90.0, ky + 5.0, inner_w - 116.0, 16.0),
            key_txt,
            10.0,
            if rep_key != "" { theme.fg } else { theme.dim },
          )
          // ---- 模型列表头：数量 + 获取可用模型 ----
          let mh = card_top + 72.0
          e.text(
            desktop_rect(inner_l + 14.0, mh + 7.0, 140.0, 16.0),
            "模型 · \{g.indices.length()} 个",
            11.0,
            theme.dim,
          )
          let fetch_w = 116.0
          let fetch_r = desktop_rect(
            inner_l + inner_w - 12.0 - fetch_w,
            mh + 2.0,
            fetch_w,
            26.0,
          )
          let fetching_here = sd.fetch_loading && sd.fetch_provider == provider
          let fetch_hover = pt_in(fetch_r, hp0)
          e.quad(
            fetch_r,
            if fetching_here {
              theme.msg_user_bg
            } else if fetch_hover {
              theme.header
            } else {
              theme.border
            },
          )
          e.text(
            desktop_rect(fetch_r.left() + 12.0, mh + 8.0, fetch_w - 16.0, 16.0),
            if fetching_here { "获取中…" } else { "获取可用模型" },
            10.5,
            if fetching_here {
              theme.dim
            } else if fetch_hover {
              desktop_c(255, 255, 255)
            } else {
              theme.accent
            },
          )
          fetch_rects.push((provider, fetch_r))
          // ---- 模型行：选择 / 编辑 / 删除 ----
          let mut my = card_top + 104.0
          for mi in g.indices {
            let m = sd.models[mi]
            let m_name = desktop_model_display(m)
            let m_base = desktop_model_field(m, "base_url")
            let m_key = desktop_model_field(m, "api_key")
            let m_model = desktop_model_field(m, "model")
            let selected = m_name == sd.model
            let r = desktop_rect(inner_l + 10.0, my + 2.0, inner_w - 20.0, 46.0)
            let edit_r = desktop_rect(r.right() - 108.0, my + 13.0, 48.0, 24.0)
            let del_r = desktop_rect(r.right() - 54.0, my + 13.0, 48.0, 24.0)
            let hovered = pt_in(r, hp0)
            e.quad(
              r,
              if selected {
                theme.msg_ai_bg
              } else if hovered {
                theme.msg_user_bg
              } else {
                theme.input_box
              },
            )
            if selected {
              e.quad(desktop_rect(r.left(), r.top(), 3.0, 46.0), theme.accent)
            }
            let dot_col = if m_key != "" {
              desktop_c(22, 163, 74)
            } else if ctx.ui.val.api_key != "" || ctx.fallback_key != "" {
              theme.sys
            } else {
              desktop_c(220, 38, 38)
            }
            e.quad(desktop_rect(r.left() + 10.0, my + 22.0, 6.0, 6.0), dot_col)
            e.text(
              desktop_rect(r.left() + 24.0, my + 7.0, inner_w - 250.0, 18.0),
              m_name,
              SMALL_SIZE,
              if selected { theme.header } else { theme.fg },
            )
            let sub = if m_model != "" && m_model != m_name {
              m_model + "  ·  " + (if m_base == "" { "全局端点" } else { m_base })
            } else if m_base != "" {
              m_base
            } else {
              "使用全局端点"
            }
            e.text(
              desktop_rect(r.left() + 24.0, my + 25.0, inner_w - 250.0, 14.0),
              sub,
              9.5,
              theme.dim,
            )
            if selected {
              e.text(
                desktop_rect(edit_r.left() - 72.0, my + 17.0, 66.0, 16.0),
                "● 当前使用",
                9.5,
                theme.accent,
              )
            }
            let eh = pt_in(edit_r, hp0)
            e.quad(edit_r, if eh { theme.header } else { theme.border })
            e.text(
              desktop_rect(edit_r.left() + 10.0, my + 17.0, 34.0, 16.0),
              "编辑",
              11.0,
              if eh { desktop_c(255, 255, 255) } else { theme.fg },
            )
            let dh = pt_in(del_r, hp0)
            e.quad(del_r, if dh { theme.danger } else { theme.border })
            e.text(
              desktop_rect(del_r.left() + 10.0, my + 17.0, 34.0, 16.0),
              "删除",
              11.0,
              if dh { desktop_c(255, 255, 255) } else { theme.danger },
            )
            model_rects.push((mi, r))
            card_edit_rects.push((mi, edit_r))
            model_del_rects.push((mi, del_r))
            my += 50.0
          }
          // ---- 该供应商的内嵌「获取可用模型」结果面板 ----
          if fetch_here {
            let fy = my + 12.0
            let rows_total = sd.fetch_ids.length()
            let rows_visible = rows_total.clamp(min=1, max=8)
            let panel_h = desktop_settings_fetch_panel_height(rows_total)
            e.quad(
              desktop_rect(inner_l + 10.0, fy, inner_w - 20.0, panel_h),
              theme.msg_user_bg,
            )
            e.quad(
              desktop_rect(inner_l + 10.0, fy, 3.0, panel_h),
              if sd.fetch_loading { theme.border } else { theme.accent },
            )
            let head = if sd.fetch_loading {
              "获取可用模型 · 正在请求 \{sd.fetch_base}/models …"
            } else if rows_total > 0 {
              "获取可用模型 · \{sd.fetch_provider} · 共 \{rows_total} 个" +
              (if rows_total > 8 { "（显示前 8 个，其余已自动勾选）" } else { "" })
            } else {
              "获取可用模型 · \{sd.fetch_provider} · 未获取到模型"
            }
            e.text(
              desktop_rect(inner_l + 24.0, fy + 10.0, inner_w - 48.0, 18.0),
              head,
              11.0,
              theme.fg,
            )
            if sd.fetch_loading || rows_total == 0 {
              let msg = if sd.fetch_loading {
                "正在连接 \{sd.fetch_base}，请稍候…"
              } else if sd.fetch_note != "" {
                "失败原因：\{sd.fetch_note}"
              } else {
                "接口没有返回任何模型"
              }
              e.text(
                desktop_rect(inner_l + 24.0, fy + 46.0, inner_w - 60.0, 18.0),
                msg,
                10.5,
                if sd.fetch_loading { theme.dim } else { theme.danger },
              )
            } else {
              let show = rows_total.clamp(min=1, max=8)
              let mut ry = fy + 40.0
              for i in 0..<show {
                let rr = desktop_rect(inner_l + 22.0, ry, inner_w - 44.0, 28.0)
                let on = i < sd.fetch_checked.length() && sd.fetch_checked[i]
                if pt_in(rr, hp0) {
                  e.quad(rr, theme.border)
                }
                let box = desktop_rect(rr.left() + 6.0, ry + 6.0, 16.0, 16.0)
                e.quad(box, if on { theme.accent } else { theme.input_box })
                if on {
                  e.text(
                    desktop_rect(box.left() + 4.0, ry + 7.0, 12.0, 14.0),
                    "✓",
                    10.0,
                    desktop_c(255, 255, 255),
                  )
                }
                let nm = if i < sd.fetch_names.length() && sd.fetch_names[i] != "" {
                  sd.fetch_names[i]
                } else {
                  sd.fetch_ids[i]
                }
                e.text(
                  desktop_rect(rr.left() + 30.0, ry + 5.0, inner_w - 290.0, 18.0),
                  nm,
                  11.0,
                  if on { theme.fg } else { theme.dim },
                )
                e.text(
                  desktop_rect(rr.left() + inner_w - 250.0, ry + 6.0, 200.0, 16.0),
                  sd.fetch_ids[i],
                  9.5,
                  theme.dim,
                )
                fetch_item_rects.push((i, rr))
                ry += 32.0
              }
            }
            let btn_y = fy + 40.0 + rows_visible.to_double() * 32.0 + 4.0
            let add_sel_w = 140.0
            let close_w = 80.0
            fetch_all_rect = desktop_rect(
              inner_l + inner_w - add_sel_w - 24.0,
              btn_y,
              add_sel_w,
              30.0,
            )
            fetch_close_rect = desktop_rect(
              fetch_all_rect.left() - 8.0 - close_w,
              btn_y,
              close_w,
              30.0,
            )
            let mut picked = 0
            for c in sd.fetch_checked {
              if c {
                picked += 1
              }
            }
            let can_add = rows_total > 0 && !sd.fetch_loading
            let all_hover = can_add && pt_in(fetch_all_rect, hp0)
            e.quad(
              fetch_all_rect,
              if !can_add {
                theme.input_box
              } else if all_hover {
                theme.header
              } else {
                theme.accent
              },
            )
            e.text(
              desktop_rect(
                fetch_all_rect.left() + 18.0,
                btn_y + 7.0,
                add_sel_w - 24.0,
                18.0,
              ),
              "添加所选 (\{picked})",
              11.0,
              if !can_add { theme.dim } else { desktop_c(255, 255, 255) },
            )
            e.quad(
              fetch_close_rect,
              if pt_in(fetch_close_rect, hp0) { theme.border } else { theme.msg_ai_bg },
            )
            e.text(
              desktop_rect(
                fetch_close_rect.left() + 22.0,
                btn_y + 7.0,
                close_w - 26.0,
                18.0,
              ),
              "关闭",
              11.0,
              theme.fg,
            )
          }
          cy += card_h + 10.0
        }
      }
      e.text(
        desktop_rect(inner_l, cy + 4.0, inner_w, 18.0),
        "提示：编辑里可以改 Key / 端点；删除后不会影响其他条目。",
        10.0,
        theme.dim,
      )
      cy += 24.0
      let l1 = ctx.layout.val
      ctx.layout.val = {
        ..l1,
        settings_fetch_rects: fetch_rects,
        settings_provider_del_rects: provider_del_rects,
      }
    }
    }
    // ---- 权限分区（危险工具确认开关）----
    if sd.section == 2 {
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "危险操作确认",
        12.0,
        theme.dim,
      )
      e.text(
        desktop_rect(inner_l, cy + 17.0, inner_w, 14.0),
        "开启后，下列工具执行前会弹窗确认（可永久放行单个会话）；运行脚本与插件工具始终需确认。",
        10.0,
        theme.dim,
      )
      cy += 34.0
      let toggle_tools : Array[String] = ["run_command", "write_file"]
      let toggle_labels : Array[String] = ["执行命令 (run_command)", "写入文件 (write_file)"]
      let toggle_rects : Array[(String, @primitives.Rect)] = []
      for ti, t in toggle_tools {
        let tr = desktop_rect(inner_l, cy, inner_w, 36.0)
        let th = pt_in(tr, hp0)
        let mut on = false
        for d in sd.dangerous {
          if d == t {
            on = true
          }
        }
        if th {
          e.quad(tr, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(inner_l + 10.0, cy + 9.0, inner_w - 120.0, 18.0),
          toggle_labels[ti],
          SMALL_SIZE,
          theme.fg,
        )
        // 开关（36x18 圆角矩形模拟）
        let sw = desktop_rect(inner_l + inner_w - 56.0, cy + 9.0, 36.0, 18.0)
        e.quad(sw, if on { theme.accent } else { theme.border })
        e.quad(
          desktop_rect(
            if on { sw.left() + 19.0 } else { sw.left() + 2.0 },
            cy + 11.0,
            14.0,
            14.0,
          ),
          desktop_c(255, 255, 255),
        )
        e.text(
          desktop_rect(sw.left() - 60.0, cy + 9.0, 56.0, 18.0),
          if on { "需确认" } else { "免确认" },
          10.0,
          if on { theme.sys } else { theme.dim },
        )
        toggle_rects.push((t, tr))
        cy += 36.0
      }
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_toggle_rects: toggle_rects,
      }
      // ---- 权限规则：列表（空态）+ 输入行 + 提示 ----
      cy += 14.0
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "权限规则",
        12.0,
        theme.dim,
      )
      e.text(
        desktop_rect(inner_l, cy + 17.0, inner_w, 14.0),
        "按顺序匹配，最后命中生效 · 格式：allow|ask|deny <tool> <pattern>",
        10.0,
        theme.dim,
      )
      e.text(
        desktop_rect(inner_l, cy + 33.0, inner_w, 14.0),
        "pattern 留空表示匹配所有参数；例：deny run_command rd /s",
        10.0,
        theme.dim,
      )
      cy += 52.0
      if sd.permission_rules.length() == 0 {
        let r = desktop_rect(inner_l, cy, inner_w, 30.0)
        e.quad(r, theme.input_box)
        e.text(
          desktop_rect(inner_l + 12.0, cy + 7.0, inner_w - 24.0, 16.0),
          "尚未配置权限规则",
          10.5,
          theme.dim,
        )
      } else {
        for ri, rule_text in sd.permission_rules {
          let r = desktop_rect(inner_l, cy, inner_w, 30.0)
          let rh = pt_in(r, hp0)
          e.quad(r, if rh { theme.msg_user_bg } else { theme.input_box })
          let shown = if rule_text.length() > 80 {
            @mooncoder.js_substr(rule_text, 0, 80) + "…"
          } else {
            rule_text
          }
          let del_r = desktop_rect(inner_l + inner_w - 12.0 - 50.0, cy + 4.0, 50.0, 22.0)
          e.text(
            desktop_rect(inner_l + 12.0, cy + 7.0, inner_w - 12.0 - 12.0 - 58.0, 16.0),
            shown,
            10.5,
            theme.fg,
          )
          let dh = pt_in(del_r, hp0)
          e.quad(del_r, if dh { theme.danger } else { theme.border })
          e.text(
            desktop_rect(del_r.left() + 9.0, cy + 7.0, 36.0, 16.0),
            "删除",
            10.5,
            if dh { desktop_c(255, 255, 255) } else { theme.danger },
          )
          rule_del_rects.push((ri, del_r))
          cy += 34.0
        }
      }
      if sd.permission_rules.length() == 0 {
        cy += 34.0
      }
      let rule_input_rect = desktop_rect(inner_l, cy, inner_w - 84.0 - 8.0, 34.0)
      field_rects.push((4, rule_input_rect))
      e.input_field(
        rule_input_rect,
        sd.permission_rule_input,
        sd.permission_rule_input,
        sd.field_caret,
        sd.field_anchor,
        sd.field == 4,
        "allow|ask|deny <tool> <pattern>",
        SMALL_SIZE,
      )
      rule_add_rect = desktop_rect(inner_l + inner_w - 84.0, cy, 84.0, 34.0)
      let rah = pt_in(rule_add_rect, hp0)
      e.quad(rule_add_rect, if rah { theme.header } else { theme.accent })
      e.text(
        desktop_rect(rule_add_rect.left() + 12.0, cy + 8.0, 68.0, 18.0),
        "添加规则",
        11.0,
        desktop_c(255, 255, 255),
      )
      cy += 44.0
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "保存后生效；组织 Policies（policies.json）只能追加 ask / deny，allow 会被忽略。",
        10.0,
        theme.dim,
      )
      cy += 18.0
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_rule_del_rects: rule_del_rects,
        settings_rule_add_rect: rule_add_rect,
      }
    }
    // ---- 插件分区 ----
    if sd.section == 3 {
      let base = desktop_plugin_base(ctx)
      e.text(
        desktop_rect(inner_l, cy, inner_w, 20.0),
        "插件",
        12.0,
        theme.dim,
      )
      e.text(
        desktop_rect(inner_l, cy + 19.0, inner_w, 14.0),
        "在 \{desktop_join_path(base, "plugins")} 放置 plugin.json 即可接入自定义工具与搜索后端（保存后生效）",
        10.0,
        theme.dim,
      )
      cy += 42.0
      let bw = 100.0
      let reload_r = desktop_rect(inner_l, cy, bw, 30.0)
      let open_r = desktop_rect(inner_l + bw + 8.0, cy, bw, 30.0)
      let sample_r = desktop_rect(inner_l + (bw + 8.0) * 2.0, cy, bw, 30.0)
      for item in [(reload_r, "重新扫描"), (open_r, "打开目录"), (sample_r, "创建示例")] {
        let (r, label) = item
        let h = pt_in(r, hp0)
        e.quad(r, if h { theme.header } else { theme.msg_user_bg })
        e.text(
          desktop_rect(r.left() + 16.0, cy + 7.0, bw - 20.0, 18.0),
          label,
          10.5,
          if h { desktop_c(255, 255, 255) } else { theme.fg },
        )
      }
      cy += 40.0
      let plugin_toggle_rects : Array[(Int, @primitives.Rect)] = []
      let plugins = ctx.plugins.val
      let plugin_list_top = cy
      if plugins.length() == 0 {
        let r = desktop_rect(inner_l, cy, inner_w, 46.0)
        e.quad(r, theme.input_box)
        e.text(
          desktop_rect(inner_l + 12.0, cy + 8.0, inner_w - 24.0, 16.0),
          "尚未发现插件。点「创建示例」生成 \{desktop_join_path("plugins", "hello")}，或参考 \{desktop_join_path("plugins", "README.md")}。",
          10.5,
          theme.dim,
        )
        e.text(
          desktop_rect(inner_l + 12.0, cy + 26.0, inner_w - 24.0, 14.0),
          "插件工具会以 plugin_<插件>_<工具> 的名字提供给模型；搜索后端会追加到 web_search 的 auto 回退链末尾。",
          9.5,
          theme.dim,
        )
        cy += 56.0
      } else {
        let max_visible = 6
        let total = plugins.length()
        let start = sd.list_scroll.clamp(min=0, max=(total - 1).clamp(min=0, max=10000))
        let end = (start + max_visible).clamp(min=0, max=total)
        for pi in start..<end {
          let p = plugins[pi]
          let on = p.enabled() && !@plugin.is_disabled(sd.plugin_disabled, p.name())
          let r = desktop_rect(inner_l, cy, inner_w, 52.0)
          let h = pt_in(r, hp0)
          e.quad(r, if h { theme.msg_user_bg } else { theme.input_box })
          e.quad(
            desktop_rect(r.left(), r.top(), 3.0, 52.0),
            if on { theme.accent } else { theme.border },
          )
          e.text(
            desktop_rect(inner_l + 12.0, cy + 6.0, inner_w - 120.0, 16.0),
            p.name() + "  v" + p.version(),
            11.0,
            if on { theme.fg } else { theme.dim },
          )
          let tnames = StringBuilder()
          let ptools = p.tools()
          for ti, t in ptools {
            if ti > 0 {
              tnames.write_string(", ")
            }
            if ti >= 3 {
              tnames.write_string("…")
              break
            }
            tnames.write_string(t.name())
          }
          let pproviders = p.search_providers()
          if ptools.length() == 0 && pproviders.length() > 0 {
            for si, sp in pproviders {
              if si > 0 {
                tnames.write_string(", ")
              }
              if si >= 3 {
                tnames.write_string("…")
                break
              }
              tnames.write_string(sp.name())
            }
          }
          let provider_part = if pproviders.length() > 0 {
            " · " + pproviders.length().to_string() + " 个搜索后端"
          } else {
            ""
          }
          let sub = if p.description() != "" {
            p.description() +
            " · " +
            ptools.length().to_string() +
            " 个工具" +
            provider_part
          } else {
            ptools.length().to_string() +
            " 个工具" +
            provider_part +
            " · " +
            tnames.to_string()
          }
          e.text(
            desktop_rect(inner_l + 12.0, cy + 24.0, inner_w - 130.0, 14.0),
            sub,
            9.5,
            theme.dim,
          )
          e.text(
            desktop_rect(inner_l + 12.0, cy + 38.0, inner_w - 130.0, 12.0),
            tnames.to_string(),
            9.0,
            theme.dim,
          )
          e.text(
            desktop_rect(inner_l + inner_w - 118.0, cy + 18.0, 52.0, 16.0),
            if on { "已启用" } else { "已禁用" },
            10.0,
            if on { theme.sys } else { theme.dim },
          )
          let sw = desktop_rect(inner_l + inner_w - 58.0, cy + 18.0, 36.0, 18.0)
          e.quad(sw, if on { theme.accent } else { theme.border })
          e.quad(
            desktop_rect(
              if on { sw.left() + 19.0 } else { sw.left() + 2.0 },
              cy + 20.0,
              14.0,
              14.0,
            ),
            desktop_c(255, 255, 255),
          )
          plugin_toggle_rects.push((pi, r))
          cy += 56.0
        }
        if total > max_visible {
          e.text(
            desktop_rect(inner_l, cy + 2.0, inner_w, 16.0),
            "滚轮查看更多 · \{start + 1}–\{end} / \{total}",
            9.5,
            theme.dim,
          )
          cy += 20.0
        }
      }
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_plugin_toggle_rects: plugin_toggle_rects,
        settings_plugin_reload_rect: reload_r,
        settings_plugin_open_rect: open_r,
        settings_plugin_sample_rect: sample_r,
        settings_list_rect: desktop_rect(
          inner_l,
          plugin_list_top,
          inner_w,
          (cy - plugin_list_top).clamp(min=0.0, max=100000.0),
        ),
      }
    }
    // ---- 协作分区 ----
    if sd.section == 4 {
      e.text(
        desktop_rect(inner_l, cy, inner_w, 20.0),
        "多 Agent 协同",
        12.0,
        theme.dim,
      )
      e.text(
        desktop_rect(inner_l, cy + 19.0, inner_w, 14.0),
        "规划 → 执行 → 验证/修复 → 审查；各角色使用独立系统提示，共享目标与阶段输出。",
        10.0,
        theme.dim,
      )
      cy += 30.0
      let mode_rects : Array[(String, @primitives.Rect)] = []
      let mut exec_minus_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let mut exec_plus_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let mut rounds_minus_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let mut rounds_plus_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let mut planner_minus_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let mut planner_plus_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let mut tool_minus_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let mut tool_plus_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
      let modes : Array[(String, String, Bool, String)] = [
        ("multi_agent", "多 Agent 协同", sd.multi_agent, "由模型判断：简单问答直接回复，任务走协作流水线"),
        ("auto_verify", "自动测试验证", sd.auto_verify, "运行项目构建/测试，失败回灌修复"),
      ]
      for m in modes {
        let (key, label, on, desc) = m
        let r = desktop_rect(inner_l, cy, inner_w, 48.0)
        let h = pt_in(r, hp0)
        if h {
          e.quad(r, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(inner_l + 8.0, cy + 6.0, inner_w - 100.0, 16.0),
          label,
          11.0,
          theme.fg,
        )
        e.text(
          desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 100.0, 14.0),
          desc,
          9.5,
          theme.dim,
        )
        let sw = desktop_rect(inner_l + inner_w - 56.0, cy + 15.0, 36.0, 18.0)
        e.quad(sw, if on { theme.accent } else { theme.border })
        e.quad(
          desktop_rect(
            if on { sw.left() + 19.0 } else { sw.left() + 2.0 },
            cy + 17.0,
            14.0,
            14.0,
          ),
          desktop_c(255, 255, 255),
        )
        mode_rects.push((key, r))
        cy += 52.0
      }
      // 执行者上限 / 修复轮数 步进器（仅多 Agent 开启时有意义，但始终可调）
      e.text(
        desktop_rect(inner_l, cy + 6.0, inner_w - 130.0, 16.0),
        "执行者上限",
        11.0,
        theme.fg,
      )
      e.text(
        desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 130.0, 14.0),
        "按规划者拆出的独立任务数分配，最多不超过此值（默认 CPU 核数）",
        9.5,
        theme.dim,
      )
      let exec_minus = desktop_rect(inner_l + inner_w - 96.0, cy + 12.0, 28.0, 24.0)
      let exec_plus = desktop_rect(inner_l + inner_w - 40.0, cy + 12.0, 28.0, 24.0)
      e.quad(desktop_rect(exec_minus.left() - 1.0, exec_minus.top() - 1.0, 30.0, 26.0), theme.border)
      e.quad(exec_minus, if sd.executors <= 1 { theme.msg_user_bg } else if pt_in(exec_minus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(exec_minus.left() + 8.0, cy + 17.0, 14.0, 16.0), "−", 12.0, if sd.executors <= 1 { theme.dim } else { theme.fg })
      e.text(desktop_rect(inner_l + inner_w - 64.0, cy + 17.0, 24.0, 16.0), sd.executors.to_string(), 11.0, theme.header)
      e.quad(desktop_rect(exec_plus.left() - 1.0, exec_plus.top() - 1.0, 30.0, 26.0), theme.border)
      e.quad(exec_plus, if sd.executors >= 8 { theme.msg_user_bg } else if pt_in(exec_plus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(exec_plus.left() + 8.0, cy + 17.0, 14.0, 16.0), "＋", 12.0, if sd.executors >= 8 { theme.dim } else { theme.fg })
      exec_minus_rect = exec_minus
      exec_plus_rect = exec_plus
      cy += 52.0
      e.text(
        desktop_rect(inner_l, cy + 6.0, inner_w - 130.0, 16.0),
        "修复/循环轮数",
        11.0,
        theme.fg,
      )
      e.text(
        desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 130.0, 14.0),
        "验证失败后自动回灌修复的最大轮数",
        9.5,
        theme.dim,
      )
      let rounds_minus = desktop_rect(inner_l + inner_w - 96.0, cy + 12.0, 28.0, 24.0)
      let rounds_plus = desktop_rect(inner_l + inner_w - 40.0, cy + 12.0, 28.0, 24.0)
      e.quad(desktop_rect(rounds_minus.left() - 1.0, rounds_minus.top() - 1.0, 30.0, 26.0), theme.border)
      e.quad(rounds_minus, if sd.max_fix_rounds <= 0 { theme.msg_user_bg } else if pt_in(rounds_minus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(rounds_minus.left() + 8.0, cy + 17.0, 14.0, 16.0), "−", 12.0, if sd.max_fix_rounds <= 0 { theme.dim } else { theme.fg })
      e.text(desktop_rect(inner_l + inner_w - 64.0, cy + 17.0, 24.0, 16.0), sd.max_fix_rounds.to_string(), 11.0, theme.header)
      e.quad(desktop_rect(rounds_plus.left() - 1.0, rounds_plus.top() - 1.0, 30.0, 26.0), theme.border)
      e.quad(rounds_plus, if sd.max_fix_rounds >= 5 { theme.msg_user_bg } else if pt_in(rounds_plus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(rounds_plus.left() + 8.0, cy + 17.0, 14.0, 16.0), "＋", 12.0, if sd.max_fix_rounds >= 5 { theme.dim } else { theme.fg })
      rounds_minus_rect = rounds_minus
      rounds_plus_rect = rounds_plus
      cy += 52.0
      // 规划工具轮次
      e.text(
        desktop_rect(inner_l, cy + 6.0, inner_w - 130.0, 16.0),
        "规划工具轮次",
        11.0,
        theme.fg,
      )
      e.text(
        desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 130.0, 14.0),
        "规划者最多调研多少轮；达到后强制直接输出计划",
        9.5,
        theme.dim,
      )
      let planner_minus = desktop_rect(inner_l + inner_w - 96.0, cy + 12.0, 28.0, 24.0)
      let planner_plus = desktop_rect(inner_l + inner_w - 40.0, cy + 12.0, 28.0, 24.0)
      e.quad(desktop_rect(planner_minus.left() - 1.0, planner_minus.top() - 1.0, 30.0, 26.0), theme.border)
      e.quad(planner_minus, if sd.planner_tool_rounds <= 0 { theme.msg_user_bg } else if pt_in(planner_minus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(planner_minus.left() + 8.0, cy + 17.0, 14.0, 16.0), "−", 12.0, if sd.planner_tool_rounds <= 0 { theme.dim } else { theme.fg })
      e.text(desktop_rect(inner_l + inner_w - 64.0, cy + 17.0, 24.0, 16.0), if sd.planner_tool_rounds <= 0 { "∞" } else { sd.planner_tool_rounds.to_string() }, 11.0, theme.header)
      e.quad(desktop_rect(planner_plus.left() - 1.0, planner_plus.top() - 1.0, 30.0, 26.0), theme.border)
      e.quad(planner_plus, if sd.planner_tool_rounds >= 64 { theme.msg_user_bg } else if pt_in(planner_plus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(planner_plus.left() + 8.0, cy + 17.0, 14.0, 16.0), "＋", 12.0, if sd.planner_tool_rounds >= 64 { theme.dim } else { theme.fg })
      planner_minus_rect = planner_minus
      planner_plus_rect = planner_plus
      cy += 52.0
      // 单回合工具轮次上限
      e.text(
        desktop_rect(inner_l, cy + 6.0, inner_w - 130.0, 16.0),
        "工具轮次上限",
        11.0,
        theme.fg,
      )
      e.text(
        desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 130.0, 14.0),
        "单 Agent 与执行阶段每次响应的最大工具调用轮数（0 = 不限制 ∞）",
        9.5,
        theme.dim,
      )
      let tool_minus = desktop_rect(inner_l + inner_w - 96.0, cy + 12.0, 28.0, 24.0)
      let tool_plus = desktop_rect(inner_l + inner_w - 40.0, cy + 12.0, 28.0, 24.0)
      e.quad(desktop_rect(tool_minus.left() - 1.0, tool_minus.top() - 1.0, 30.0, 26.0), theme.border)
      e.quad(tool_minus, if sd.tool_rounds <= 0 { theme.msg_user_bg } else if pt_in(tool_minus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(tool_minus.left() + 8.0, cy + 17.0, 14.0, 16.0), "−", 12.0, if sd.tool_rounds <= 0 { theme.dim } else { theme.fg })
      e.text(desktop_rect(inner_l + inner_w - 64.0, cy + 17.0, 30.0, 16.0), if sd.tool_rounds <= 0 { "∞" } else { sd.tool_rounds.to_string() }, 11.0, theme.header)
      e.quad(desktop_rect(tool_plus.left() - 1.0, tool_plus.top() - 1.0, 30.0, 26.0), theme.border)
      e.quad(tool_plus, if sd.tool_rounds >= 200 { theme.msg_user_bg } else if pt_in(tool_plus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(tool_plus.left() + 8.0, cy + 17.0, 14.0, 16.0), "＋", 12.0, if sd.tool_rounds >= 200 { theme.dim } else { theme.fg })
      tool_minus_rect = tool_minus
      tool_plus_rect = tool_plus
      cy += 52.0
      e.text(
        desktop_rect(inner_l, cy + 4.0, inner_w, 16.0),
        "提示：/verify 可单独对当前工作目录运行构建与测试；/collab on|off 快速切换协同模式。",
        9.5,
        theme.dim,
      )
      cy += 26.0
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_mode_toggle_rects: mode_rects,
        settings_exec_minus_rect: exec_minus_rect,
        settings_exec_plus_rect: exec_plus_rect,
        settings_rounds_minus_rect: rounds_minus_rect,
        settings_rounds_plus_rect: rounds_plus_rect,
        settings_planner_minus_rect: planner_minus_rect,
        settings_planner_plus_rect: planner_plus_rect,
        settings_tool_minus_rect: tool_minus_rect,
        settings_tool_plus_rect: tool_plus_rect,
      }
    }
    if sd.section == 6 {
      // 会话分区：全部由 desktop_context_specs() 驱动。
      // 新增一项设置只需在表里加一行，这里不再出现任何具体字段名。
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "会话",
        12.0,
        theme.dim,
      )
      e.text(
        desktop_rect(inner_l, cy + 18.0, inner_w, 14.0),
        "超长会话把早期消息折叠为摘要，避免请求超限；原始记录始终保留。",
        10.0,
        theme.dim,
      )
      cy += 30.0
      let ctx_toggle : Array[(String, @primitives.Rect)] = []
      let step_rects : Array[(String, Int, @primitives.Rect)] = []
      for spec in desktop_context_specs() {
        match spec.kind {
          Toggle => {
            let on = desktop_ctx_bool(sd.context, spec.key)
            let tr = desktop_rect(inner_l, cy, inner_w, 48.0)
            if pt_in(tr, hp0) {
              e.quad(tr, theme.msg_user_bg)
            }
            e.text(
              desktop_rect(inner_l + 8.0, cy + 6.0, inner_w - 100.0, 16.0),
              spec.label,
              11.0,
              theme.fg,
            )
            e.text(
              desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 100.0, 14.0),
              spec.desc,
              9.5,
              theme.dim,
            )
            let tsw = desktop_rect(
              inner_l + inner_w - 56.0,
              cy + 15.0,
              36.0,
              18.0,
            )
            e.quad(tsw, if on { theme.accent } else { theme.border })
            e.quad(
              desktop_rect(
                if on { tsw.left() + 19.0 } else { tsw.left() + 2.0 },
                cy + 17.0,
                14.0,
                14.0,
              ),
              desktop_c(255, 255, 255),
            )
            ctx_toggle.push((spec.key, tr))
            cy += 52.0
          }
          Steps(lo~, hi~, ..) => {
            let val = desktop_ctx_int(sd.context, spec.key)
            e.text(
              desktop_rect(inner_l, cy + 6.0, inner_w - 130.0, 16.0),
              spec.label,
              11.0,
              theme.fg,
            )
            e.text(
              desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 130.0, 14.0),
              spec.desc,
              9.5,
              theme.dim,
            )
            let minus = desktop_rect(
              inner_l + inner_w - 110.0,
              cy + 12.0,
              28.0,
              24.0,
            )
            let plus = desktop_rect(
              inner_l + inner_w - 40.0,
              cy + 12.0,
              28.0,
              24.0,
            )
            e.quad(
              desktop_rect(minus.left() - 1.0, minus.top() - 1.0, 30.0, 26.0),
              theme.border,
            )
            e.quad(
              minus,
              if val <= lo {
                theme.msg_user_bg
              } else if pt_in(minus, hp0) {
                theme.msg_ai_bg
              } else {
                theme.panel
              },
            )
            e.text(
              desktop_rect(minus.left() + 8.0, cy + 17.0, 14.0, 16.0),
              "−",
              12.0,
              if val <= lo { theme.dim } else { theme.fg },
            )
            let vtxt = if val == 0 && spec.zero_label != "" {
              spec.zero_label
            } else {
              val.to_string()
            }
            e.text(
              desktop_rect(inner_l + inner_w - 78.0, cy + 17.0, 36.0, 16.0),
              vtxt,
              11.0,
              theme.header,
            )
            e.quad(
              desktop_rect(plus.left() - 1.0, plus.top() - 1.0, 30.0, 26.0),
              theme.border,
            )
            e.quad(
              plus,
              if val >= hi {
                theme.msg_user_bg
              } else if pt_in(plus, hp0) {
                theme.msg_ai_bg
              } else {
                theme.panel
              },
            )
            e.text(
              desktop_rect(plus.left() + 8.0, cy + 17.0, 14.0, 16.0),
              "＋",
              12.0,
              if val >= hi { theme.dim } else { theme.fg },
            )
            step_rects.push((spec.key, -1, minus))
            step_rects.push((spec.key, 1, plus))
            cy += 52.0
          }
          Choice(options~, labels~) => {
            let active = desktop_ctx_raw(sd.context, spec.key)
            e.text(
              desktop_rect(inner_l, cy + 6.0, inner_w - 150.0, 16.0),
              spec.label,
              11.0,
              theme.fg,
            )
            e.text(
              desktop_rect(inner_l + 8.0, cy + 24.0, inner_w - 160.0, 14.0),
              spec.desc,
              9.5,
              theme.dim,
            )
            let n = options.length()
            for k, opt in options {
              let r = desktop_rect(
                inner_l + inner_w - 58.0 * (n - k).to_double(),
                cy + 10.0,
                56.0,
                24.0,
              )
              let on = active == opt
              e.quad(
                desktop_rect(
                  r.left() - 1.0,
                  r.top() - 1.0,
                  r.size().width() + 2.0,
                  r.size().height() + 2.0,
                ),
                theme.border,
              )
              e.quad(
                r,
                if on {
                  theme.accent
                } else if pt_in(r, hp0) {
                  theme.msg_ai_bg
                } else {
                  theme.panel
                },
              )
              let label = if k < labels.length() { labels[k] } else { opt }
              e.text(
                desktop_rect(r.left() + 14.0, r.top() + 4.0, 40.0, 16.0),
                label,
                11.0,
                if on { desktop_c(255, 255, 255) } else { theme.fg },
              )
              ctx_toggle.push((spec.key + ":" + opt, r))
            }
            cy += 48.0
          }
        }
      }
      cy += 4.0
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_mode_toggle_rects: ctx_toggle,
        settings_context_step_rects: step_rects,
      }
    }
    if sd.section == 5 {
      // 集成分区：完全由 provider 元数据驱动，新增平台自动出现。
      let int_rects : Array[(String, @primitives.Rect)] = []
      for p in @clients.integration_providers() {
        // 标题 + 说明（含 id，便于工具调用时填写 platform 参数）
        e.text(
          desktop_rect(inner_l, cy, inner_w, 16.0),
          p.name,
          12.0,
          theme.dim,
        )
        e.text(
          desktop_rect(inner_l, cy + 16.0, inner_w, 14.0),
          p.summary + " · id: " + p.id,
          9.5,
          theme.dim,
        )
        cy += 30.0
        // 启用开关
        let on = desktop_draft_integration_enabled(sd, p.id)
        let r = desktop_rect(inner_l, cy, inner_w, 44.0)
        if pt_in(r, hp0) {
          e.quad(r, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(inner_l + 8.0, cy + 5.0, inner_w - 100.0, 16.0),
          "启用 " + p.name,
          11.0,
          theme.fg,
        )
        e.text(
          desktop_rect(inner_l + 8.0, cy + 23.0, inner_w - 100.0, 14.0),
          "保存后建立长连接；收到的消息由 agent 回复",
          9.5,
          theme.dim,
        )
        let sw = desktop_rect(inner_l + inner_w - 56.0, cy + 13.0, 36.0, 18.0)
        e.quad(sw, if on { theme.accent } else { theme.border })
        e.quad(
          desktop_rect(
            if on { sw.left() + 19.0 } else { sw.left() + 2.0 },
            cy + 15.0,
            14.0,
            14.0,
          ),
          desktop_c(255, 255, 255),
        )
        int_rects.push(("integration_enabled:" + p.id, r))
        cy += 48.0
        // 配置字段：宽面板两列排布。字段一多（泛微 6 项）单列会把整块内容顶出
        // 面板可视区（设置窗口没有滚动，panel_h 上限 = 窗口高 - 40）。
        let cols = if inner_w >= 520.0 { 2 } else { 1 }
        let col_gap = 12.0
        let col_w = (inner_w - col_gap * (cols - 1).to_double()) / cols.to_double()
        let mut fi = 0
        for f in p.fields {
          let fidx = desktop_integration_field_index(p.id, f.key)
          let value = desktop_draft_integration_value(sd, p.id, f.key)
          let col = fi % cols
          let row = fi / cols
          let fx = inner_l + col.to_double() * (col_w + col_gap)
          let fy = cy + row.to_double() * 54.0
          // 凭据字段：盘上是密文时输入框读成空（留空 = 不修改），所以这里
          // 用「已保存」占位 + 圆点表示“有值”，解不开则在标签上直接标红写明要重填。
          let stored_raw = desktop_ui_integration_value(ctx.ui.val, p.id, f.key)
          let has_saved = f.secret && @mooncoder.secret_is_sealed(stored_raw)
          let broken = f.secret &&
            g_secret_broken.val.get(p.id + "/" + f.key) is Some(_)
          e.text(
            desktop_rect(fx, fy, col_w, 14.0),
            if broken {
              f.label + "（无法解密，请重新输入）"
            } else {
              f.label
            },
            10.0,
            if broken {
              theme.danger
            } else {
              theme.dim
            },
          )
          let fr = desktop_rect(fx, fy + 16.0, col_w, 30.0)
          field_rects.push((fidx, fr))
          let display = if f.secret && sd.field != fidx && (has_saved || value != "") {
            "••••••••"
          } else {
            value
          }
          let hint = if broken {
            "无法解密 · 请重新输入"
          } else if f.secret && has_saved && value == "" {
            "已保存 · 留空则不修改"
          } else {
            f.hint
          }
          e.input_field(
            fr,
            display,
            value,
            sd.field_caret,
            sd.field_anchor,
            sd.field == fidx,
            hint,
            10.0,
          )
          fi = fi + 1
        }
        let field_rows = (p.fields.length() + cols - 1) / cols
        cy += field_rows.to_double() * 54.0
      }
      cy += 4.0
      e.text(
        desktop_rect(inner_l, cy, inner_w, 14.0),
        "凭据仅保存在本机；保存后立即连接，断线自动重连。",
        9.5,
        theme.dim,
      )
      cy += 34.0
      // 镜像开关：每个平台一行/自动换行
      e.text(
        desktop_rect(inner_l, cy + 7.0, 112.0, 16.0),
        "显示到会话列表",
        10.0,
        theme.dim,
      )
      let mirror_chip = fn(
        label : String,
        on : Bool,
        left : Double,
        top : Double,
      ) -> @primitives.Rect {
        let w = desktop_text_width(label, 10.0) + 34.0
        let r = desktop_rect(left, top + 1.0, w, 24.0)
        if pt_in(r, hp0) {
          e.quad(r, theme.msg_user_bg)
        }
        let box = desktop_rect(left + 6.0, top + 6.0, 14.0, 14.0)
        e.quad(box, if on { theme.accent } else { theme.border })
        if on {
          e.text(
            desktop_rect(left + 8.0, top + 4.0, 12.0, 16.0),
            "✓",
            10.0,
            desktop_c(255, 255, 255),
          )
        }
        e.text(
          desktop_rect(left + 25.0, top + 6.0, w - 30.0, 16.0),
          label,
          10.0,
          theme.fg,
        )
        r
      }
      let mut chip_y = cy
      let mut chip_x = inner_l + 120.0
      for p in @clients.integration_providers() {
        let w = desktop_text_width(p.name, 10.0) + 34.0
        if chip_x + w > inner_l + inner_w {
          chip_x = inner_l
          chip_y += 28.0
        }
        let mr = mirror_chip(
          p.name,
          desktop_draft_integration_mirror(sd, p.id),
          chip_x,
          chip_y,
        )
        int_rects.push(("integration_mirror:" + p.id, mr))
        chip_x += w + 8.0
      }
      cy = chip_y + 34.0
      // 数据驱动：开关与镜像命中区共用 mode_toggle_rects
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_mode_toggle_rects: int_rects,
      }
    }
    // ---- 搜索分区 ----
    if sd.section == 7 {
      e.text(
        desktop_rect(inner_l, cy, inner_w, 20.0),
        "联网搜索",
        12.0,
        theme.dim,
      )
      e.text(
        desktop_rect(inner_l, cy + 19.0, inner_w, 14.0),
        "web_search 后端链：内置免费后端自动回退，链尾追加已启用的插件搜索后端（保存后生效）",
        10.0,
        theme.dim,
      )
      cy += 42.0
      let bw = 100.0
      let reload_r = desktop_rect(inner_l, cy, bw, 30.0)
      let manage_r = desktop_rect(inner_l + bw + 8.0, cy, bw, 30.0)
      let sample_r = desktop_rect(inner_l + (bw + 8.0) * 2.0, cy, bw, 30.0)
      for item in [(reload_r, "重新扫描"), (manage_r, "管理插件"), (sample_r, "创建搜索示例")] {
        let (r, label) = item
        let h = pt_in(r, hp0)
        e.quad(r, if h { theme.header } else { theme.msg_user_bg })
        e.text(
          desktop_rect(r.left() + 14.0, cy + 7.0, bw - 18.0, 18.0),
          label,
          10.0,
          if h { desktop_c(255, 255, 255) } else { theme.fg },
        )
      }
      cy += 40.0
      // 当前回退链
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "当前回退链（auto）",
        11.0,
        theme.dim,
      )
      cy += 22.0
      let active_names = StringBuilder()
      let mut active_count = 0
      let rows = desktop_search_provider_rows(ctx.plugins.val)
      for p in ctx.plugins.val {
        let on = p.enabled() && !@plugin.is_disabled(sd.plugin_disabled, p.name())
        if on {
          for sp in p.search_providers() {
            if active_count > 0 {
              active_names.write_string("、")
            }
            active_names.write_string(sp.name())
            active_count += 1
          }
        }
      }
      let active_text = if active_count == 0 {
        "（暂无已启用插件后端）"
      } else {
        desktop_clip_chars(active_names.to_string(), 48)
      }
      e.text(
        desktop_rect(inner_l, cy, inner_w, 18.0),
        "内置：Bing RSS → Firecrawl → Exa MCP（免费无密钥）",
        10.0,
        theme.fg,
      )
      cy += 20.0
      e.text(
        desktop_rect(inner_l, cy, inner_w, 18.0),
        "插件：" + active_text,
        10.0,
        theme.fg,
      )
      cy += 24.0
      let env_raw = @mooncoder.js_env_get("MOONCODER_SEARCH_PROVIDER").trim().to_owned()
      let env_show = if env_raw == "" {
        "（未设置，默认 auto）"
      } else {
        desktop_clip_chars(env_raw, 28)
      }
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "默认后端环境变量 MOONCODER_SEARCH_PROVIDER：" + env_show,
        10.0,
        theme.dim,
      )
      cy += 18.0
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "可选值：auto / bing / firecrawl / exa / <插件后端名> / off；插件密钥见各自 api_key_env",
        9.5,
        theme.dim,
      )
      cy += 26.0
      // 插件搜索后端列表
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "插件搜索后端（\{rows.length()} 个，点卡片可启用/禁用对应插件）",
        11.0,
        theme.dim,
      )
      cy += 22.0
      let search_toggles : Array[(Int, @primitives.Rect)] = []
      if rows.length() == 0 {
        let r = desktop_rect(inner_l, cy, inner_w, 54.0)
        e.quad(r, theme.input_box)
        e.text(
          desktop_rect(inner_l + 12.0, cy + 8.0, inner_w - 24.0, 16.0),
          "尚未发现搜索插件后端。点「创建搜索示例」生成 \{desktop_join_path("plugins", "search-example")}（默认禁用）。",
          10.0,
          theme.dim,
        )
        e.text(
          desktop_rect(inner_l + 12.0, cy + 28.0, inner_w - 24.0, 14.0),
          "启用后即可用 provider=<后端名> 指定，或追加到 auto 回退链末尾。",
          9.5,
          theme.dim,
        )
        cy += 62.0
      } else {
        for row in rows {
          let (pi, sp) = row
          let p = ctx.plugins.val[pi]
          let on = p.enabled() && !@plugin.is_disabled(sd.plugin_disabled, p.name())
          let r = desktop_rect(inner_l, cy, inner_w, 48.0)
          let h = pt_in(r, hp0)
          e.quad(r, if h { theme.msg_user_bg } else { theme.input_box })
          e.quad(
            desktop_rect(r.left(), r.top(), 3.0, 48.0),
            if on { theme.accent } else { theme.border },
          )
          let title = if sp.label() != sp.name() {
            sp.name() + " · " + sp.label()
          } else {
            sp.name()
          }
          e.text(
            desktop_rect(inner_l + 12.0, cy + 5.0, inner_w - 120.0, 16.0),
            desktop_clip_chars(title, 42),
            10.5,
            if on { theme.fg } else { theme.dim },
          )
          let sub = "插件 " +
            p.name() +
            " · " +
            sp.response_format() +
            " · " +
            sp.url()
          e.text(
            desktop_rect(inner_l + 12.0, cy + 24.0, inner_w - 130.0, 14.0),
            desktop_clip_chars(sub, 54),
            9.0,
            theme.dim,
          )
          e.text(
            desktop_rect(inner_l + inner_w - 118.0, cy + 15.0, 52.0, 16.0),
            if on { "已启用" } else { "已禁用" },
            10.0,
            if on { theme.sys } else { theme.dim },
          )
          let sw = desktop_rect(inner_l + inner_w - 58.0, cy + 15.0, 36.0, 18.0)
          e.quad(sw, if on { theme.accent } else { theme.border })
          e.quad(
            desktop_rect(
              if on { sw.left() + 19.0 } else { sw.left() + 2.0 },
              cy + 17.0,
              14.0,
              14.0,
            ),
            desktop_c(255, 255, 255),
          )
          search_toggles.push((pi, r))
          cy += 52.0
        }
      }
      cy += 8.0
      e.text(
        desktop_rect(inner_l, cy, inner_w, 16.0),
        "在 plugins/<插件>/plugin.json 声明 search_providers 即可接入任意声明式 HTTP 搜索服务，详见 docs/PLUGINS.md",
        9.5,
        theme.dim,
      )
      cy += 20.0
      ctx.layout.val = {
        ..ctx.layout.val,
        settings_search_reload_rect: reload_r,
        settings_search_plugins_rect: manage_r,
        settings_search_sample_rect: sample_r,
        settings_search_toggle_rects: search_toggles,
      }
    }
    // 正文绘制结束：底栏固定，不再受裁剪链约束。
    e.clip.val = None
    // 正文滚动条（只在内容溢出时出现）
    if m.max_scroll > 0.0 {
      let track_y = body_rect.top() + 2.0
      let view_h = (body_rect.size().height() - 4.0).clamp(min=1.0, max=100000.0)
      let total_h = view_h + m.max_scroll
      let thumb_h = (view_h * view_h / total_h).clamp(min=24.0, max=view_h)
      let t = (scroll / m.max_scroll).clamp(min=0.0, max=1.0)
      e.quad(
        desktop_rect(body_rect.right() - 4.0, track_y, 3.0, view_h),
        theme.input_box,
      )
      e.quad(
        desktop_rect(
          body_rect.right() - 4.0,
          track_y + t * (view_h - thumb_h),
          3.0,
          thumb_h,
        ),
        theme.dim,
      )
    }
    // ---- 共享 footer（固定 panel 底部）----
    let footer_y = py + panel_h - 56.0
    e.quad(
      desktop_rect(px + 1.0, footer_y - 10.0, panel_w - 2.0, 1.0),
      theme.border,
    )
    let notice_text = if sd.notice != "" {
      sd.notice
    } else if form_open0 {
      "Enter 保存表单 · Esc 返回列表 · Ctrl+S 保存并关闭"
    } else {
      "Enter 保存设置 · Ctrl+S 保存 · Esc 取消"
    }
    e.text(
      desktop_rect(inner_l, footer_y + 10.0, inner_w - 230.0, 18.0),
      notice_text,
      11.0,
      if sd.notice != "" { theme.sys } else { theme.dim },
    )
    let save_w = 116.0
    let cancel_w = 92.0
    let save_rect = desktop_rect(px + panel_w - 28.0 - save_w, footer_y + 4.0, save_w, 34.0)
    let cancel_rect = desktop_rect(px + panel_w - 28.0 - save_w - 10.0 - cancel_w, footer_y + 4.0, cancel_w, 34.0)
    e.quad(
      cancel_rect,
      if pt_in(cancel_rect, hp0) { theme.border } else { theme.msg_user_bg },
    )
    e.text(
      desktop_rect(cancel_rect.left() + 24.0, footer_y + 11.0, cancel_w - 32.0, 18.0),
      "取消",
      SMALL_SIZE,
      theme.fg,
    )
    e.quad(
      save_rect,
      if pt_in(save_rect, hp0) { theme.header } else { theme.accent },
    )
    e.text(
      desktop_rect(save_rect.left() + 24.0, footer_y + 11.0, save_w - 32.0, 18.0),
      "保存设置",
      SMALL_SIZE,
      desktop_c(255, 255, 255),
    )
    let ls = ctx.layout.val
    ctx.layout.val = {
      ..ls,
      settings_close_rect: close_rect,
      settings_openfile_rect: openfile_rect,
      settings_nav_rects: nav_rects,
      settings_card_edit_rects: card_edit_rects,
      settings_edit_save_rect: es_rect,
      settings_edit_cancel_rect: ec_rect,
      settings_field_rects: field_rects,
      settings_theme_rects: theme_rects,
      settings_model_rects: model_rects,
      settings_model_del_rects: model_del_rects,
      settings_rule_del_rects: rule_del_rects,
      settings_rule_add_rect: rule_add_rect,
      settings_add_rect: add_rect,
      settings_fetch_rects: fetch_rects,
      settings_form_fetch_rect: form_fetch_rect,
      settings_provider_del_rects: provider_del_rects,
      settings_fetch_item_rects: fetch_item_rects,
      settings_fetch_all_rect: fetch_all_rect,
      settings_fetch_close_rect: fetch_close_rect,
      settings_save_rect: save_rect,
      settings_cancel_rect: cancel_rect,
    }
  }
}
