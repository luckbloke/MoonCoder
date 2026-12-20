/// 场景发射器：把「画什么」和「往哪个数组里放」分开。
///
/// 拆分背景（审计 P2）：`desktop_scene_emit` 原本是 4400 行单体函数，
/// 局部闭包（push_quad / emit_text / toolbar_button / input_field…）被十几个
/// 分区共享，改任何一处都要通读全文。现在：
///   · `EmitCtx` 持有 items / 递增 id / 当前状态与主题；
///   · 绘制辅助变成它上面的方法（与原闭包一一对应，只多了 self）；
///   · 每个分区一个 `emit_xxx(e)`，各自写自己那部分命中区；
///   · `desktop_scene_emit` 只剩「重置命中区 + 构造 EmitCtx + 按 z 序调用」。
///
/// 布局（矩形与尺寸）全部来自 `SceneLayout`（layout.mbt 的纯函数），
/// 本文件不做窗口相关的几何推导。

priv struct EmitCtx {
  ctx : DesktopCtx
  layout : SceneLayout
  state : AppState
  theme : Theme
  /// 最后一次指针位置（hover 判定）
  hp0 : @primitives.Point
  viewport : @primitives.Rect
  items : Array[@scene.SceneItem]
  id : Ref[UInt64]
  /// 当前裁剪链 id：设置正文设成 `Some(0)`（对应 scene 里的 body 矩形），
  /// 其它区域保持 `None`。用它让滚动出可视区的设置内容真正被裁掉。
  clip : Ref[Int32?]
  /// 小字号每行可容纳的字符数（折叠区换行）
}

fn EmitCtx::quad(
  self : EmitCtx,
  bounds : @primitives.Rect,
  color : @primitives.Color
) -> Unit {
  // Bug B 防护：非法/越界 quad 不发射（NaN、非正尺寸、完全出视界都会
  // 造成 D3D11 合成异常——黑色矩形渲染损坏的根因）
  let w = bounds.size().width()
  let hgt = bounds.size().height()
  if w.is_nan() || hgt.is_nan() || w <= 0.0 || hgt <= 0.0 {
    return
  }
  if bounds.right() < 0.0 || bounds.bottom() < 0.0 {
    return
  }
  if bounds.left() > self.state.width || bounds.top() > self.state.height {
    return
  }
  let id = self.id.val
  self.id.val = id + 1UL
  match
    @scene.SceneItem::quad(
      id,
      bounds,
      color,
      @scene.AffineTransform::identity(),
      1.0,
      self.clip.val,
    ) {
    Ok(item) => self.items.push(item)
    Err(_) => ()
  }
}

fn EmitCtx::text(
  self : EmitCtx,
  bounds : @primitives.Rect,
  label : String,
  size : Double,
  color : @primitives.Color
) -> Unit {
  // Bug B 防护：非法 rect 同样不发射
  let w = bounds.size().width()
  let hgt = bounds.size().height()
  if w.is_nan() || hgt.is_nan() || w <= 0.0 || hgt <= 0.0 {
    return
  }
  if bounds.right() < 0.0 || bounds.bottom() < 0.0 {
    return
  }
  if bounds.left() > self.state.width || bounds.top() > self.state.height {
    return
  }
  let id = self.id.val
  self.id.val = id + 1UL
  let safe = desktop_sanitize_line(label)
// gpui legacy ABI limits: font ≤ 32px, ≤ 4096 UTF-8 bytes per text run
let clamped_size = if size > 32.0 { 32.0 } else { size }
let bounded = if safe.length() > 1000 {
  @mooncoder.js_substr(safe, 0, 1000) + "…"
} else {
  safe
}
  // 文本原点吸附到整物理像素：掩码 tile 与屏幕像素 1:1 对齐后，
  // 原点若带小数会让整个四边形落在两像素之间（双线性重采样 → 发虚）。
  let scale = self.state.scale
  let snapped_bounds = desktop_rect(
    (bounds.left() * scale).floor() / scale,
    (bounds.top() * scale).floor() / scale,
    bounds.size().width(),
    bounds.size().height(),
  )
  match
    @scene.SceneItem::text(
      id,
      snapped_bounds,
      bounded,
      clamped_size,
      color,
      @scene.AffineTransform::identity(),
      1.0,
      self.clip.val,
    ) {
    Ok(item) => self.items.push(item)
    Err(_) => ()
  }
}

fn EmitCtx::toolbar_button(
  self : EmitCtx,
  rect : @primitives.Rect,
  icon_text : String,
  icon_size : Double,
  label_text : String,
  label_size : Double,
  hovered : Bool,
  active : Bool
) -> Unit {
  if active {
    self.quad(rect, self.theme.msg_user_bg)
    let lw = desktop_text_width(label_text, label_size)
    self.quad(
      desktop_rect(
        rect.left() + (rect.size().width() - lw) * 0.5,
        rect.top() + rect.size().height() - 2.0,
        desktop_clamp(lw, 24.0, rect.size().width() - 8.0),
        2.0,
      ),
      self.theme.accent,
    )
  } else if hovered {
    self.quad(rect, self.theme.msg_user_bg)
  }
  let iw = desktop_text_width(icon_text, icon_size)
  self.text(
    desktop_rect(
      rect.left() + (rect.size().width() - iw) * 0.5,
      rect.top() + 4.0,
      iw + 8.0,
      18.0,
    ),
    icon_text,
    icon_size,
    if active { self.theme.accent } else if hovered { self.theme.header } else { self.theme.fg },
  )
  let lw = desktop_text_width(label_text, label_size)
  self.text(
    desktop_rect(
      rect.left() + (rect.size().width() - lw) * 0.5,
      rect.top() + 22.0,
      lw + 8.0,
      14.0,
    ),
    label_text,
    label_size,
    if active { self.theme.header } else { self.theme.dim },
  )
}

fn EmitCtx::field_sel(
  self : EmitCtx,
  r : @primitives.Rect,
  text : String,
  caret : Int,
  anchor : Int,
  size : Double
) -> Unit {
  let a = desktop_clamp_index(text, anchor)
  let b = desktop_clamp_index(text, caret)
  let lo = if a < b { a } else { b }
  let hi = if a < b { b } else { a }
  if hi > lo {
    let x1 = r.left() + 10.0 + desktop_measured_prefix_width(text, lo, size)
    let x2 = r.left() + 10.0 + desktop_measured_prefix_width(text, hi, size)
    if x2 > x1 {
      self.quad(
        desktop_rect(x1, r.top() + 7.0, x2 - x1, (r.size().height() - 14.0).clamp(min=2.0, max=40.0)),
        self.theme.selection,
      )
    }
  }
}

fn EmitCtx::field_caret(
  self : EmitCtx,
  r : @primitives.Rect,
  text : String,
  caret : Int,
  size : Double
) -> Unit {
  let blink_on = ((@mooncoder.js_now_ms() / 500.0) % 2.0) < 1.0
  if blink_on {
    let pos = desktop_clamp_index(text, caret)
    let x = r.left() + 10.0 + desktop_measured_prefix_width(text, pos, size)
    self.quad(
      desktop_rect(x, r.top() + 7.0, 2.0, (r.size().height() - 14.0).clamp(min=2.0, max=40.0)),
      self.theme.accent,
    )
  }
}

fn EmitCtx::input_field(
  self : EmitCtx,
  rect : @primitives.Rect,
  display : String,
  value : String,
  caret : Int,
  anchor : Int,
  focused : Bool,
  placeholder : String,
  size : Double
) -> Unit {
  self.quad(
    desktop_rect(
      rect.left() - 1.0,
      rect.top() - 1.0,
      rect.size().width() + 2.0,
      rect.size().height() + 2.0,
    ),
    if focused { self.theme.accent } else { self.theme.border },
  )
  self.quad(rect, self.theme.input_box)
  if focused {
    self.field_sel(rect, value, caret, anchor, size)
  }
  self.text(
    desktop_rect(
      rect.left() + 10.0,
      rect.top() + (rect.size().height() - 20.0) * 0.5 + 1.0,
      rect.size().width() - 20.0,
      20.0,
    ),
    if display == "" { placeholder } else { display },
    size,
    if display == "" { self.theme.dim } else { self.theme.fg },
  )
  if focused {
    self.field_caret(rect, value, caret, size)
  }
}

fn emit_background(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let viewport = e.viewport
  // ---- Base background ----
  e.quad(viewport, theme.bg)  // ---- Top menu bar ----
  e.quad(
    desktop_rect(0.0, 0.0, state.width, HEADER_H),
    theme.panel,
  )
  // brand mark + wordmark
  let brand_rect = desktop_rect(MARGIN, 9.0, 22.0, 22.0)
  e.quad(brand_rect, theme.accent)
  e.text(
    desktop_rect(MARGIN + 5.0, 11.0, 18.0, 18.0),
    "M",
    14.0,
    desktop_c(255, 255, 255),
  )
  e.text(
    desktop_rect(MARGIN + 28.0, 9.0, 140.0, 22.0),
    "mooncoder",
    16.0,
    theme.fg,
  )
  // 菜单栏：仅保留 设置 / 帮助，**右起排布**（右边界 = state.width - MARGIN，
  // 与下方 MoonBit · Agent 标识同一右边界/右边距；「设置」靠右缘、「帮助」在其左）
  let menu_labels : Array[String] = ["帮助", "设置"]
  let menu_rects : Array[(Int, @primitives.Rect)] = []
  let mut menu_right = state.width - MARGIN
  for i, label in menu_labels {
    let mw = desktop_text_width(label, 12.0) + 22.0
    menu_right = menu_right - mw
    let mr = desktop_rect(menu_right, 6.0, mw, 28.0)
    let mh = pt_in(mr, hp0)
    if mh {
      e.quad(mr, theme.msg_user_bg)
    }
    e.text(
      desktop_rect(menu_right + 11.0, 11.0, mw - 16.0, 18.0),
      label,
      12.0,
      if mh { theme.header } else { theme.fg },
    )
    menu_rects.push((i, mr))
  }
  // 顶栏右侧仅保留静态产品标识（模型 chip 已移除，模型管理走设置对话框
  // / 输入区「模型▾」/ /model 命令）。生成计时只在底部状态栏显示，避免重复。
  e.quad(
    desktop_rect(0.0, HEADER_H, state.width, 1.0),
    theme.border,
  )
  // 顶栏菜单命中区由本分区写入
  ctx.layout.val = { ..ctx.layout.val, menu_rects }
}

fn emit_toolbar(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let sidebar_w = e.layout.sidebar_w
  let workspace_w = e.layout.workspace_w
  let toolbar_top = e.layout.toolbar_top
  // ---- Toolbar (icon + label buttons) ----
  if state.notice != "" {
    // x 随侧栏/工作区开合偏移（content_left），避免被左侧面板遮挡
    let notice_x = MARGIN + sidebar_w
    let notice_w = (state.width - notice_x - MARGIN - workspace_w).clamp(min=40.0, max=100000.0)
    e.text(
      desktop_rect(notice_x, toolbar_top + TOOLBAR_H + 50.0, notice_w, 18.0),
      state.notice,
      SMALL_SIZE,
      theme.sys,
    )
  }
  e.quad(
    desktop_rect(0.0, toolbar_top, state.width, TOOLBAR_H),
    theme.panel,
  )
  e.quad(
    desktop_rect(0.0, toolbar_top + TOOLBAR_H, state.width, 1.0),
    theme.border,
  )
  let btn_y = toolbar_top + 4.0
  let btn_h = TOOLBAR_H - 8.0
  // 「新建会话」按钮已移入侧栏顶部（此处仅保留 会话/工作区/设置 三个按钮）
  let tb_sessions_rect = desktop_rect(MARGIN, btn_y, 78.0, btn_h)
  let tb_workspace_rect = desktop_rect(MARGIN + 82.0, btn_y, 78.0, btn_h)
  let tb_settings_rect = desktop_rect(MARGIN + 164.0, btn_y, 78.0, btn_h)
  let sess_active = ctx.sidebar_open.val
  let ws_active = ctx.workspace_open.val
  e.toolbar_button(
    tb_sessions_rect,
    "☰",
    15.0,
    "会话",
    10.0,
    pt_in(tb_sessions_rect, hp0),
    sess_active,
  )
  e.toolbar_button(
    tb_workspace_rect,
    "▤",
    15.0,
    "工作区",
    10.0,
    pt_in(tb_workspace_rect, hp0),
    ws_active,
  )
  e.toolbar_button(
    tb_settings_rect,
    "⚙",
    16.0,
    "设置",
    10.0,
    pt_in(tb_settings_rect, hp0),
    false,
  )
  // right side: product tag + scroll hint
  let tag_label = "MoonBit · Agent"
  e.text(
    desktop_rect(
      (state.width - MARGIN - desktop_text_width(tag_label, 11.0) - 4.0).clamp(min=MARGIN, max=100000.0),
      btn_y + 14.0,
      desktop_text_width(tag_label, 11.0) + 8.0,
      16.0,
    ),
    tag_label,
    11.0,
    theme.dim,
  )
  if state.scroll > 0 {
    let hint = "↑ 回看 \{state.scroll} 行"
    e.text(
      desktop_rect(
        (state.width - MARGIN - 140.0 - desktop_text_width(tag_label, 11.0)).clamp(min=MARGIN, max=100000.0),
        btn_y + 14.0,
        130.0,
        16.0,
      ),
      hint,
      11.0,
      theme.sys,
    )
  }
  // 工具栏自己的命中区（其它分区只读这里，不再依赖局部变量）
  ctx.layout.val = {
    ..ctx.layout.val,
    tb_sessions_rect,
    tb_workspace_rect,
    tb_settings_rect,
  }
}

