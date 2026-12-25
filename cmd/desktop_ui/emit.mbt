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
  let tool_entry_rects : Array[(Int, Int, @primitives.Rect)] = []
  let diff_header_rects : Array[(Int, Int, @primitives.Rect)] = []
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
    let tool_rows_start = rows.length()
    let tool_entry_rows : Array[Int] = []
    if msg.tool_log.length() > 0 {
      tool_hdr = rows.length()
      let head = if msg.show_tools {
        "▾ 工具调用（\{msg.tool_log.length()}）"
      } else {
        "▸ 工具调用（\{msg.tool_log.length()}）"
      }
      rows.push((head, SMALL_SIZE, theme.dim))
      // 整组头行本身不可按单条折叠，占一个 -1 保持与 rows 下标对齐
      tool_entry_rows.push(-1)
      if msg.show_tools {
        for ti, entry in msg.tool_log {
          // 多行结果默认折叠为一行头部（像 diff 卡片），点击头部再展开正文
          let foldable = desktop_tool_entry_foldable(entry)
          let expanded = desktop_tool_entry_expanded(msg, ti)
          for l in desktop_wrap_cached(
            ctx,
            "\{index}:t\{ti}:h",
            desktop_tool_entry_header(entry, foldable && expanded),
            text_w,
            SMALL_SIZE,
          ) {
            rows.push((l, SMALL_SIZE, theme.dim))
            // 可折叠条目的头部行整段可点（首行可能因宽度换行成多行）
            tool_entry_rows.push(if foldable { ti } else { -1 })
          }
          if foldable && expanded {
            let body = desktop_tool_entry_body(entry)
            if body != "" {
              for l in desktop_wrap_cached(
                ctx,
                "\{index}:t\{ti}:b",
                body,
                text_w,
                SMALL_SIZE,
              ) {
                rows.push((l, SMALL_SIZE, theme.dim))
                tool_entry_rows.push(-1)
              }
            }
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
    // 文件改动卡片（类似 OpenCode）：默认折叠为一行路径 + 增删统计，点击展开逐行 diff。
    let diff_rows_start = rows.length()
    let diff_row_bgs : Array[@primitives.Color?] = []
    let diff_row_hdr : Array[Int] = []
    for di, d in msg.diffs {
      let head =
        (if d.expanded { "▾ " } else { "▸ " }) +
        d.path +
        "  +" +
        d.additions.to_string() +
        " -" +
        d.deletions.to_string()
      rows.push((head, SMALL_SIZE, theme.header))
      diff_row_bgs.push(Some(theme.panel))
      diff_row_hdr.push(di)
      if d.expanded {
        for li, ln in d.lines {
          let (fg, bg) = match ln.kind {
            "add" => (theme.diff_add_fg, Some(theme.diff_add_bg))
            "del" => (theme.diff_del_fg, Some(theme.diff_del_bg))
            "meta" => (theme.dim, None)
            _ => (theme.fg, None)
          }
          for l in desktop_wrap_cached(
            ctx,
            "\{index}:d\{di}:\{li}",
            desktop_diff_line_display(ln),
            text_w,
            SMALL_SIZE,
          ) {
            rows.push((l, SMALL_SIZE, fg))
            diff_row_bgs.push(bg)
            diff_row_hdr.push(-1)
          }
        }
      }
    }
    let diff_row_count = rows.length() - diff_rows_start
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
      let diff_row_idx = ri - diff_rows_start
      let mut diff_hdr_di = -1
      if diff_row_idx >= 0 && diff_row_idx < diff_row_count {
        diff_hdr_di = diff_row_hdr[diff_row_idx]
        match diff_row_bgs[diff_row_idx] {
          Some(bg) => {
            let bottom = if top + height > transcript_bottom { transcript_bottom } else { top + height }
            let clipped_h = bottom - top
            if clipped_h > 0.0 {
              e.quad(
                desktop_rect(
                  content_left - 6.0,
                  top,
                  content_right - content_left + 12.0,
                  clipped_h,
                ),
                bg,
              )
            }
          }
          None => ()
        }
      }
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
      let tool_row_idx = ri - tool_rows_start
      if tool_row_idx >= 0 && tool_row_idx < tool_entry_rows.length() {
        let ei = tool_entry_rows[tool_row_idx]
        if ei >= 0 {
          tool_entry_rects.push((index, ei, bounds))
        }
      }
      if diff_hdr_di >= 0 {
        diff_header_rects.push((index, diff_hdr_di, bounds))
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
    tool_entry_headers: tool_entry_rects,
    diff_headers: diff_header_rects,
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
  let ws_w = e.layout.workspace_w
  // ---- Workspace panel (right) ----
  let mut workspace_refresh_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut workspace_pick_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut workspace_back_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut workspace_root_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let workspace_file_rects : Array[(String, @primitives.Rect)] = []
  let workspace_tab_rects : Array[(String, @primitives.Rect)] = []
  let workspace_tab_close_rects : Array[(String, @primitives.Rect)] = []
  let mut browser_url_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut browser_back_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut browser_forward_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut browser_reload_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut browser_body_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut preview_body_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut ws_panel_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let mut ws_content_rect = desktop_rect(0.0, 0.0, 0.0, 0.0)
  let browse = ctx.workspace_browse_path.val
  if ctx.workspace_open.val {
    let px = state.width - ws_w
    let panel_top = toolbar_top + TOOLBAR_H
    let panel_h = (state.height - panel_top - STATUS_H).clamp(min=0.0, max=100000.0)
    let panel_bottom = panel_top + panel_h
    ws_panel_rect = desktop_rect(px, panel_top, ws_w, panel_h)
    e.quad(ws_panel_rect, theme.panel)
    e.quad(
      desktop_rect(px - 1.0, panel_top, 1.0, panel_h),
      theme.border,
    )
    // 左边界左右拖动调节宽度：悬停或拖动时高亮 2px 竖条
    let resize_r = desktop_rect(px - 3.0, panel_top, 6.0, panel_h)
    if ctx.workspace_resize_drag.val || pt_in(resize_r, hp0) {
      e.quad(
        desktop_rect(px - 1.0, panel_top, 2.0, panel_h),
        theme.accent,
      )
    }
    let content_top = panel_top + WP_TAB_H
    let content_h = (panel_bottom - content_top).clamp(min=0.0, max=100000.0)
    ws_content_rect = desktop_rect(px, content_top, ws_w, content_h)
    e.quad(
      desktop_rect(px, content_top - 1.0, ws_w, 1.0),
      theme.border,
    )
    // ---- 顶部标签栏：浏览器 / 已打开的文件 / 文件列表 ----
    let tab_y = panel_top + 4.0
    let tab_h = WP_TAB_H - 8.0
    let tx0 = px + 4.0
    let browser_w = 50.0
    let files_w = 40.0
    let files_x = px + ws_w - 4.0 - files_w
    let p_gap = 2.0
    let previews = ctx.workspace_preview_tabs.val
    let p_start = tx0 + browser_w + p_gap
    let p_avail = (files_x - p_gap - p_start).clamp(min=0.0, max=100000.0)
    let p_count = previews.length()
    let p_w = if p_count > 0 {
      ((p_avail - p_gap * (p_count - 1).to_double()) / p_count.to_double()).clamp(
        min=0.0,
        max=100000.0,
      )
    } else {
      0.0
    }
    let tab_items : Array[(String, String, @primitives.Rect)] = []
    tab_items.push(("browser", "浏览器", desktop_rect(tx0, tab_y, browser_w, tab_h)))
    for k, t in previews {
      tab_items.push((
        "file:" + t.path,
        t.title,
        desktop_rect(p_start + k.to_double() * (p_w + p_gap), tab_y, p_w, tab_h),
      ))
    }
    tab_items.push(("files", "文件", desktop_rect(files_x, tab_y, files_w, tab_h)))
    let active_tab = ctx.workspace_tab.val
    for _, (key, label, rect) in tab_items {
      let rect_w = rect.size().width()
      if rect_w < 1.0 {
        continue
      }
      let active = active_tab == key
      let hovered = pt_in(rect, hp0)
      let is_preview = key.has_prefix("file:")
      // 预览标签右侧留出 ✕ 关闭按钮；标签过窄时只留极小空隙避免误触。
      let show_close = is_preview && rect_w >= 30.0
      let close_r = desktop_rect(
        rect.left() + (rect_w - 17.0).clamp(min=0.0, max=100000.0),
        rect.top() + 2.0,
        15.0,
        (rect.size().height() - 2.0).clamp(min=1.0, max=100000.0),
      )
      if active {
        e.quad(rect, theme.msg_ai_bg)
      } else if hovered {
        e.quad(rect, theme.msg_user_bg)
      }
      if active {
        e.quad(
          desktop_rect(
            rect.left() + 2.0,
            rect.top() + rect.size().height() - 2.0,
            (rect_w - 4.0).clamp(min=1.0, max=100000.0),
            2.0,
          ),
          theme.accent,
        )
      }
      let label_w = if show_close { rect_w - 24.0 } else { rect_w - 10.0 }
      e.text(
        desktop_rect(
          rect.left() + 5.0,
          rect.top() + 5.0,
          label_w.clamp(min=1.0, max=100000.0),
          16.0,
        ),
        label,
        10.5,
        if active {
          theme.header
        } else if hovered {
          theme.accent
        } else {
          theme.fg
        },
      )
      if show_close {
        let close_hover = pt_in(close_r, hp0)
        if close_hover {
          e.quad(close_r, theme.border)
        }
        e.text(
          desktop_rect(close_r.left() + 3.0, close_r.top() + 3.0, 12.0, 14.0),
          "✕",
          9.5,
          if close_hover {
            theme.danger
          } else {
            theme.dim
          },
        )
        workspace_tab_close_rects.push((key, close_r))
      }
      workspace_tab_rects.push((key, rect))
    }
    // ---- 内容区 ----
    if active_tab == "browser" {
      let b = ctx.browser.val
      let nav_y = content_top + 6.0
      let btn_h = 24.0
      let back_r = desktop_rect(px + 8.0, nav_y, 22.0, btn_h)
      let fwd_r = desktop_rect(px + 32.0, nav_y, 22.0, btn_h)
      let reload_r = desktop_rect(px + 56.0, nav_y, 22.0, btn_h)
      let url_r = desktop_rect(
        px + 82.0,
        nav_y,
        (ws_w - 82.0 - 8.0).clamp(min=1.0, max=100000.0),
        btn_h,
      )
      browser_back_rect = back_r
      browser_forward_rect = fwd_r
      browser_reload_rect = reload_r
      browser_url_rect = url_r
      let can_back = desktop_browser_can_back(b)
      let hover_back = can_back && pt_in(back_r, hp0)
      e.quad(back_r, if hover_back { theme.border } else { theme.msg_user_bg })
      e.text(
        desktop_rect(back_r.left() + 6.0, back_r.top() + 4.0, 16.0, 16.0),
        "←",
        12.0,
        if !can_back { theme.dim } else if hover_back { theme.header } else { theme.fg },
      )
      let can_fwd = desktop_browser_can_forward(b)
      let hover_fwd = can_fwd && pt_in(fwd_r, hp0)
      e.quad(fwd_r, if hover_fwd { theme.border } else { theme.msg_user_bg })
      e.text(
        desktop_rect(fwd_r.left() + 6.0, fwd_r.top() + 4.0, 16.0, 16.0),
        "→",
        12.0,
        if !can_fwd { theme.dim } else if hover_fwd { theme.header } else { theme.fg },
      )
      let hover_reload = pt_in(reload_r, hp0)
      e.quad(reload_r, if hover_reload { theme.border } else { theme.msg_user_bg })
      e.text(
        desktop_rect(reload_r.left() + 5.0, reload_r.top() + 4.0, 16.0, 16.0),
        "↻",
        12.0,
        if hover_reload { theme.header } else { theme.fg },
      )
      e.input_field(
        url_r,
        b.url_input,
        b.url_input,
        b.caret,
        b.anchor,
        b.focused,
        "输入 HTTP(S) 地址",
        11.0,
      )
      let body_top = nav_y + btn_h + 8.0
      let body_bottom = panel_bottom - 4.0
      let body_h = (body_bottom - body_top).clamp(min=0.0, max=100000.0)
      let body_r = desktop_rect(px + 8.0, body_top, ws_w - 16.0, body_h)
      browser_body_rect = body_r
      let row_x = px + 12.0
      let row_w = desktop_workspace_content_width(ws_w)
      let row_h = LINE_HEIGHT
      if b.loading {
        e.text(
          desktop_rect(row_x, body_top + 4.0, row_w, 18.0),
          "正在加载…",
          11.0,
          theme.dim,
        )
        if b.current_url != "" {
          let mut ly = body_top + 24.0
          for l in desktop_wrap_width(b.current_url, row_w, 10.5) {
            if ly + row_h > body_bottom {
              break
            }
            e.text(desktop_rect(row_x, ly, row_w, row_h), l, 10.5, theme.dim)
            ly += row_h
          }
        }
      } else if b.error != "" {
        let mut ey = body_top + 4.0
        for l in desktop_wrap_width("加载失败：" + b.error, row_w, 11.0) {
          if ey + row_h > body_bottom {
            break
          }
          e.text(desktop_rect(row_x, ey, row_w, row_h), l, 11.0, theme.danger)
          ey += row_h
        }
      } else if !b.has_page {
        e.text(
          desktop_rect(row_x, body_top + 8.0, row_w, 18.0),
          "输入 HTTP(S) 地址开始浏览",
          11.0,
          theme.dim,
        )
      } else {
        let mut rows_top = body_top + 2.0
        let head = if b.title != "" { b.title } else { b.current_url }
        if head != "" {
          e.quad(
            desktop_rect(px + 8.0, body_top, ws_w - 16.0, row_h),
            theme.msg_ai_bg,
          )
          e.text(desktop_rect(row_x, body_top, row_w, row_h), head, 11.0, theme.header)
          rows_top = body_top + row_h + 2.0
        }
        let rows = b.rows
        let max_scroll = (rows.length() - 1).clamp(min=0, max=100000)
        let start = b.scroll.clamp(min=0, max=max_scroll)
        let mut idx = start
        let mut ry = rows_top
        while idx < rows.length() && ry + row_h <= body_bottom + 0.5 {
          e.text(desktop_rect(row_x, ry, row_w, row_h), rows[idx], 11.0, theme.fg)
          ry += row_h
          idx += 1
        }
      }
    } else if active_tab.has_prefix("file:") {
      let file_path = @mooncoder.js_substr(active_tab, 5, active_tab.length() - 5)
      let tabs = ctx.workspace_preview_tabs.val
      let mut found_idx = -1
      for i, t in tabs {
        if found_idx < 0 && desktop_same_path(t.path, file_path) {
          found_idx = i
        }
      }
      if found_idx >= 0 {
        let tab = tabs[found_idx]
        let head_y = content_top + 6.0
        e.text(
          desktop_rect(px + 12.0, head_y, ws_w - 24.0, 18.0),
          tab.path,
          10.0,
          theme.dim,
        )
        let body_top = head_y + 20.0
        let body_bottom = panel_bottom - 4.0
        let body_h = (body_bottom - body_top).clamp(min=0.0, max=100000.0)
        let body_r = desktop_rect(px + 8.0, body_top, ws_w - 16.0, body_h)
        preview_body_rect = body_r
        let row_x = px + 12.0
        let row_w = desktop_workspace_content_width(ws_w)
        let row_h = LINE_HEIGHT
        let rows = tab.rows
        let max_scroll = (rows.length() - 1).clamp(min=0, max=100000)
        let start = tab.scroll.clamp(min=0, max=max_scroll)
        let mut idx = start
        let mut ry = body_top
        let txt_col = if tab.error != "" { theme.danger } else { theme.fg }
        while idx < rows.length() && ry + row_h <= body_bottom + 0.5 {
          e.text(desktop_rect(row_x, ry, row_w, row_h), rows[idx], 11.0, txt_col)
          ry += row_h
          idx += 1
        }
      } else {
        e.text(
          desktop_rect(px + 12.0, content_top + 12.0, ws_w - 24.0, 18.0),
          "（文件标签已失效）",
          11.0,
          theme.dim,
        )
      }
    } else {
      // ---- 文件列表标签（保留原有 选择… / ↻ 控件与浏览行为）----
      workspace_pick_rect = desktop_rect(px + ws_w - 96.0, content_top + 6.0, 54.0, 24.0)
      e.quad(
        workspace_pick_rect,
        if pt_in(workspace_pick_rect, hp0) { theme.border } else { theme.msg_user_bg },
      )
      e.text(
        desktop_rect(px + ws_w - 84.0, content_top + 9.0, 44.0, 18.0),
        "选择…",
        10.5,
        if pt_in(workspace_pick_rect, hp0) { theme.header } else { theme.fg },
      )
      workspace_refresh_rect = desktop_rect(px + ws_w - 38.0, content_top + 6.0, 28.0, 24.0)
      e.quad(
        workspace_refresh_rect,
        if pt_in(workspace_refresh_rect, hp0) { theme.border } else { theme.msg_user_bg },
      )
      e.text(
        desktop_rect(px + ws_w - 31.0, content_top + 9.0, 20.0, 18.0),
        "↻",
        SMALL_SIZE,
        if pt_in(workspace_refresh_rect, hp0) { theme.header } else { theme.fg },
      )
      e.text(
        desktop_rect(px + 12.0, content_top + 31.0, ws_w - 24.0, 16.0),
        browse,
        11.0,
        theme.dim,
      )
      e.text(
        desktop_rect(px + 12.0, content_top + 50.0, ws_w - 24.0, 14.0),
        "浏览不会改变代理工作目录 · Ctrl 点击插入路径",
        10.0,
        theme.dim,
      )
      let mut wy = content_top + 70.0
      // 浏览路径偏离代理工作区时，提供一键回到根目录。
      if browse != ctx.workspace_path.val {
        let r = desktop_rect(px + 8.0, wy, ws_w - 16.0, 19.0)
        let hovered = pt_in(r, hp0)
        if hovered {
          e.quad(r, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(px + 12.0, wy + 2.0, ws_w - 24.0, 16.0),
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
        let r = desktop_rect(px + 8.0, wy, ws_w - 16.0, 19.0)
        let hovered = pt_in(r, hp0)
        if hovered {
          e.quad(r, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(px + 12.0, wy + 2.0, ws_w - 24.0, 16.0),
          "↰  上级目录",
          12.0,
          if hovered { theme.accent } else { theme.dim },
        )
        workspace_back_rect = r
        wy += 20.0
      }
      for f in ctx.workspace_files.val {
        if wy + 20.0 > panel_bottom - 2.0 {
          break
        }
        let full = desktop_join_path(browse, f)
        let is_dir = @mooncoder.js_is_dir(full)
        let r = desktop_rect(px + 8.0, wy, ws_w - 16.0, 19.0)
        let hovered = pt_in(r, hp0)
        if hovered {
          e.quad(r, theme.msg_user_bg)
        }
        e.text(
          desktop_rect(px + 12.0, wy + 2.0, ws_w - 24.0, 16.0),
          (if is_dir { "▸ " } else { "· " }) + f,
          12.0,
          if is_dir { theme.header } else if hovered { theme.accent } else { theme.fg },
        )
        workspace_file_rects.push((f, r))
        wy += 20.0
      }
      if ctx.workspace_files.val.length() == 0 && parent == "" {
        e.text(
          desktop_rect(px + 12.0, wy, ws_w - 24.0, 16.0),
          "（空）",
          12.0,
          theme.dim,
        )
      }
    }
    let lw = ctx.layout.val
    ctx.layout.val = {
      ..lw,
      workspace_refresh_rect,
      workspace_pick_rect,
      workspace_back_rect,
      workspace_root_rect,
      workspace_file_rects,
      workspace_panel_rect: ws_panel_rect,
      workspace_resize_rect: resize_r,
      workspace_content_rect: ws_content_rect,
      workspace_tab_rects,
      workspace_tab_close_rects,
      browser_url_rect,
      browser_back_rect,
      browser_forward_rect,
      browser_reload_rect,
      browser_body_rect,
      preview_body_rect,
    }
  }
  // ---- 内嵌 WebView2：同步覆盖区域 / 可见性 / 背景色 ----
  // 只有「工作区打开 + 浏览器标签 + 已开始导航 + 没有模态/菜单遮挡」时才显示；
  // 面板关闭、切到其它标签、空状态、弹窗打开时立刻隐藏。坐标换算为物理像素。
  let b_wv = ctx.browser.val
  if b_wv.webview {
    let modal_block = ctx.pending_confirm.val is Some(_) ||
      ctx.delete_gen_pending.val >= 0 ||
      ctx.settings_open.val ||
      ctx.help_open.val ||
      ctx.tasks_open.val ||
      ctx.exit_confirm_open.val ||
      ctx.dropdown_open.val ||
      ctx.panel_open.val != 0 ||
      ctx.more_menu_open.val
    let body_w = browser_body_rect.size().width()
    let body_h = browser_body_rect.size().height()
    let show_wv = ctx.workspace_open.val &&
      ctx.workspace_tab.val == "browser" &&
      b_wv.wv_state != 3 &&
      (b_wv.has_page || b_wv.loading) &&
      !modal_block &&
      body_w >= 2.0 &&
      body_h >= 2.0
    let sc = state.scale
    let px_x = (browser_body_rect.left() * sc).to_int()
    let px_y = (browser_body_rect.top() * sc).to_int()
    let px_w = if show_wv { (body_w * sc).to_int() } else { 0 }
    let px_h = if show_wv { (body_h * sc).to_int() } else { 0 }
    let bg = (theme.panel.red().to_int() << 16) |
      (theme.panel.green().to_int() << 8) |
      theme.panel.blue().to_int()
    desktop_webview_sync(px_x, px_y, px_w, px_h, show_wv, bg)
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