fn emit_chat_header(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let content_left = e.layout.content_left
  let content_right = e.layout.content_right
  let ch_top = e.layout.ch_top
  let ch_h = e.layout.ch_h
  let ch_w = e.layout.ch_w
  // ---- Chat header（会话标题 / 模式 / 子智能体数量）----
  e.quad(
    desktop_rect(content_left, ch_top, ch_w, ch_h),
    theme.bg,
  )
  e.quad(
    desktop_rect(content_left, ch_top + ch_h - 1.0, ch_w, 1.0),
    theme.border,
  )
  if state.active_session >= 0 && state.active_session < state.sessions.length() {
    let act = state.sessions[state.active_session]
    let title = if act.title == "" { "新会话" } else { act.title }
    e.text(
      desktop_rect(content_left + 4.0, ch_top + 12.0, ch_w - 240.0, 22.0),
      title,
      15.0,
      theme.fg,
    )
    let mode = if act.integration != "" {
      // 平台名走 provider 注册表：新增平台不用改这里（"feishu:xxx" → 飞书 / Lark）
      let platform = act.integration.split(":").next().unwrap_or("").to_owned()
      @clients.integration_display_name(platform) + "镜像"
    } else if act.parent != 0 {
      "子智能体 · " + act.agent_name
    } else if ctx.ui.val.multi_agent {
      "多智能体协作"
    } else {
      "单智能体"
    }
    let kids = desktop_child_count(state, act.id)
    let badge = if kids > 0 { "\{mode} · \{kids} 个子会话" } else { mode }
    let bw = desktop_text_width(badge, 10.5) + 20.0
    let bx = desktop_clamp(content_left + ch_w - bw - 4.0, content_left, content_right)
    e.quad(
      desktop_rect(bx, ch_top + 13.0, bw, 22.0),
      theme.msg_user_bg,
    )
    e.text(
      desktop_rect(bx + 10.0, ch_top + 16.0, bw - 14.0, 16.0),
      badge,
      10.5,
      theme.dim,
    )
  }
  // persist layout for hit-testing before rendering

}

fn emit_welcome(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let content_left = e.layout.content_left
  let content_right = e.layout.content_right
  let transcript_top = e.layout.transcript_top
  let input_top = e.layout.input_top
  // ---- Welcome block (fixed, does not scroll) / 空状态引导卡片 ----
  if state.msgs.length() == 0 {
    let avail_w = desktop_clamp(content_right - content_left, 20.0, 100000.0)
    let avail_h = desktop_clamp(input_top - SP_3 - transcript_top, 20.0, 100000.0)
    let card_w = desktop_clamp(580.0, 8.0, avail_w)
    let card_h = desktop_clamp(348.0, 8.0, avail_h)
    let cx = content_left + (avail_w - card_w) * 0.5
    let cy = transcript_top + (avail_h - card_h) * 0.5
    e.quad(
      desktop_rect(cx - 1.0, cy - 1.0, card_w + 2.0, card_h + 2.0),
      theme.border,
    )
    e.quad(desktop_rect(cx, cy, card_w, card_h), theme.panel)
    // soft accent strip on top
    e.quad(desktop_rect(cx, cy, card_w, 2.0), theme.accent)
    // 审计 P2：480 宽 + 侧栏时卡片只剩 ~200px，以前卡片内文字按自身宽度居中，
    // 左右直接溢出到卡片外；竖向又用固定偏移，卡片被压矮时内容画到卡片下面。
    // 现在统一规则：
    //   · 内容宽度 = 卡片宽 - 24，文字一律按它换行，行宽不超过它；
    //   · 竖向游标累加，放不下的元素（图标 / 副标题 / 胶囊 / 快捷键 / 提示）
    //     整块跳过，而不是画到卡片外面。
    let inner_w = desktop_clamp(card_w - 24.0, 10.0, 100000.0)
    let inner_x = cx + (card_w - inner_w) * 0.5
    let card_bottom = cy + card_h - 8.0
    let mut y = cy + 16.0
    // icon tile：小窗口里图标比文字更不重要，放不下直接不画
    if inner_w >= 88.0 && y + 74.0 <= card_bottom {
      let icon_size = 64.0
      let icon_x = cx + (card_w - icon_size) * 0.5
      e.quad(
        desktop_rect(icon_x - 1.0, y - 1.0, icon_size + 2.0, icon_size + 2.0),
        theme.accent,
      )
      e.quad(desktop_rect(icon_x, y, icon_size, icon_size), theme.input_box)
      e.text(
        desktop_rect(icon_x + 20.0, y + 15.0, 44.0, 42.0),
        "M",
        32.0,
        theme.accent,
      )
      y = y + icon_size + 12.0
    }
    let title = "全功能 Agent 客户端 · 模型 / 工具 / 会话"
    let title_size = if inner_w >= 420.0 {
      19.0
    } else if inner_w >= 300.0 {
      16.0
    } else {
      13.0
    }
    let title_units = desktop_clampi((inner_w / (title_size * 0.62)).to_int(), 4, 200)
    for line in desktop_wrap(title, title_units) {
      if y + title_size + 6.0 > card_bottom {
        break
      }
      let lw = desktop_text_width(line, title_size)
      let lx = if lw <= inner_w {
        inner_x + (inner_w - lw) * 0.5
      } else {
        inner_x
      }
      e.text(
        desktop_rect(lx, y, desktop_clamp(lw + 8.0, 10.0, inner_w), title_size + 6.0),
        line,
        title_size,
        theme.fg,
      )
      y = y + title_size + 6.0
    }
    y = y + 4.0
    let subtitle = "选择一个会话开始工作，或用下面的快捷方式快速操作"
    if inner_w >= 260.0 {
      let sub_units = desktop_clampi((inner_w / (SMALL_SIZE * 0.62)).to_int(), 4, 200)
      for line in desktop_wrap(subtitle, sub_units) {
        if y + 18.0 > card_bottom {
          break
        }
        let lw = desktop_text_width(line, SMALL_SIZE)
        let lx = if lw <= inner_w {
          inner_x + (inner_w - lw) * 0.5
        } else {
          inner_x
        }
        e.text(
          desktop_rect(lx, y, desktop_clamp(lw + 8.0, 10.0, inner_w), 18.0),
          line,
          SMALL_SIZE,
          theme.dim,
        )
        y = y + 18.0
      }
    }
    // quick prompt chips (clickable -> fill input)：折行，放不下就少画几行
    let prompts : Array[String] = ["✦ 写一个爬虫程序", "✦ 分析这个项目", "✦ 修复一个 bug"]
    let chip_h = 30.0
    let chip_gap = SP_2
    let widths : Array[Double] = []
    for p in prompts {
      widths.push(desktop_text_width(p, SMALL_SIZE) + SP_5)
    }
    let quick_rects : Array[(String, @primitives.Rect)] = []
    let mut py = y + 10.0
    for row in desktop_pack_chips(widths, chip_gap, inner_w) {
      let (a, b, row_w) = row
      if py + chip_h > card_bottom {
        break
      }
      let mut px = cx + (card_w - row_w) * 0.5
      for i in a..<b {
        let p = prompts[i]
        let w = widths[i]
        let r = desktop_rect(px, py, w, chip_h)
        let hovered = pt_in(r, hp0)
        e.quad(r, if hovered { theme.border } else { theme.input_box })
        e.text(
          desktop_rect(
            px + SP_3,
            py + 5.0,
            desktop_clamp(w - 2.0 * SP_3, 1.0, 100000.0),
            20.0,
          ),
          p,
          SMALL_SIZE,
          if hovered { theme.header } else { theme.dim },
        )
        let clean = if p.has_prefix("✦ ") {
          @mooncoder.js_substr(p, 2, p.length() - 2)
        } else {
          p
        }
        quick_rects.push((clean, r))
        px = px + w + chip_gap
      }
      py = py + chip_h + chip_gap
    }
    // keyboard shortcut hints (static chips)：窄 / 矮卡片里没有位置就整体省略
    let keys : Array[String] = ["Ctrl+,  设置", "Ctrl+N  新建会话", "Ctrl+Shift+C  复制回复"]
    let key_rects : Array[(Int, @primitives.Rect)] = []
    if inner_w >= 380.0 && py + 8.0 + 26.0 <= card_bottom {
      let kw : Array[Double] = []
      for k in keys {
        kw.push(desktop_text_width(k, 11.0) + 22.0)
      }
      let mut ky = py + 8.0
      for row in desktop_pack_chips(kw, chip_gap, inner_w) {
        let (a, b, row_w) = row
        if ky + 26.0 > card_bottom {
          break
        }
        let mut kx = cx + (card_w - row_w) * 0.5
        for i in a..<b {
          let k = keys[i]
          let w = kw[i]
          let kr = desktop_rect(kx, ky, w, 26.0)
          let kh = pt_in(kr, hp0)
          e.quad(kr, if kh { theme.msg_user_bg } else { theme.bg })
          e.text(
            desktop_rect(kx + 11.0, ky + 5.0, desktop_clamp(w - 16.0, 1.0, 100000.0), 18.0),
            k,
            11.0,
            if kh { theme.header } else { theme.dim },
          )
          key_rects.push((i, kr))
          kx = kx + w + chip_gap
        }
        ky = ky + 26.0 + chip_gap
      }
      py = ky
    }
    let hint = "提示：Ctrl+, 打开设置 · /settings 同效 · Esc 关闭面板"
    if py + 20.0 <= card_bottom {
      let hint_units = desktop_clampi((inner_w / (11.0 * 0.62)).to_int(), 4, 200)
      let mut hy = py + 6.0
      for line in desktop_wrap(hint, hint_units) {
        if hy + 16.0 > card_bottom {
          break
        }
        let lw = desktop_text_width(line, 11.0)
        let lx = if lw <= inner_w {
          inner_x + (inner_w - lw) * 0.5
        } else {
          inner_x
        }
        e.text(
          desktop_rect(lx, hy, desktop_clamp(lw + 8.0, 10.0, inner_w), 16.0),
          line,
          11.0,
          theme.dim,
        )
        hy = hy + 16.0
      }
    }
    let lq = ctx.layout.val
    ctx.layout.val = { ..lq, quick_prompts: quick_rects, welcome_actions: key_rects }
  } else {
    e.text(
      desktop_rect(content_left, transcript_top + 2.0, content_right - content_left, LINE_HEIGHT),
      "欢迎。输入消息并按 Enter 发送。",
      FONT_SIZE,
      theme.fg,
    )
    e.text(
      desktop_rect(content_left, transcript_top + LINE_HEIGHT + SP_1, content_right - content_left, LINE_HEIGHT),
      "/config 查看配置 · /themes 查看配色 · Ctrl+, 打开设置",
      SMALL_SIZE,
      theme.dim,
    )
    e.text(
      desktop_rect(content_left, transcript_top + LINE_HEIGHT + 22.0, content_right - content_left, LINE_HEIGHT),
      "菜单：会话 · 视图 · 设置 · 帮助（Esc 关闭面板）",
      SMALL_SIZE,
      theme.dim,
    )
  }
}

fn emit_compress_notice(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let content_left = e.layout.content_left
  let content_right = e.layout.content_right
  let transcript_top = e.layout.transcript_top
  // ---- 会话压缩提示条（早期消息已折叠为摘要，原文仍保留）----
  if state.msgs.length() > 0 && state.active_session >= 0 &&
    state.active_session < state.sessions.length() {
    let act = state.sessions[state.active_session]
    if act.summary != "" {
      // 放在顶部提示行之下、消息区之上，避免与欢迎提示重叠。
      let cr = desktop_rect(
        content_left,
        transcript_top + 62.0,
        (content_right - content_left).clamp(min=40.0, max=100000.0),
        22.0,
      )
      e.quad(cr, theme.msg_user_bg)
      e.text(
        desktop_rect(content_left + 10.0, transcript_top + 65.0, (content_right - content_left - 20.0).clamp(min=40.0, max=100000.0), 18.0),
        "⛶ 已压缩较早的 \{act.compressed_upto} 条消息为摘要 · 原始记录仍可回看 · /compress 手动压缩",
        10.5,
        theme.dim,
      )
    }
  }
}

fn emit_transcript(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let content_left = e.layout.content_left
  let content_right = e.layout.content_right
  // 队列面板会占掉输入框上方一块高度：文稿必须止于队列区顶部，否则排队
  // 卡片一出现，正文就会画到卡片/输入框下面（表现为「输入区上移遮挡文字」）。
  let transcript_bottom = e.layout.queue_rect.top() - 8.0
  let content_top = e.layout.content_top
  let text_w = e.layout.text_w
  let scroll = e.layout.scroll
  // ---- Transcript (newest at the bottom, older lines scroll up) ----
  let rendered : Array[@scene.SceneItem] = []
  // “后置”通道：消息正文行本来就收集在 rendered 里，等所有底色块画完再统一
  // 入队；角色标签（圆点 + 小字）以前走即时通道，会被上一条消息的底色块盖住
  // 上半部分（表现为那行字显示不全）。这里给标签提供同样的后置版本。
  let push_quad_late = (
    bounds : @primitives.Rect,
    color : @primitives.Color,
  ) => {
    let w = bounds.size().width()
    let hgt = bounds.size().height()
    if w.is_nan() || hgt.is_nan() || w <= 0.0 || hgt <= 0.0 {
      return
    }
    if bounds.right() < 0.0 || bounds.bottom() < 0.0 {
      return
    }
    if bounds.left() > state.width || bounds.top() > state.height {
      return
    }
    let id = e.id.val
    e.id.val = id + 1UL
    match
      @scene.SceneItem::quad(
        id,
        bounds,
        color,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => rendered.push(item)
      Err(_) => ()
    }
  }
  let emit_text_late = (
    bounds : @primitives.Rect,
    label : String,
    size : Double,
    color : @primitives.Color,
  ) => {
    let w = bounds.size().width()
    let hgt = bounds.size().height()
    if w.is_nan() || hgt.is_nan() || w <= 0.0 || hgt <= 0.0 {
      return
    }
    if bounds.right() < 0.0 || bounds.bottom() < 0.0 {
      return
    }
    if bounds.left() > state.width || bounds.top() > state.height {
      return
    }
    let id = e.id.val
    e.id.val = id + 1UL
    let safe = desktop_sanitize_line(label)
    let clamped_size = if size > 32.0 { 32.0 } else { size }
    let bounded = if safe.length() > 1000 {
      @mooncoder.js_substr(safe, 0, 1000) + "…"
    } else {
      safe
    }
    let scale = state.scale
    let snapped_bounds = desktop_rect(
      (bounds.left() * scale).floor() / scale,
      (bounds.top() * scale).floor() / scale,
      bounds.size().width(),
      bounds.size().height(),
    )
    match
      @scene.SceneItem::text(
        id,
        snapped_bounds,
        bounded,
        clamped_size,
        color,
        @scene.AffineTransform::identity(),
        1.0,
        None,
      ) {
      Ok(item) => rendered.push(item)
      Err(_) => ()
    }
  }
  let reasoning_rects : Array[(Int, @primitives.Rect)] = []
  let tool_rects : Array[(Int, @primitives.Rect)] = []
  let msg_line_rects : Array[(Int, Int, Int, @primitives.Rect)] = []
  let (sel_m1, sel_o1, sel_m2, sel_o2) = desktop_msg_sel_range(state)
  let sel_visible = sel_m1 >= 0 && (sel_m1 != sel_m2 || sel_o1 != sel_o2)
  let mut row_y = transcript_bottom - 2.0 + scroll.to_double() * LINE_HEIGHT
  let total = state.msgs.length()
  let mut index = total
  let mut stop = false
  while index > 0 && !stop {
    index -= 1
    let msg = state.msgs[index]
    let lines = desktop_msg_lines(ctx, msg, index, text_w)
    let color = match msg.role {
      "user" => theme.user
      "ai" => theme.ai
      _ => theme.sys
    }
    // Win10 风格：角色色只用于左侧色条与角色圆点，正文一律中性色，
    // 系统消息用次要文字色（不再整段彩色）。
    let body_color = if msg.role == "sys" { theme.dim } else { theme.fg }
    let msg_bg = match msg.role {
      "user" => Some(theme.msg_user_bg)
      "ai" => Some(theme.msg_ai_bg)
      _ => None
    }
    // Build the full top-down row list: reasoning fold, tool fold, content.
    let rows : Array[(String, Double, @primitives.Color)] = []
    let mut reason_hdr = -1
    let mut tool_hdr = -1
    if msg.reasoning != "" {
      reason_hdr = rows.length()
      let head = if msg.show_reasoning {
        "▾ 思考过程"
      } else {
        "▸ 思考过程（\{desktop_char_count(msg.reasoning)} 字）"
      }
      rows.push((head, SMALL_SIZE, theme.dim))
      if msg.show_reasoning {
        for l in desktop_wrap_cached(ctx, "\{index}:r", msg.reasoning, text_w, SMALL_SIZE) {
          rows.push((l, SMALL_SIZE, theme.dim))
        }
      }
    }
    if msg.tool_log.length() > 0 {
      tool_hdr = rows.length()
      let head = if msg.show_tools {
        "▾ 工具调用（\{msg.tool_log.length()}）"
      } else {
        "▸ 工具调用（\{msg.tool_log.length()}）"
      }
      rows.push((head, SMALL_SIZE, theme.dim))
      if msg.show_tools {
        for ti, entry in msg.tool_log {
          for l in desktop_wrap_cached(ctx, "\{index}:t\{ti}", entry, text_w, SMALL_SIZE) {
            rows.push((l, SMALL_SIZE, theme.dim))
          }
        }
      }
    }
    for l in lines {
      rows.push((l, if msg.role == "sys" { SMALL_SIZE } else { FONT_SIZE }, body_color))
    }
    let content_row_start = rows.length() - lines.length()
    let spans = if msg.role == "sys" {
      []
    } else {
      desktop_wrap_spans_width(msg.text, text_w, FONT_SIZE)
    }
    let content_height = rows.length().to_double() * LINE_HEIGHT
    // message background + role accent bar (always on the left)
    let role_label = if msg.agent != "" {
      "◈ 协作 · " + msg.agent
    } else {
      match msg.role {
        "user" => "你"
        "ai" => "mooncoder"
        _ => ""
      }
    }
    match msg_bg {
      Some(bg) => {
        let mut top = row_y - content_height - MSG_PAD * 2.0
        let mut height = content_height + MSG_PAD * 2.0
        if top < content_top {
          height = height - (content_top - top)
          top = content_top
        }
        // 底界裁剪：背景越界到队列/输入区以下的部分不绘制
        let transcript_bg_bottom = transcript_bottom
        if top + height > transcript_bg_bottom {
          height = height - (top + height - transcript_bg_bottom)
        }
        if height > 0.0 {
          e.quad(
            desktop_rect(content_left - 6.0, top, content_right - content_left + 12.0, height),
            bg,
          )
          e.quad(
            desktop_rect(content_left - 6.0, top + 2.0, 3.0, (height - 4.0).clamp(min=0.0, max=100000.0)),
            color,
          )
          // 角色名（小圆点 + 小字，底色块上方）——走后置通道，避免被上一条消息
          // 的底色块覆盖（标签高 18px > 消息间距 12px，会压进上一块 6px）。
          if role_label != "" && top - ROLE_LABEL_H - 2.0 >= content_top {
            push_quad_late(
              desktop_rect(content_left, top - ROLE_LABEL_H + 3.0, 6.0, 6.0),
              color,
            )
            emit_text_late(
              desktop_rect(
                content_left + 11.0,
                top - ROLE_LABEL_H - 2.0,
                (content_right - content_left - 11.0).clamp(min=40.0, max=100000.0),
                ROLE_LABEL_H,
              ),
              role_label,
              11.0,
              if msg.agent != "" { theme.header } else { theme.dim },
            )
          }
        }
      }
      None => ()
    }
    row_y = row_y - MSG_PAD
    let mut ri = rows.length()
    while ri > 0 {
      ri -= 1
      let (txt, size, rcol) = rows[ri]
      let height = LINE_HEIGHT
      let top = row_y - height
      if top < content_top {
        stop = true
        break
      }
      // 底界裁剪：滚动偏移使新消息行落到输入区以下时，越界行不绘制
      //（继续向上渲染仍可见的旧行）
      if top >= transcript_bottom {
        row_y = top
        continue
      }
      // all messages are left-aligned (user kept its role color bar)
      let line_left = content_left
      let bounds = desktop_rect(
        line_left,
        top,
        (content_right - line_left + 2.0).clamp(min=1.0, max=100000.0),
        height,
      )
      // 消息文本选择：登记行命中区，并在文字下方绘制高亮
      let si = ri - content_row_start
      if si >= 0 && si < spans.length() {
        let (line_txt, span_start, span_end) = spans[si]
        msg_line_rects.push((index, span_start, span_end, bounds))
        if sel_visible && index >= sel_m1 && index <= sel_m2 {
          let a0 = if index == sel_m1 { sel_o1 } else { span_start }
          let b0 = if index == sel_m2 { sel_o2 } else { span_end }
          let local_a = a0.clamp(min=span_start, max=span_end)
          let local_b = b0.clamp(min=span_start, max=span_end)
          if local_b > local_a {
            let x1 = line_left + desktop_prefix_width(line_txt, local_a - span_start, size)
            let x2 = line_left + desktop_prefix_width(line_txt, local_b - span_start, size)
            if x2 > x1 {
              e.quad(
                desktop_rect(x1, top + 1.0, x2 - x1, height - 2.0),
                theme.accent,
              )
            }
          }
        }
      }
      let id = e.id.val
      e.id.val = id + 1UL
      // 同一 sanitize 通道：wrap 已拆行，但消息文本里的 emoji 仍需剔除
      let safe_txt = desktop_sanitize_line(txt)
      let safe_txt = if safe_txt.length() > 1000 {
        @mooncoder.js_substr(safe_txt, 0, 1000) + "…"
      } else {
        safe_txt
      }
      let clamped = if size > 32.0 { 32.0 } else { size }
      // 与 emit_text 相同：文本原点吸附整物理像素（避免半像素重采样发虚）
      let snapped_bounds = desktop_rect(
        (bounds.left() * state.scale).floor() / state.scale,
        (bounds.top() * state.scale).floor() / state.scale,
        bounds.size().width(),
        bounds.size().height(),
      )
      match
        @scene.SceneItem::text(
          id,
          snapped_bounds,
          safe_txt,
          clamped,
          rcol,
          @scene.AffineTransform::identity(),
          1.0,
          None,
        ) {
        Ok(item) => rendered.push(item)
        Err(_) => ()
      }
      // fold headers register their hit rects for pointer handling
      if ri == reason_hdr {
        reasoning_rects.push((index, bounds))
      }
      if ri == tool_hdr {
        tool_rects.push((index, bounds))
      }
      row_y = top
    }
    if stop {
      break
    }
    row_y = row_y - MSG_PAD - MSG_GAP
  }
  // rendered was collected newest-first; push reversed so ids ascend visually
  for i = rendered.length() - 1; i >= 0; i = i - 1 {
    e.items.push(rendered[i])
  }
  // register fold-header hit rects for pointer handling
  let l0 = ctx.layout.val
  ctx.layout.val = {
    ..l0,
    reasoning_headers: reasoning_rects,
    tool_headers: tool_rects,
    msg_line_rects,
  }
}

/// 生成中排队的消息：输入框上方的小卡片列表（参考 DeepSeek Harness）。
/// 每张卡片带 ✕ 可单独移除；头部提示「生成结束后自动发送」，
/// 右侧提示 Ctrl+Enter 可插话并立即停止当前生成。
fn emit_queue(e : EmitCtx) -> Unit {
  let ctx = e.ctx
  let theme = e.theme
  let hp0 = e.hp0
  let rect = e.layout.queue_rect
  let queue = desktop_queue_active(ctx)
  let remove_rects : Array[(Int, @primitives.Rect)] = []
  let edit_rects : Array[(Int, @primitives.Rect)] = []
  let send_rects : Array[(Int, @primitives.Rect)] = []
  if queue.length() > 0 && rect.size().height() > 0.0 {
    let head = "已排队 \{queue.length()} 条 · 生成结束后自动发送"
    let hint = "✎ 编辑 · ➤ 立即发送 · Ctrl+Enter 插话"
    let hint_w = desktop_text_width(hint, 10.0)
    let show_hint = rect.size().width() > hint_w + 180.0
    let head_w = if show_hint {
      desktop_clamp(rect.size().width() - hint_w - 20.0, 20.0, 100000.0)
    } else {
      desktop_clamp(rect.size().width() - 6.0, 20.0, 100000.0)
    }
    e.text(
      desktop_rect(rect.left() + 2.0, rect.top() + 1.0, head_w, 16.0),
      head,
      10.0,
      theme.dim,
    )
    if show_hint {
      e.text(
        desktop_rect(
          rect.right() - hint_w - 2.0,
          rect.top() + 1.0,
          hint_w + 2.0,
          16.0,
        ),
        hint,
        10.0,
        theme.dim,
      )
    }
    let shown = queue.length().clamp(min=0, max=QUEUE_MAX_CARDS)
    // 右侧一排操作：✎ 编辑 / ➤ 立即发送 / ✕ 删除。
    let icon_w = 20.0
    let icon_gap = 2.0
    let right_pad = 4.0
    let del_x = rect.right() - right_pad - icon_w
    let send_x = del_x - icon_gap - icon_w
    let edit_x = send_x - icon_gap - icon_w
    let text_w = desktop_clamp(
      edit_x - icon_gap - (rect.left() + 10.0),
      1.0,
      100000.0,
    )
    let max_chars = (text_w / (SMALL_SIZE * 0.62)).to_int().clamp(min=1, max=400)
    for i in 0..<shown {
      let cy = rect.top() + QUEUE_HEADER_H + i.to_double() * QUEUE_CARD_H
      let card = desktop_rect(rect.left(), cy, rect.size().width(), 26.0)
      e.quad(card, theme.msg_user_bg)
      e.quad(
        desktop_rect(card.left(), card.top(), 3.0, card.size().height()),
        theme.accent,
      )
      e.text(
        desktop_rect(rect.left() + 10.0, cy + 5.0, text_w, 18.0),
        "⏳ " + desktop_clip_chars(queue[i], max_chars),
        SMALL_SIZE,
        theme.fg,
      )
      let er = desktop_rect(edit_x, cy + 4.0, icon_w, 18.0)
      let sr = desktop_rect(send_x, cy + 4.0, icon_w, 18.0)
      let xr = desktop_rect(del_x, cy + 4.0, icon_w, 18.0)
      e.text(
        desktop_rect(er.left() + 3.0, cy + 5.0, icon_w - 6.0, 16.0),
        "✎",
        SMALL_SIZE,
        if pt_in(er, hp0) { theme.accent } else { theme.dim },
      )
      e.text(
        desktop_rect(sr.left() + 3.0, cy + 5.0, icon_w - 6.0, 16.0),
        "➤",
        SMALL_SIZE,
        if pt_in(sr, hp0) { theme.accent } else { theme.dim },
      )
      e.text(
        desktop_rect(xr.left() + 3.0, cy + 5.0, icon_w - 6.0, 16.0),
        "✕",
        SMALL_SIZE,
        if pt_in(xr, hp0) { theme.danger } else { theme.dim },
      )
      edit_rects.push((i, er))
      send_rects.push((i, sr))
      remove_rects.push((i, xr))
    }
  }
  ctx.layout.val = {
    ..ctx.layout.val,
    queue_remove_rects: remove_rects,
    queue_edit_rects: edit_rects,
    queue_send_rects: send_rects,
  }
}

fn emit_input_box(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let content_left = e.layout.content_left
  let content_right = e.layout.content_right
  let send_x = e.layout.send_x
  let input_w = e.layout.input_w
  let input_height = e.layout.input_height
  let input_top = e.layout.input_top
  let send_rect = e.layout.send_rect
  // ---- Input box + send button ----
  // 焦点时边框用 accent，失焦用灰色边框
  let border_color = if state.input_focused {
    theme.accent
  } else {
    theme.border
  }
  e.quad(
    desktop_rect(
      content_left - 1.0,
      input_top - 1.0,
      input_w + 2.0,
      input_height + 2.0,
    ),
    border_color,
  )
  e.quad(
    desktop_rect(content_left, input_top, input_w, input_height),
    theme.input_box,
  )
  let input_lines = desktop_input_wrap(state.input, desktop_input_text_width(input_w))
  let input_line_rects : Array[(Int, String, @primitives.Rect)] = []
  let (isel_a, isel_b) = desktop_input_sel_range(state)
  let sel_on = state.input_focused && isel_b > isel_a
  let measured_input = state.input.length() <= 4000
  // 附件条占位（按钮行之下、文本行之上）：有附件时文本行整体下移一行
  let att_row_h = if state.attachments.length() > 0 { 30.0 } else { 0.0 }
  let att_remove_rects : Array[(Int, @primitives.Rect)] = []
  if state.attachments.length() > 0 {
    let mut chip_x = content_left + 12.0
    let chip_y = input_top + 34.0
    let chip_h = 24.0
    for ai, apath in state.attachments {
      let kind = desktop_att_kind(apath)
      let label = "\{desktop_att_tag(kind)} \{desktop_att_name(apath)}"
      let label_w = desktop_text_width(label, SMALL_SIZE).clamp(min=40.0, max=360.0)
      let chip_w = label_w + 26.0
      let chip_r = desktop_rect(chip_x, chip_y, chip_w, chip_h)
      e.quad(chip_r, theme.msg_user_bg)
      e.text(
        desktop_rect(chip_x + 8.0, chip_y + 4.0, label_w + 6.0, 18.0),
        label,
        SMALL_SIZE,
        if kind == 1 { theme.sys } else { theme.fg },
      )
      // ✕ 移除按钮（chip 右端）
      let xr = desktop_rect(chip_x + chip_w - 18.0, chip_y + 4.0, 16.0, 16.0)
      e.text(
        desktop_rect(xr.left(), xr.top() + 1.0, 16.0, 16.0),
        "✕",
        10.0,
        if pt_in(xr, hp0) { theme.danger } else { theme.dim },
      )
      att_remove_rects.push((ai, xr))
      chip_x = chip_x + chip_w + 6.0
      if chip_x > content_right - 80.0 {
        // 超宽横向截断（后续 chip 以 +N 表示）
        let more = state.attachments.length() - ai - 1
        if more > 0 {
          e.text(
            desktop_rect(chip_x, chip_y + 4.0, 80.0, 18.0),
            "+\{more} …",
            SMALL_SIZE,
            theme.dim,
          )
        }
        break
      }
    }
    let la = ctx.layout.val
    ctx.layout.val = { ..la, att_remove_rects }
  }
  // 输入框容器封顶 6 行：可视窗口（首行号）跟随光标所在行——光标行必须可见，
  // 超出容器的行不绘制（Bug：长文本溢出容器画到输入区外/状态栏上）。
  let visible_rows = 6
  let total_rows = input_lines.length()
  let max_view = if total_rows > visible_rows { total_rows - visible_rows } else { 0 }
  let (caret_row0, _) = desktop_input_caret_loc(input_lines, state.input_caret)
  let mut view = state.input_view_row
  let mut manual = state.input_view_manual
  if view > max_view {
    view = max_view
  }
  // 手动滚动后暂停自动跟随；只有光标位置变化（输入/点击/移动光标）才恢复跟随，
  // 否则向上翻看历史时会被“光标在末尾”立刻拉回底部。
  if manual && state.input_caret != state.input_manual_caret {
    manual = false
  }
  if !manual {
    if caret_row0 < view {
      view = caret_row0
    }
    if caret_row0 >= view + visible_rows {
      view = caret_row0 - visible_rows + 1
    }
    if view > max_view {
      view = max_view
    }
  }
  if view < 0 {
    view = 0
  }
  if view != state.input_view_row || manual != state.input_view_manual {
    ctx.state.val = { ..state, input_view_row: view, input_view_manual: manual }
  }
  for li, (line, line_start, line_end) in input_lines {
    if li < view || li >= view + visible_rows {
      // 容器裁剪：视口外的行不绘制（命中区也不注册）
      continue
    }
    let line_rect = desktop_rect(
      content_left + 12.0,
      input_top + 36.0 + att_row_h + (li - view).to_double() * LINE_HEIGHT,
      desktop_input_text_width(input_w),
      LINE_HEIGHT,
    )
    input_line_rects.push((line_start, line, line_rect))
    if sel_on {
      let s = if isel_a > line_start { isel_a } else { line_start }
      let eb = if isel_b < line_end { isel_b } else { line_end }
      if eb > s {
        let x1 = line_rect.left() + desktop_line_prefix_width(line, s - line_start, FONT_SIZE, measured_input)
        let x2 = line_rect.left() + desktop_line_prefix_width(line, eb - line_start, FONT_SIZE, measured_input)
        if x2 > x1 {
          e.quad(
            desktop_rect(x1, line_rect.top() + 1.0, x2 - x1, LINE_HEIGHT - 2.0),
            theme.accent,
          )
        }
      }
    }
    if line != "" {
      e.text(line_rect, line, FONT_SIZE, theme.fg)
    }
  }
  if state.input == "" && view == 0 {
    let mirror_session = state.active_session >= 0 &&
      state.active_session < state.sessions.length() &&
      state.sessions[state.active_session].integration != ""
    e.text(
      desktop_rect(content_left + 12.0, input_top + 36.0 + att_row_h, input_w - 24.0, 24.0),
      if mirror_session {
        "镜像会话只读：请在对应的外部客户端中回复"
      } else if state.busy {
        "生成中：Enter 加入队列 · Ctrl+Enter 插话发送"
      } else {
        "发消息或创建任务，/ 调用指令，@ 文件或对话"
      },
      FONT_SIZE,
      theme.dim,
    )
  }
  let l1 = ctx.layout.val
  ctx.layout.val = { ..l1, input_line_rects }
  // 输入框滚动条（内容超容器封顶时渲染）：轨道 4px @ 容器右缘内侧，
  // thumb 位置 = 视口在文本内容中的比例；与 transcript 滚动条同款样式。
  if max_view > 0 {
    let track_x = content_left + input_w - 8.0
    let track_top = input_top + 36.0 + att_row_h
    let track_h = visible_rows.to_double() * LINE_HEIGHT
    let track_r = desktop_rect(track_x, track_top, 4.0, track_h)
    let thumb_h = desktop_clamp(
      track_h * visible_rows.to_double() / total_rows.to_double(),
      16.0,
      track_h,
    )
    let thumb_y = track_r.top() + (view.to_double() / max_view.to_double()) * (track_h - thumb_h)
    let thumb_r = desktop_rect(track_x, thumb_y, 4.0, thumb_h)
    let dragging = ctx.input_scroll_grab.val is Some(_)
    e.quad(track_r, theme.border)
    e.quad(thumb_r, if dragging || pt_in(thumb_r, hp0) { theme.header } else { theme.dim })
    let l2 = ctx.layout.val
    ctx.layout.val = { ..l2, input_track_rect: track_r, input_thumb_rect: thumb_r }
  }
  // 输入光标：按实际 caret 位置绘制，500ms 闪烁；busy 隐藏；视口外不画
  if state.input_focused && !state.busy {
    let (ci, ccol) = desktop_input_caret_loc(input_lines, state.input_caret)
    if ci >= view && ci < view + visible_rows {
      let cline = input_lines[ci].0
      let blink_on = ((@mooncoder.js_now_ms() / 500.0) % 2.0) < 1.0
      if blink_on {
        let caret_x = content_left + 12.0 + desktop_line_prefix_width(cline, ccol, FONT_SIZE, measured_input)
        let caret_r = desktop_rect(
          caret_x,
          input_top + 36.0 + att_row_h + (ci - view).to_double() * LINE_HEIGHT + 2.0,
          2.0,
          LINE_HEIGHT - 4.0,
        )
        e.quad(caret_r, theme.accent)
      }
    }
  }
  // send button: idle+input = 发送（accent）；当前会话生成中 = ⏹ 停止（danger）；
  // 后台会话生成中且本会话空闲 = 正常发送（允许并发多会话生成）
  let active_gen = desktop_active_generating(state)
  let send_enabled = !active_gen && state.input != ""
  let send_white = desktop_c(255, 255, 255)
  let send_bg = if active_gen {
    theme.danger
  } else if send_enabled {
    theme.accent
  } else {
    theme.border
  }
  let send_fg = if active_gen {
    send_white
  } else if !send_enabled {
    theme.dim
  } else {
    send_white
  }
  // 窄窗口放不下发送按钮时（layout.send_visible = false）整块跳过：
  // 画出去只会压在输入框上（审计 P2）。回车仍可发送。
  if e.layout.send_visible {
    e.quad(send_rect, send_bg)
    e.text(
      desktop_rect(send_x + 14.0, input_top + input_height * 0.5 - 11.0, SEND_W - 22.0, 22.0),
      if active_gen { "⏹ 停止" } else { "发送 ↵" },
      FONT_SIZE,
      send_fg,
    )
  }
}

fn emit_scrollbar(e : EmitCtx) -> Unit {
  let theme = e.theme
  let ctx = e.ctx
  let track_rect = e.layout.track_rect
  let max_scroll = e.layout.max_scroll
  let thumb_rect = e.layout.thumb_rect
  // ---- Scrollbar ----
  if max_scroll > 0 {
    e.quad(track_rect, theme.border)
    e.quad(thumb_rect, if ctx.scroll_drag.val != None { theme.header } else { theme.dim })
  }
}

fn emit_input_tools(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let content_left = e.layout.content_left
  let input_w = e.layout.input_w
  let input_top = e.layout.input_top
  // ---- Input-row tool buttons: 附件 / 工作区▾ / 模型▾（输入框容器内部首行）----
  let btnrow_y = input_top + 5.0
  // 窄窗口下按钮行会一路画到输入框外面（审计 P2）：放不下就整块跳过，
  // 命中区给零矩形，pt_in 恒假。附件/工作区/模型在窄窗口里仍有键盘与菜单入口。
  let row_right = content_left + input_w - 6.0
  let att_ok = content_left + 78.0 <= row_right
  let ws_ok = content_left + 194.0 <= row_right
  let mdl_ok = content_left + 328.0 <= row_right
  let perm_ok = content_left + 470.0 <= row_right
  let att_rect = if att_ok {
    desktop_rect(content_left + 8.0, btnrow_y, 70.0, 22.0)
  } else {
    desktop_rect(0.0, 0.0, 0.0, 0.0)
  }
  let inp_ws_rect = if ws_ok {
    desktop_rect(content_left + 84.0, btnrow_y, 110.0, 22.0)
  } else {
    desktop_rect(0.0, 0.0, 0.0, 0.0)
  }
  let inp_model_rect = if mdl_ok {
    desktop_rect(content_left + 200.0, btnrow_y, 128.0, 22.0)
  } else {
    desktop_rect(0.0, 0.0, 0.0, 0.0)
  }
  let inp_perm_rect = if perm_ok {
    desktop_rect(content_left + 334.0, btnrow_y, 132.0, 22.0)
  } else {
    desktop_rect(0.0, 0.0, 0.0, 0.0)
  }
  let ws_open = ctx.panel_open.val == 1
  let mdl_open = ctx.panel_open.val == 2
  let perm_open = ctx.panel_open.val == 3
  if att_ok {
    e.quad(
      att_rect,
      if pt_in(att_rect, hp0) { theme.border } else { theme.panel },
    )
    e.text(
      desktop_rect(content_left + 10.0, btnrow_y + 3.0, 58.0, 16.0),
      "⊕ 附件",
      SMALL_SIZE,
      if pt_in(att_rect, hp0) { theme.header } else { theme.fg },
    )
  }
  if ws_ok {
    e.quad(
      inp_ws_rect,
      if pt_in(inp_ws_rect, hp0) || ws_open { theme.border } else { theme.panel },
    )
    e.text(
      desktop_rect(content_left + 86.0, btnrow_y + 3.0, 100.0, 16.0),
      "▤ " + desktop_basename(ctx.workspace_path.val),
      11.0,
      if ws_open { theme.header } else { theme.fg },
    )
  }
  if mdl_ok {
    e.quad(
      inp_model_rect,
      if pt_in(inp_model_rect, hp0) || mdl_open { theme.border } else { theme.panel },
    )
    e.text(
      desktop_rect(content_left + 202.0, btnrow_y + 3.0, 118.0, 16.0),
      "◈ \{ctx.ui.val.model} ▾",
      11.0,
      if mdl_open { theme.header } else { theme.fg },
    )
  }
  // 权限胶囊：工作区内修改 / 完全权限（点击展开两项下拉）
  if perm_ok {
    let pmode = desktop_permission_mode_normalize(ctx.ui.val.permission_mode)
    e.quad(
      inp_perm_rect,
      if pt_in(inp_perm_rect, hp0) || perm_open {
        theme.border
      } else {
        theme.panel
      },
    )
    e.text(
      desktop_rect(content_left + 340.0, btnrow_y + 3.0, 120.0, 16.0),
      "🛡 " + desktop_permission_mode_label(pmode) + " ▾",
      10.5,
      if pmode == "full" {
        theme.accent
      } else if perm_open {
        theme.header
      } else {
        theme.fg
      },
    )
  }
  // character count + keyboard hint on the right of the tool row（容器内右侧）
  if state.input != "" {
    let count = "\{desktop_char_count(state.input)} 字"
    let count_x = content_left + input_w - desktop_text_width(count, 11.0) - 12.0
    // 放不下（会压到按钮上）就不画
    let count_floor = if perm_ok {
      content_left + 470.0
    } else if mdl_ok {
      content_left + 334.0
    } else if ws_ok {
      content_left + 200.0
    } else if att_ok {
      content_left + 84.0
    } else {
      content_left
    }
    if count_x >= count_floor {
      e.text(
        desktop_rect(count_x, btnrow_y + 4.0, 100.0, 16.0),
        count,
        11.0,
        theme.dim,
      )
    }
  }
  // 本分区持有这三个命中区：必须在这里发布。
  // 拆分后一度漏了 —— 驱动把它们初始化成零矩形，emit_input_menus 里那段
  // 「注册」又写成 `att_rect: ctx.layout.val.att_rect`（读回自己 = 空操作），
  // 结果附件/工作区/模型三个按钮点不动，模型下拉面板也被定位到 x=0。
  ctx.layout.val = { ..ctx.layout.val, att_rect, inp_ws_rect, inp_model_rect, inp_perm_rect }
  // 首次发射时记一行命中区诊断：这三个按钮再「点不动」时，先看日志里
  // 是不是零矩形（未发布 / 宽度不足），比反复重启猜要快得多。
  if !g_input_tools_logged.val {
    g_input_tools_logged.val = true
    @mooncoder.log_debug(
      "input tools: w=\{state.width} input_w=\{input_w} att=\{att_ok} ws=\{ws_ok} mdl=\{mdl_ok} perm=\{perm_ok}",
    )
  }
}

///|
/// 命中区诊断只打一次（首次发射的第一帧）。
let g_input_tools_logged : Ref[Bool] = Ref(false)

fn emit_sidebar(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let toolbar_top = e.layout.toolbar_top
  // ---- Sessions sidebar (left, DeepSeek Harness 风格) ----
  let sidebar_item_rects : Array[(Int, @primitives.Rect)] = []
  let sidebar_del_rects : Array[(Int, @primitives.Rect)] = []
  let sidebar_toggle_rects : Array[(Int, @primitives.Rect)] = []
  let sidebar_ws_toggle_rects : Array[(String, @primitives.Rect)] = []
  let sidebar_ws_new_rects : Array[(String, @primitives.Rect)] = []
  let sidebar_menu_rects : Array[(Int, @primitives.Rect)] = []
  let mut sidebar_new_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut sidebar_new_ws_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut sidebar_search_icon_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut sidebar_refresh_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut sidebar_search_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  if ctx.sidebar_open.val {
    let mut hover_tip = ""
    let panel_top = toolbar_top + TOOLBAR_H
    let panel_h = (state.height - panel_top - STATUS_H).clamp(min=0.0, max=100000.0)
    e.quad(
      desktop_rect(0.0, panel_top, SIDEBAR_W, panel_h),
      theme.panel,
    )
    e.quad(
      desktop_rect(SIDEBAR_W, panel_top, 1.0, panel_h),
      theme.border,
    )
    // ---- 新建会话 ----
    sidebar_new_rect = desktop_rect(10.0, panel_top + 10.0, SIDEBAR_W - 20.0, 34.0)
    let new_hover = pt_in(sidebar_new_rect, hp0)
    e.quad(
      sidebar_new_rect,
      if new_hover { theme.msg_user_bg } else { theme.bg },
    )
    e.quad(
      desktop_rect(sidebar_new_rect.left(), sidebar_new_rect.top(), 3.0, 34.0),
      theme.accent,
    )
    e.text(
      desktop_rect(sidebar_new_rect.left() + 14.0, panel_top + 18.0, SIDEBAR_W - 46.0, 20.0),
      "＋  新对话",
      12.5,
      if new_hover { theme.header } else { theme.fg },
    )
    // ---- 导航：插件 / 自动化任务 / 更多 ----
    let menu_labels : Array[String] = ["◇  插件", "⏱  自动化任务", "⋯  更多"]
    let mut my = panel_top + 50.0
    for mi, label in menu_labels {
      let mr = desktop_rect(12.0, my, SIDEBAR_W - 24.0, 30.0)
      let mh = pt_in(mr, hp0)
      if mh {
        e.quad(mr, theme.msg_user_bg)
      }
      e.text(
        desktop_rect(22.0, my + 7.0, SIDEBAR_W - 44.0, 18.0),
        label,
        SMALL_SIZE,
        if mh { theme.header } else { theme.fg },
      )
      sidebar_menu_rects.push((mi, mr))
      my += 32.0
    }
    // ---- 工作区节标题：搜索 / 新建工作区 / 刷新 ----
    e.text(
      desktop_rect(14.0, panel_top + 152.0, SIDEBAR_W - 106.0, 16.0),
      "工作区",
      10.5,
      theme.dim,
    )
    sidebar_search_icon_rect = desktop_rect(SIDEBAR_W - 88.0, panel_top + 145.0, 26.0, 24.0)
    sidebar_new_ws_rect = desktop_rect(SIDEBAR_W - 60.0, panel_top + 145.0, 26.0, 24.0)
    sidebar_refresh_rect = desktop_rect(SIDEBAR_W - 32.0, panel_top + 145.0, 26.0, 24.0)
    let search_hover = pt_in(sidebar_search_icon_rect, hp0)
    if search_hover {
      e.quad(sidebar_search_icon_rect, theme.msg_user_bg)
      hover_tip = if desktop_sidebar_search_visible(state) { "收起搜索" } else { "搜索工作区或会话" }
    }
    e.text(
      desktop_rect(SIDEBAR_W - 82.0, panel_top + 148.0, 18.0, 18.0),
      "⌕",
      13.0,
      if state.sidebar_search_focus || search_hover { theme.accent } else { theme.dim },
    )
    let newws_hover = pt_in(sidebar_new_ws_rect, hp0)
    if newws_hover {
      e.quad(sidebar_new_ws_rect, theme.msg_user_bg)
      hover_tip = "新建工作区"
    }
    e.text(
      desktop_rect(SIDEBAR_W - 54.0, panel_top + 147.0, 18.0, 18.0),
      "＋",
      13.0,
      if newws_hover { theme.accent } else { theme.dim },
    )
    let ref_hover = pt_in(sidebar_refresh_rect, hp0)
    if ref_hover {
      e.quad(sidebar_refresh_rect, theme.msg_user_bg)
      hover_tip = "刷新会话列表"
    }
    e.text(
      desktop_rect(SIDEBAR_W - 26.0, panel_top + 148.0, 18.0, 18.0),
      "↻",
      12.0,
      if ref_hover { theme.accent } else { theme.dim },
    )
    // ---- 搜索框（聚焦中或已有搜索词时显示；再点搜索图标收起并清空）----
    let search_focus = state.sidebar_search_focus
    if desktop_sidebar_search_visible(state) {
      sidebar_search_rect = desktop_rect(10.0, panel_top + 172.0, SIDEBAR_W - 20.0, 30.0)
      e.quad(sidebar_search_rect, theme.bg)
      e.quad(
        desktop_rect(10.0, panel_top + 172.0, SIDEBAR_W - 20.0, 1.0),
        if search_focus { theme.accent } else { theme.border },
      )
      let search_text = if state.sidebar_query == "" { "搜索工作区或会话…" } else { state.sidebar_query }
      e.text(
        desktop_rect(20.0, panel_top + 179.0, SIDEBAR_W - 42.0, 18.0),
        search_text,
        SMALL_SIZE,
        if state.sidebar_query == "" { theme.dim } else { theme.fg },
      )
      if search_focus {
        e.quad(
          desktop_rect(
            (20.0 + desktop_text_width(state.sidebar_query, SMALL_SIZE) + 1.0).clamp(min=20.0, max=SIDEBAR_W - 24.0),
            panel_top + 178.0,
            1.0,
            18.0,
          ),
          theme.accent,
        )
      }
    }
    let q = desktop_ascii_lower(state.sidebar_query)
    let sessions = state.sessions
    let collapsed = ctx.sidebar_collapsed.val
    // 按工作区分组：工作区头可折叠；搜索同时匹配工作区名与会话标题。
    let rows = desktop_sidebar_rows(
      sessions,
      ctx.workspace_path.val,
      state.sidebar_query,
      collapsed,
      ctx.workspace_collapsed.val,
    )
    let list_rect = desktop_sidebar_list_rect(state)
    let list_top = list_rect.top()
    let list_h = list_rect.size().height()
    let list_bottom = list_top + list_h
    let content_h = desktop_sidebar_content_height(rows)
    let max_side_scroll = ((content_h - list_h).to_int()).clamp(min=0, max=1000000)
    let side_scroll = ctx.sidebar_scroll.val.clamp(min=0, max=max_side_scroll)
    let mut sidebar_track_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    let mut sidebar_thumb_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
    let mut sy = list_top - side_scroll.to_double()
    for row in rows {
      let rh = if row.kind == 0 {
        SIDEBAR_GROUP_H
      } else if row.kind == 2 {
        SIDEBAR_SUBGROUP_H
      } else {
        SIDEBAR_ROW_H
      }
      if sy < list_top || sy + rh <= list_top {
        sy += rh
        continue
      }
      if sy + 46.0 > list_bottom {
        break
      }
      if row.kind == 2 {
        // ---- 执行者小组头（点击折叠/展开同一父会话下的多个执行者）----
        let depth = row.depth
        let indent = (depth * 14).to_double()
        let gr = desktop_rect(12.0 + indent, sy, SIDEBAR_W - 20.0 - indent, SIDEBAR_SUBGROUP_H - 2.0)
        let gh = pt_in(gr, hp0)
        if gh {
          e.quad(gr, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(16.0 + indent, sy + 5.0, 14.0, 16.0),
          if row.collapsed { "▸" } else { "▾" },
          11.0,
          if gh { theme.header } else { theme.dim },
        )
        e.text(
          desktop_rect(30.0 + indent, sy + 5.0, SIDEBAR_W - 90.0 - indent, 16.0),
          row.label,
          10.5,
          if gh { theme.header } else { theme.fg },
        )
        let cnt = "\{row.count} 名"
        let cnt_w = desktop_text_width(cnt, 9.5)
        e.text(
          desktop_rect(SIDEBAR_W - 18.0 - cnt_w, sy + 5.0, cnt_w + 4.0, 16.0),
          cnt,
          9.5,
          theme.dim,
        )
        sidebar_ws_toggle_rects.push((row.key, gr))
      } else if row.kind == 0 {
        // ---- 工作区分组头（点击折叠/展开整组） ----
        let gr = desktop_rect(6.0, sy, SIDEBAR_W - 12.0, SIDEBAR_GROUP_H - 2.0)
        let gh = pt_in(gr, hp0)
        if gh {
          e.quad(gr, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(12.0, sy + 8.0, 14.0, 16.0),
          if row.collapsed { "▸" } else { "▾" },
          11.0,
          if gh { theme.header } else { theme.dim },
        )
        e.text(
          desktop_rect(28.0, sy + 7.0, SIDEBAR_W - 100.0, 18.0),
          row.label,
          11.0,
          if gh { theme.header } else { theme.fg },
        )
        let cnt = "\{row.count}"
        let cnt_w = desktop_text_width(cnt, 9.5)
        e.text(
          desktop_rect(SIDEBAR_W - 40.0 - cnt_w, sy + 8.0, cnt_w + 4.0, 16.0),
          cnt,
          9.5,
          theme.dim,
        )
        // 工作区头「＋」：在该工作区下新建会话（与数字同一水平中线）。
        let nbx = SIDEBAR_W - 21.0
        let nby = sy + 15.0
        let nbr = desktop_rect(nbx - 10.0, nby - 10.0, 20.0, 20.0)
        let nbh = pt_in(nbr, hp0)
        let plus_color = if nbh { theme.accent } else { theme.dim }
        if nbh {
          hover_tip = "在「\{row.label}」新建会话"
        }
        let arm = 4.0
        let thick = 1.0
        e.quad(desktop_rect(nbx - arm, nby - thick * 0.5, arm * 2.0, thick), plus_color)
        e.quad(desktop_rect(nbx - thick * 0.5, nby - arm, thick, arm * 2.0), plus_color)
        sidebar_ws_new_rects.push((row.workdir, nbr))
        sidebar_ws_toggle_rects.push((row.key, gr))
      } else {
        let i = row.idx
        let depth = row.depth
        let s = sessions[i]
      let is_child = depth > 0
      let indent = (depth * 14).to_double()
      let r = desktop_rect(8.0 + indent, sy, SIDEBAR_W - 16.0 - indent, 42.0)
      let del_r = desktop_rect(SIDEBAR_W - 34.0, sy + 11.0, 22.0, 20.0)
      let children = desktop_child_count(state, s.id)
      let has_children = children > 0
      // 搜索时临时展开，视觉上也显示展开态（▾），但点击仍会改折叠状态。
      let expanded = !desktop_sidebar_collapsed(collapsed, s.id) || q != ""
      let toggle_r = if has_children {
        desktop_rect(12.0 + indent, sy, 22.0, 42.0)
      } else {
        desktop_rect(0.0, 0.0, 0.0, 0.0)
      }
      let lead = if has_children { 10.0 } else { 0.0 }
      let active = i == state.active_session
      if active || pt_in(r, hp0) || pt_in(del_r, hp0) || pt_in(toggle_r, hp0) {
        e.quad(r, theme.msg_user_bg)
      }
      if active {
        e.quad(
          desktop_rect(8.0 + indent, sy + 6.0, 3.0, 30.0),
          theme.accent,
        )
      }
      if is_child {
        e.quad(
          desktop_rect(8.0 + indent - 8.0, sy + 6.0, 1.0, 30.0),
          theme.border,
        )
      }
      let item_fg = if state.busy && !active { theme.dim } else if active { theme.header } else { theme.fg }
      if has_children {
        e.text(
          desktop_rect(14.0 + indent, sy + 10.0, 16.0, 18.0),
          if expanded { "▾" } else { "▸" },
          12.0,
          if pt_in(toggle_r, hp0) { theme.header } else { theme.dim },
        )
      }
      e.text(
        desktop_rect(20.0 + indent + lead, sy + 10.0, 18.0, 18.0),
        if is_child { "◈" } else if s.integration != "" { "⇄" } else { "▣" },
        12.0,
        if is_child { theme.ai } else if active { theme.accent } else { theme.dim },
      )
      if s.generating {
        e.quad(
          desktop_rect(SIDEBAR_W - 22.0, sy + 9.0, 8.0, 8.0),
          desktop_c(76, 175, 80),
        )
      }
      e.text(
        desktop_rect(40.0 + indent + lead, sy + 5.0, SIDEBAR_W - 84.0 - indent - lead, 18.0),
        s.title,
        SMALL_SIZE,
        item_fg,
      )
      let rel = desktop_relative_time(s.created)
      let meta = if s.generating {
        "⟳ 生成中…"
      } else {
        let parts : Array[String] = []
        if is_child && s.agent_name != "" {
          parts.push("子智能体")
        }
        if s.integration != "" {
          parts.push("镜像")
        }
        if rel != "" {
          parts.push(rel)
        }
        parts.push("\{s.msgs.length()} 条")
        if s.summary != "" {
          parts.push("已压缩")
        }
        if children > 0 {
          parts.push("\{children} 子会话")
        }
        let meta_sb = StringBuilder()
        for pi, part in parts {
          if pi > 0 {
            meta_sb.write_string(" · ")
          }
          meta_sb.write_string(part)
        }
        meta_sb.to_string()
      }
      e.text(
        desktop_rect(40.0 + indent + lead, sy + 23.0, SIDEBAR_W - 80.0 - indent - lead, 14.0),
        meta,
        10.5,
        if s.generating { desktop_c(76, 175, 80) } else { theme.dim },
      )
      if pt_in(r, hp0) || pt_in(del_r, hp0) {
        e.text(
          desktop_rect(SIDEBAR_W - 32.0, sy + 12.0, 20.0, 18.0),
          "✕",
          SMALL_SIZE,
          if pt_in(del_r, hp0) { theme.danger } else { theme.dim },
        )
      }
      if pt_in(del_r, hp0) {
        hover_tip = "删除会话"
      }
      sidebar_item_rects.push((i, r))
      sidebar_del_rects.push((i, del_r))
      if has_children {
        sidebar_toggle_rects.push((s.id, toggle_r))
      }
      }
      sy += rh
    }
    if rows.length() == 0 {
      e.text(
        desktop_rect(22.0, list_top + 8.0, SIDEBAR_W - 44.0, 18.0),
        if q == "" { "（暂无会话）" } else { "（无匹配会话）" },
        SMALL_SIZE,
        theme.dim,
      )
    }
    // 侧栏会话列表滚动条（与会话区一致：可拖动 / 可点击轨道）
    if max_side_scroll > 0 && list_h > 0.0 && content_h > 0.0 {
      let track_x = SIDEBAR_W - 8.0
      sidebar_track_rect = desktop_rect(track_x, list_top, 4.0, list_h)
      let thumb_h = (list_h * list_h / content_h).clamp(min=24.0, max=list_h)
      let ratio = side_scroll.to_double() / max_side_scroll.to_double()
      let thumb_top = list_top + ratio * (list_h - thumb_h)
      sidebar_thumb_rect = desktop_rect(track_x, thumb_top, 4.0, thumb_h)
      e.quad(sidebar_track_rect, theme.border)
      e.quad(
        sidebar_thumb_rect,
        if ctx.sidebar_scroll_drag.val != None { theme.header } else { theme.dim },
      )
    }
    let l = ctx.layout.val
    ctx.layout.val = {
      ..l,
      sidebar_items: sidebar_item_rects,
      sidebar_del_rects,
      sidebar_new_rect,
      sidebar_refresh_rect,
      sidebar_search_rect,
      sidebar_new_ws_rect,
      sidebar_search_icon_rect,
      sidebar_ws_toggle_rects,
      sidebar_ws_new_rects,
      sidebar_menu_rects,
      sidebar_list_rect: desktop_rect(0.0, list_top, SIDEBAR_W, list_h),
      sidebar_track_rect,
      sidebar_thumb_rect,
      sidebar_scrollable: max_side_scroll,
      sidebar_toggle_rects,
    }
    // 「更多」弹出菜单（最后绘制，避免被搜索框/会话列表覆盖；DSH 风格）
    if ctx.more_menu_open.val {
      let mut anchor_bottom = panel_top + 152.0
      for _, (mk, mr) in sidebar_menu_rects {
        if mk == 2 {
          anchor_bottom = mr.bottom()
        }
      }
      let pm_l = 12.0
      let pm_w = 176.0
      let pm_y = anchor_bottom + 4.0
      let more_rects : Array[(Int, @primitives.Rect)] = []
      e.quad(desktop_rect(pm_l - 1.0, pm_y - 1.0, pm_w + 2.0, 66.0), theme.border)
      e.quad(desktop_rect(pm_l, pm_y, pm_w, 64.0), theme.panel)
      let more_items : Array[(Int, String)] = [(0, "⊕  浏览更多插件"), (1, "＋  创建你的插件")]
      for pair in more_items {
        let (ii, ilabel) = pair
        let ir = desktop_rect(pm_l + 2.0, pm_y + 2.0 + ii.to_double() * 30.0, pm_w - 4.0, 30.0)
        let ih = pt_in(ir, hp0)
        if ih {
          e.quad(ir, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(ir.left() + 10.0, ir.top() + 7.0, pm_w - 24.0, 18.0),
          ilabel,
          SMALL_SIZE,
          if ih { theme.header } else { theme.fg },
        )
        more_rects.push((ii, ir))
      }
      let lh5 = ctx.layout.val
      ctx.layout.val = { ..lh5, sidebar_more_rects: more_rects }
    } else {
      let lh5 = ctx.layout.val
      ctx.layout.val = { ..lh5, sidebar_more_rects: [] }
    }
    // 悬停提示：跟随指针的轻量 tooltip（侧栏「＋」按钮用）。
    if hover_tip != "" {
      let tw = desktop_text_width(hover_tip, 10.5)
      let bw = tw + 16.0
      let bx = (hp0.x + 14.0).clamp(min=4.0, max=state.width - bw - 4.0)
      let by = (hp0.y + 16.0).clamp(min=4.0, max=state.height - 26.0)
      e.quad(desktop_rect(bx - 1.0, by - 1.0, bw + 2.0, 22.0), theme.border)
      e.quad(desktop_rect(bx, by, bw, 20.0), theme.panel)
      e.text(
        desktop_rect(bx + 8.0, by + 4.0, tw + 4.0, 14.0),
        hover_tip,
        10.5,
        theme.fg,
      )
    }
  }
}

fn emit_workspace(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let toolbar_top = e.layout.toolbar_top
  // ---- Workspace panel (right) ----
  let mut workspace_refresh_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut workspace_pick_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut workspace_back_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut workspace_root_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let workspace_file_rects : Array[(String, @primitives.Rect)] = []
  let browse = ctx.workspace_browse_path.val
  if ctx.workspace_open.val {
    let px = state.width - WORKSPACE_W
    let panel_top = toolbar_top + TOOLBAR_H
    let panel_h = (state.height - panel_top - STATUS_H).clamp(min=0.0, max=100000.0)
    e.quad(
      desktop_rect(px, panel_top, WORKSPACE_W, panel_h),
      theme.panel,
    )
    e.quad(
      desktop_rect(px - 1.0, panel_top, 1.0, panel_h),
      theme.border,
    )
    e.text(
      desktop_rect(px + 12.0, panel_top + 9.0, WORKSPACE_W - 110.0, 18.0),
      "工作区",
      SMALL_SIZE,
      theme.header,
    )
    workspace_pick_rect = desktop_rect(px + WORKSPACE_W - 96.0, panel_top + 6.0, 54.0, 24.0)
    e.quad(
      workspace_pick_rect,
      if pt_in(workspace_pick_rect, hp0) { theme.border } else { theme.msg_user_bg },
    )
    e.text(
      desktop_rect(px + WORKSPACE_W - 84.0, panel_top + 9.0, 44.0, 18.0),
      "选择…",
      10.5,
      if pt_in(workspace_pick_rect, hp0) { theme.header } else { theme.fg },
    )
    workspace_refresh_rect = desktop_rect(px + WORKSPACE_W - 38.0, panel_top + 6.0, 28.0, 24.0)
    e.quad(
      workspace_refresh_rect,
      if pt_in(workspace_refresh_rect, hp0) { theme.border } else { theme.msg_user_bg },
    )
    e.text(
      desktop_rect(px + WORKSPACE_W - 31.0, panel_top + 9.0, 20.0, 18.0),
      "↻",
      SMALL_SIZE,
      if pt_in(workspace_refresh_rect, hp0) { theme.header } else { theme.fg },
    )
    e.text(
      desktop_rect(px + 12.0, panel_top + 31.0, WORKSPACE_W - 24.0, 16.0),
      browse,
      11.0,
      theme.dim,
    )
    e.text(
      desktop_rect(px + 12.0, panel_top + 50.0, WORKSPACE_W - 24.0, 14.0),
      "浏览不会改变代理工作目录 · Ctrl 点击插入路径",
      10.0,
      theme.dim,
    )
    let mut wy = panel_top + 70.0
    // 浏览路径偏离代理工作区时，提供一键回到根目录。
    if browse != ctx.workspace_path.val {
      let r = desktop_rect(px + 8.0, wy, WORKSPACE_W - 16.0, 19.0)
      let hovered = pt_in(r, hp0)
      if hovered {
        e.quad(r, theme.msg_user_bg)
      }
      e.text(
        desktop_rect(px + 12.0, wy + 2.0, WORKSPACE_W - 24.0, 16.0),
        "⌂  工作区根目录",
        12.0,
        if hovered { theme.accent } else { theme.dim },
      )
      workspace_root_rect = r
      wy += 20.0
    }
    // 上级目录（盘符根 / 相对路径不显示）
    let parent = desktop_parent_dir(browse)
    if parent != "" {
      let r = desktop_rect(px + 8.0, wy, WORKSPACE_W - 16.0, 19.0)
      let hovered = pt_in(r, hp0)
      if hovered {
        e.quad(r, theme.msg_user_bg)
      }
      e.text(
        desktop_rect(px + 12.0, wy + 2.0, WORKSPACE_W - 24.0, 16.0),
        "↰  上级目录",
        12.0,
        if hovered { theme.accent } else { theme.dim },
      )
      workspace_back_rect = r
      wy += 20.0
    }
    for f in ctx.workspace_files.val {
      if wy + 20.0 > state.height {
        break
      }
      let full = desktop_join_path(browse, f)
      let is_dir = @mooncoder.js_is_dir(full)
      let r = desktop_rect(px + 8.0, wy, WORKSPACE_W - 16.0, 19.0)
      let hovered = pt_in(r, hp0)
      if hovered {
        e.quad(r, theme.msg_user_bg)
      }
      e.text(
        desktop_rect(px + 12.0, wy + 2.0, WORKSPACE_W - 24.0, 16.0),
        (if is_dir { "▸ " } else { "· " }) + f,
        12.0,
        if is_dir { theme.header } else if hovered { theme.accent } else { theme.fg },
      )
      workspace_file_rects.push((f, r))
      wy += 20.0
    }
    if ctx.workspace_files.val.length() == 0 && parent == "" {
      e.text(
        desktop_rect(px + 12.0, wy, WORKSPACE_W - 24.0, 16.0),
        "（空）",
        12.0,
        theme.dim,
      )
    }
    let lw = ctx.layout.val
    ctx.layout.val = {
      ..lw,
      workspace_refresh_rect,
      workspace_pick_rect,
      workspace_back_rect,
      workspace_root_rect,
      workspace_file_rects,
    }
  }
}

fn emit_status_bar(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  // ---- Status bar (bottom) ----
  let status_top = state.height - STATUS_H
  e.quad(
    desktop_rect(0.0, status_top, state.width, STATUS_H),
    theme.panel,
  )
  e.quad(
    desktop_rect(0.0, status_top, state.width, 1.0),
    theme.border,
  )
  let status_dot = if state.busy { theme.sys } else { theme.ai }
  e.quad(
    desktop_rect(14.0, status_top + 10.0, 6.0, 6.0),
    status_dot,
  )
  let busy_secs = if state.busy {
    ((@mooncoder.js_now_ms() - state.busy_started) / 1000.0).to_int().clamp(min=0, max=100000)
  } else {
    0
  }
  // 状态栏：激活会话生成中 = 计时；后台会话生成中 = 提示「生成中: <名>（可切换）」
  let bg_gen_idx = desktop_any_generating(state)
  let bg_gen_name = if bg_gen_idx >= 0 && bg_gen_idx < state.sessions.length() {
    state.sessions[bg_gen_idx].title
  } else {
    ""
  }
  let status_label = if state.busy {
    "生成中 · \{busy_secs}s"
  } else if bg_gen_idx >= 0 {
    "生成中: \{bg_gen_name}（可切换）"
  } else {
    "就绪"
  }
  e.text(
    desktop_rect(26.0, status_top + 5.0, 260.0, 16.0),
    status_label,
    11.0,
    if state.busy || bg_gen_idx >= 0 { theme.sys } else { theme.fg },
  )
  // 窄窗口下状态栏左右两段会互相压叠（审计 P2：344 宽时「就绪 · 目录 · 模型」
  // 与「会话 N · 消息 N · 主题」直接叠字）。右侧段优先——它是状态，左侧 detail
  // 能让就让；右侧段也放不下时左侧只剩标签。
  let status_right = "会话 \{state.sessions.length()}  ·  消息 \{state.msgs.length()}  ·  \{desktop_theme_label(ctx.ui.val.theme)}"
  let sr_w = desktop_text_width(status_right, 11.0)
  let sr_x = (state.width - MARGIN - sr_w).clamp(min=MARGIN, max=100000.0)
  let label_w = desktop_text_width(status_label, 11.0)
  let detail_x = 26.0 + label_w
  let right_shown = sr_x > 26.0 + label_w + 8.0
  if right_shown {
    e.text(
      desktop_rect(sr_x, status_top + 5.0, sr_w + 6.0, 16.0),
      status_right,
      11.0,
      theme.dim,
    )
  }
  // detail 的右边界：右段画出来了就止于右段左侧，否则止于窗口右边距
  let detail_limit = if right_shown { sr_x } else { state.width - MARGIN }
  let status_detail = "  ·  \{desktop_basename(ctx.workspace_path.val)}  ·  \{ctx.ui.val.model}"
  let detail_w = desktop_text_width(status_detail, 11.0)
  if detail_x + detail_w + 8.0 <= detail_limit {
    e.text(
      desktop_rect(detail_x, status_top + 5.0, detail_w + 6.0, 16.0),
      status_detail,
      11.0,
      theme.dim,
    )
  }
}

fn emit_model_menu(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  // ---- Model dropdown overlay (on top of everything) ----
  let mut model_manage_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  if ctx.dropdown_open.val {
    let models = ctx.ui.val.models
    let has_global_key = ctx.ui.val.api_key != "" || ctx.fallback_key != ""
    let query = ctx.model_query.val
    let rows = desktop_model_menu_rows(models, ctx.ui.val.model, has_global_key, query=query)
    let panel_w = 330.0
    let panel_h = desktop_model_menu_height(rows)
    let panel_y = HEADER_H + 4.0
    let panel_x = (state.width - MARGIN - panel_w).clamp(min=MARGIN, max=100000.0)
    e.quad(
      desktop_rect(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0),
      theme.border,
    )
    e.quad(
      desktop_rect(panel_x, panel_y, panel_w, panel_h),
      theme.input_box,
    )
    // 顶部搜索框
    let search_r = desktop_rect(panel_x + 8.0, panel_y + 8.0, panel_w - 16.0, 28.0)
    e.quad(desktop_rect(search_r.left() - 1.0, search_r.top() - 1.0, search_r.size().width() + 2.0, search_r.size().height() + 2.0), theme.border)
    e.quad(search_r, theme.msg_user_bg)
    e.text(
      desktop_rect(search_r.left() + 10.0, search_r.top() + 5.0, search_r.size().width() - 20.0, 18.0),
      if query == "" { "搜索模型…" } else { query },
      SMALL_SIZE,
      if query == "" { theme.dim } else { theme.fg },
    )
    if query != "" {
      let cw = desktop_text_width(query, SMALL_SIZE)
      e.quad(
        desktop_rect((search_r.left() + 10.0 + cw + 1.0).clamp(min=search_r.left() + 10.0, max=search_r.right() - 4.0), search_r.top() + 5.0, 1.0, 18.0),
        theme.accent,
      )
    }
    let item_rects : Array[(Int, @primitives.Rect)] = []
    let mut ry = panel_y + 44.0
    for row in rows {
      let rh = if row.kind == 0 { 24.0 } else if row.kind == 3 { 34.0 } else { 30.0 }
      let item = desktop_rect(panel_x + 4.0, ry, panel_w - 8.0, rh - 2.0)
      let iw = item.size().width()
      if row.kind == 0 {
        e.quad(
          desktop_rect(item.left() + 8.0, ry + 10.0, 5.0, 5.0),
          theme.border,
        )
        e.text(
          desktop_rect(item.left() + 19.0, ry + 4.0, iw - 100.0, 16.0),
          row.label,
          10.0,
          theme.dim,
        )
        let cw = desktop_text_width(row.sub, 9.0)
        e.text(
          desktop_rect(item.left() + iw - cw - 8.0, ry + 4.0, cw + 4.0, 16.0),
          row.sub,
          9.0,
          theme.dim,
        )
      } else if row.kind == 1 {
        let hovered = pt_in(item, hp0)
        if row.selected {
          e.quad(item, theme.msg_ai_bg)
        } else if hovered {
          e.quad(item, theme.msg_user_bg)
        }
        if row.selected {
          e.quad(
            desktop_rect(item.left(), ry, 3.0, rh - 2.0),
            theme.accent,
          )
        }
        let dot_col = if row.configured {
          desktop_c(22, 163, 74)
        } else if row.inherited {
          theme.sys
        } else {
          desktop_c(220, 38, 38)
        }
        e.quad(
          desktop_rect(item.left() + 10.0, ry + 12.0, 6.0, 6.0),
          dot_col,
        )
        let sub_w = desktop_text_width(row.sub, 9.5)
        let right_pad = if row.selected { 24.0 } else { 8.0 }
        e.text(
          desktop_rect(item.left() + 24.0, ry + 11.0, (iw - 34.0 - sub_w - right_pad).clamp(min=0.0, max=100000.0), 18.0),
          row.label,
          SMALL_SIZE,
          if row.selected { theme.header } else { theme.fg },
        )
        e.text(
          desktop_rect(item.left() + iw - sub_w - right_pad, ry + 8.0, sub_w + 4.0, 14.0),
          row.sub,
          9.5,
          theme.dim,
        )
        if row.selected {
          e.text(
            desktop_rect(item.left() + iw - 20.0, ry + 7.0, 14.0, 16.0),
            "✓",
            11.0,
            theme.accent,
          )
        }
        item_rects.push((row.idx, item))
      } else if row.kind == 3 {
        e.text(
          desktop_rect(item.left() + 10.0, ry + 8.0, iw - 20.0, 18.0),
          row.label,
          SMALL_SIZE,
          theme.dim,
        )
      } else {
        e.quad(
          desktop_rect(panel_x + 8.0, ry - 3.0, panel_w - 16.0, 1.0),
          theme.border,
        )
        if pt_in(item, hp0) {
          e.quad(item, theme.msg_ai_bg)
        }
        e.text(
          desktop_rect(item.left() + 10.0, ry + 6.0, iw - 20.0, 18.0),
          row.label,
          SMALL_SIZE,
          if pt_in(item, hp0) { theme.header } else { theme.fg },
        )
        model_manage_rect = item
      }
      ry = ry + rh
    }
    let panel_rect = desktop_rect(panel_x, panel_y, panel_w, panel_h)
    let l = ctx.layout.val
    ctx.layout.val = { ..l, dropdown_items: item_rects, panel_rect, model_manage_rect }
  }
}

fn emit_input_menus(e : EmitCtx) -> Unit {
  let state = e.state
  let theme = e.theme
  let ctx = e.ctx
  let hp0 = e.hp0
  let toolbar_top = e.layout.toolbar_top
  let input_top = e.layout.input_top
  // ---- Input-row dropdown panels (topmost) ----
  if ctx.panel_open.val == 1 {
    let dirs = ctx.workspace_dirs.val
    let panel_w = 260.0
    // 最后一行固定是「选择其他目录…」，可跳出当前目录树向上/跨盘选择。
    let panel_h = (dirs.length() + 1).to_double() * 24.0 + 8.0
    let panel_x = ctx.layout.val.inp_ws_rect.left()
    let panel_y = input_top - panel_h - 6.0
    e.quad(
      desktop_rect(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0),
      theme.border,
    )
    e.quad(
      desktop_rect(panel_x, panel_y, panel_w, panel_h),
      theme.input_box,
    )
    let items : Array[(Int, @primitives.Rect)] = []
    for i, d in dirs {
      let r = desktop_rect(panel_x + 4.0, panel_y + 4.0 + i.to_double() * 24.0, panel_w - 8.0, 22.0)
      if pt_in(r, hp0) {
        e.quad(r, theme.msg_ai_bg)
      }
      e.text(
        desktop_rect(panel_x + 12.0, panel_y + 7.0 + i.to_double() * 24.0, panel_w - 24.0, 17.0),
        "▸ " + d,
        SMALL_SIZE,
        theme.fg,
      )
      items.push((i, r))
    }
    // 选择其他目录…（系统目录选择框）
    let pi = dirs.length()
    let pr = desktop_rect(panel_x + 4.0, panel_y + 4.0 + pi.to_double() * 24.0, panel_w - 8.0, 22.0)
    if dirs.length() > 0 {
      e.quad(
        desktop_rect(panel_x + 8.0, pr.top() - 1.0, panel_w - 16.0, 1.0),
        theme.border,
      )
    }
    if pt_in(pr, hp0) {
      e.quad(pr, theme.msg_ai_bg)
    }
    e.text(
      desktop_rect(panel_x + 12.0, panel_y + 7.0 + pi.to_double() * 24.0, panel_w - 24.0, 17.0),
      "🗁 选择其他目录…",
      SMALL_SIZE,
      if pt_in(pr, hp0) { theme.header } else { theme.accent },
    )
    items.push((pi, pr))
    let l = ctx.layout.val
    ctx.layout.val = {
      ..l,
      ws_panel_items: items,
      ws_panel_rect: desktop_rect(panel_x, panel_y, panel_w, panel_h),
    }
  }
  if ctx.panel_open.val == 2 {
    let models = ctx.ui.val.models
    let has_global_key = ctx.ui.val.api_key != "" || ctx.fallback_key != ""
    let query = ctx.model_query.val
    let rows = desktop_model_menu_rows(models, ctx.ui.val.model, has_global_key, query=query)
    let panel_w = 330.0
    let panel_h = desktop_model_menu_height(rows)
    let max_x = (state.width - MARGIN - panel_w).clamp(min=MARGIN, max=100000.0)
    let panel_x = desktop_clamp(ctx.layout.val.inp_model_rect.left(), MARGIN, max_x)
    let mut panel_y = input_top - panel_h - 6.0
    if panel_y < toolbar_top + TOOLBAR_H + 6.0 {
      panel_y = toolbar_top + TOOLBAR_H + 6.0
    }
    e.quad(
      desktop_rect(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0),
      theme.border,
    )
    e.quad(
      desktop_rect(panel_x, panel_y, panel_w, panel_h),
      theme.input_box,
    )
    // 顶部搜索框：按供应商 / 显示名 / 模型 ID 过滤
    let search_r = desktop_rect(panel_x + 8.0, panel_y + 8.0, panel_w - 16.0, 28.0)
    e.quad(
      desktop_rect(search_r.left() - 1.0, search_r.top() - 1.0, search_r.size().width() + 2.0, search_r.size().height() + 2.0),
      theme.border,
    )
    e.quad(search_r, theme.msg_user_bg)
    e.text(
      desktop_rect(search_r.left() + 10.0, search_r.top() + 5.0, search_r.size().width() - 20.0, 18.0),
      if query == "" { "搜索模型…" } else { query },
      SMALL_SIZE,
      if query == "" { theme.dim } else { theme.fg },
    )
    if query != "" {
      let cw = desktop_text_width(query, SMALL_SIZE)
      e.quad(
        desktop_rect(
          (search_r.left() + 10.0 + cw + 1.0).clamp(min=search_r.left() + 10.0, max=search_r.right() - 4.0),
          search_r.top() + 5.0,
          1.0,
          18.0,
        ),
        theme.accent,
      )
    }
    let items : Array[(Int, @primitives.Rect)] = []
    let mut mm_rect = ctx.layout.val.model_manage_rect
    let mut ry = panel_y + 44.0
    for row in rows {
      let rh = if row.kind == 0 { 24.0 } else if row.kind == 3 { 34.0 } else { 30.0 }
      let item = desktop_rect(panel_x + 4.0, ry, panel_w - 8.0, rh - 2.0)
      let iw = item.size().width()
      if row.kind == 0 {
        e.quad(
          desktop_rect(item.left() + 8.0, ry + 10.0, 5.0, 5.0),
          theme.border,
        )
        e.text(
          desktop_rect(item.left() + 19.0, ry + 4.0, iw - 100.0, 16.0),
          row.label,
          10.0,
          theme.dim,
        )
        let cw = desktop_text_width(row.sub, 9.0)
        e.text(
          desktop_rect(item.left() + iw - cw - 8.0, ry + 4.0, cw + 4.0, 16.0),
          row.sub,
          9.0,
          theme.dim,
        )
      } else if row.kind == 1 {
        let hovered = pt_in(item, hp0)
        if row.selected {
          e.quad(item, theme.msg_ai_bg)
        } else if hovered {
          e.quad(item, theme.msg_user_bg)
        }
        if row.selected {
          e.quad(
            desktop_rect(item.left(), ry, 3.0, rh - 2.0),
            theme.accent,
          )
        }
        let dot_col = if row.configured {
          desktop_c(22, 163, 74)
        } else if row.inherited {
          theme.sys
        } else {
          desktop_c(220, 38, 38)
        }
        e.quad(
          desktop_rect(item.left() + 10.0, ry + 12.0, 6.0, 6.0),
          dot_col,
        )
        let sub_w = desktop_text_width(row.sub, 9.5)
        let right_pad = if row.selected { 24.0 } else { 8.0 }
        e.text(
          desktop_rect(item.left() + 24.0, ry + 11.0, (iw - 34.0 - sub_w - right_pad).clamp(min=0.0, max=100000.0), 18.0),
          row.label,
          SMALL_SIZE,
          if row.selected { theme.header } else { theme.fg },
        )
        e.text(
          desktop_rect(item.left() + iw - sub_w - right_pad, ry + 8.0, sub_w + 4.0, 14.0),
          row.sub,
          9.5,
          theme.dim,
        )
        if row.selected {
          e.text(
            desktop_rect(item.left() + iw - 20.0, ry + 7.0, 14.0, 16.0),
            "✓",
            11.0,
            theme.accent,
          )
        }
        items.push((row.idx, item))
      } else if row.kind == 3 {
        e.text(
          desktop_rect(item.left() + 10.0, ry + 8.0, iw - 20.0, 18.0),
          row.label,
          SMALL_SIZE,
          theme.dim,
        )
      } else {
        e.quad(
          desktop_rect(panel_x + 8.0, ry - 3.0, panel_w - 16.0, 1.0),
          theme.border,
        )
        if pt_in(item, hp0) {
          e.quad(item, theme.msg_ai_bg)
        }
        e.text(
          desktop_rect(item.left() + 10.0, ry + 6.0, iw - 20.0, 18.0),
          row.label,
          SMALL_SIZE,
          if pt_in(item, hp0) { theme.header } else { theme.fg },
        )
        mm_rect = item
      }
      ry = ry + rh
    }
    let l = ctx.layout.val
    ctx.layout.val = {
      ..l,
      model_panel_items: items,
      model_panel_rect: desktop_rect(panel_x, panel_y, panel_w, panel_h),
      model_search_rect: search_r,
      model_manage_rect: mm_rect,
    }
  }
  if ctx.panel_open.val == 3 {
    // 权限模式下拉：两项（工作区内修改 / 完全权限），每项两行说明。
    let cur = desktop_permission_mode_normalize(ctx.ui.val.permission_mode)
    let panel_w = 320.0
    let item_h = 46.0
    let panel_h = item_h * 2.0 + 8.0
    let max_x = (state.width - MARGIN - panel_w).clamp(min=MARGIN, max=100000.0)
    let panel_x = desktop_clamp(ctx.layout.val.inp_perm_rect.left(), MARGIN, max_x)
    let mut panel_y = input_top - panel_h - 6.0
    if panel_y < toolbar_top + TOOLBAR_H + 6.0 {
      panel_y = toolbar_top + TOOLBAR_H + 6.0
    }
    e.quad(
      desktop_rect(panel_x - 1.0, panel_y - 1.0, panel_w + 2.0, panel_h + 2.0),
      theme.border,
    )
    e.quad(
      desktop_rect(panel_x, panel_y, panel_w, panel_h),
      theme.input_box,
    )
    let items : Array[(Int, @primitives.Rect)] = []
    let modes = ["workspace", "full"]
    for i, mode in modes {
      let r = desktop_rect(
        panel_x + 4.0,
        panel_y + 4.0 + i.to_double() * item_h,
        panel_w - 8.0,
        item_h - 4.0,
      )
      let hovered = pt_in(r, hp0)
      if mode == cur {
        e.quad(r, theme.msg_ai_bg)
        e.quad(desktop_rect(r.left(), r.top(), 3.0, r.size().height()), theme.accent)
      } else if hovered {
        e.quad(r, theme.msg_user_bg)
      }
      e.text(
        desktop_rect(r.left() + 12.0, r.top() + 7.0, panel_w - 32.0, 17.0),
        if mode == "full" { "⚠ 完全权限" } else { "🛡 工作区内修改" },
        SMALL_SIZE,
        if mode == cur { theme.header } else { theme.fg },
      )
      e.text(
        desktop_rect(r.left() + 12.0, r.top() + 25.0, panel_w - 32.0, 15.0),
        desktop_permission_mode_hint(mode),
        9.5,
        theme.dim,
      )
      items.push((i, r))
    }
    let l = ctx.layout.val
    ctx.layout.val = {
      ..l,
      perm_panel_items: items,
      perm_panel_rect: desktop_rect(panel_x, panel_y, panel_w, panel_h),
    }
  }
  // 输入行三个按钮的命中区由 emit_input_tools 发布，这里不再重复注册。
}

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
    let nav_labels : Array[String] = ["通用", "模型", "权限", "插件", "协作", "集成", "会话"]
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
        "在 \{desktop_join_path(base, "plugins")} 放置 plugin.json 即可接入自定义工具（保存后生效）",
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
          "插件工具会以 plugin_<插件>_<工具> 的名字提供给模型。",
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
          let sub = if p.description() != "" {
            p.description() + " · " + ptools.length().to_string() + " 个工具"
          } else {
            ptools.length().to_string() + " 个工具 · " + tnames.to_string()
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
        "单 Agent 与执行阶段每次响应的最大工具调用轮数",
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
      e.quad(tool_plus, if sd.tool_rounds >= 64 { theme.msg_user_bg } else if pt_in(tool_plus, hp0) { theme.msg_ai_bg } else { theme.panel })
      e.text(desktop_rect(tool_plus.left() + 8.0, cy + 17.0, 14.0, 16.0), "＋", 12.0, if sd.tool_rounds >= 64 { theme.dim } else { theme.fg })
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
