/// 场景几何：桌面界面里所有**随窗口尺寸变化**的矩形与度量。
///
/// 拆分背景：`desktop_scene` 原本把「算布局」和「发射 items」揉在 4400 行里，
/// 于是窄窗口下 `Rect::new` / `clamp(min>max)` 的 panic 只能靠手动拖窗口发现
/// （审计 P0）。现在几何计算收敛到本文件的**纯函数**里：输入只有标量，
/// 输出只有 `SceneLayout`，完全不碰 ctx / gpui / 字体测量，因此可以在
/// `layout_wbtest.mbt` 里对任意尺寸做断言与扫参。
///
/// 约定：所有矩形都经 `desktop_rect` / `desktop_clamp` 构造，
/// 非法尺寸收敛为 0 / 空区间退化为下界，保证「窄到 1px 也不 panic」。
pub struct SceneLayout {
  width : Double
  height : Double
  sidebar_w : Double
  workspace_w : Double
  toolbar_top : Double
  notice_h : Double
  content_left : Double
  content_right : Double
  ch_top : Double
  ch_h : Double
  ch_w : Double
  transcript_top : Double
  send_visible : Bool
  send_x : Double
  input_w : Double
  input_height : Double
  input_top : Double
  queue_h : Double
  queue_rect : @primitives.Rect
  box_rect : @primitives.Rect
  send_rect : @primitives.Rect
  msgs_rect : @primitives.Rect
  track_rect : @primitives.Rect
  welcome_bottom : Double
  content_top : Double
  text_w : Double
  total_lines : Int
  visible : Int
  max_scroll : Int
  scroll : Int
  track_h : Double
  thumb_h : Double
  thumb_top : Double
  thumb_rect : @primitives.Rect
}

///|
/// 输入框最小可用宽度。窄到这个程度以下，文字区已经只剩几个字，
/// 再挤一个发送按钮只会让两者叠在一起。
const MIN_INPUT_W : Double = 80.0

///|
/// 工作区面板宽度的统一收敛：限制在 [WORKSPACE_MIN_W, 窗口可用上限] 内，
/// 并给会话区/输入区保留至少 MIN_CHAT_W，避免拖宽工作区把正文挤没。
/// 传入非法值时回落到默认宽度。
fn desktop_workspace_width_resolve(
  width : Double,
  sidebar_open : Bool,
  requested : Double,
) -> Double {
  let sidebar_w = if sidebar_open { SIDEBAR_W } else { 0.0 }
  let safe_width = if width.is_nan() || width < 0.0 { 0.0 } else { width }
  let room = safe_width - sidebar_w - MARGIN * 2.0 - 14.0 - MIN_CHAT_W
  let hi = if room.is_nan() || room < WORKSPACE_MIN_W {
    WORKSPACE_MIN_W
  } else {
    room
  }
  let want = if requested.is_nan() || requested <= 0.0 {
    WORKSPACE_W
  } else {
    requested
  }
  desktop_clamp(want, WORKSPACE_MIN_W, hi)
}

///|
/// 输入区横向几何：`(是否显示发送按钮, send_x, input_w)`。
///
/// `desktop_input_height` 需要先知道宽度才能算换行行数，而布局里又要用高度，
/// 所以宽度单独抽出来做唯一真源（`desktop_input_box_width` 也走这里，
/// 免得两处算法分叉）。
///
/// 审计 P2：侧栏展开 + 窗口很窄时（实测 344×281），`send_x` 会落到
/// `content_left` **左侧**——输入框退到 80px 下界后反过来把发送按钮整个盖住，
/// 两者视觉重叠。放不下就整体隐藏发送按钮（回车照样发送），输入框占满内容区。
fn desktop_layout_input_geometry(
  width : Double,
  sidebar_w : Double,
  workspace_w : Double,
) -> (Bool, Double, Double) {
  let content_left = MARGIN + sidebar_w
  let raw_right = width - workspace_w - MARGIN - 14.0
  let content_right = if raw_right < content_left + 1.0 {
    content_left + 1.0
  } else {
    raw_right
  }
  let raw_send_x = width - workspace_w - MARGIN - SEND_W
  if raw_send_x - 8.0 - content_left >= MIN_INPUT_W {
    (true, raw_send_x, desktop_clamp(raw_send_x - 8.0 - content_left, MIN_INPUT_W, 100000.0))
  } else {
    // 发送按钮隐藏：输入框吃掉整条内容区，send_x 钉在内容区左端（send_rect 是零矩形）
    (false, content_left, desktop_clamp(content_right - content_left, 1.0, 100000.0))
  }
}

///|
/// 输入框可用宽度（只取 `desktop_layout_input_geometry` 的第三项）。
fn desktop_layout_input_width(
  width : Double,
  sidebar_w : Double,
  workspace_w : Double,
) -> Double {
  let (_, _, w) = desktop_layout_input_geometry(width, sidebar_w, workspace_w)
  w
}

///|
/// 会话区正文可用像素宽度（与 `msgs_rect` 和逐行文本 bounds 共用）。
fn desktop_layout_text_width(
  width : Double,
  sidebar_w : Double,
  workspace_w : Double,
) -> Double {
  let content_left = MARGIN + sidebar_w
  let raw_right = width - workspace_w - MARGIN - 14.0
  let content_right = if raw_right < content_left + 1.0 {
    content_left + 1.0
  } else {
    raw_right
  }
  desktop_clamp(content_right - content_left, 20.0, 100000.0)
}

///|
/// 第一阶段：与消息内容无关的几何（`total_lines` 先留 0）。
fn desktop_layout_metrics(
  width : Double,
  height : Double,
  sidebar_open : Bool,
  workspace_open : Bool,
  notice_shown : Bool,
  input_height : Double,
  queue_h~ : Double = 0.0,
  workspace_w~ : Double = WORKSPACE_W,
) -> SceneLayout {
  let sidebar_w = if sidebar_open { SIDEBAR_W } else { 0.0 }
  let ws_w = if workspace_open {
    desktop_clamp(workspace_w, 0.0, 100000.0)
  } else {
    0.0
  }
  let toolbar_top = HEADER_H
  let notice_h = if notice_shown { 22.0 } else { 0.0 }
  let content_left = MARGIN + sidebar_w
  // 审计 P0：窗口被拖窄时 raw_right 会小于 content_left，下游
  // `clamp(min=content_left, max=content_right)` 便成了空区间 → panic。
  // 这里先把右边界钉在左边界右侧，横向布局永远有 1px 可用宽度。
  let raw_right = width - ws_w - MARGIN - 14.0
  let content_right = if raw_right < content_left + 1.0 {
    content_left + 1.0
  } else {
    raw_right
  }
  let ch_h = 46.0
  let ch_top = toolbar_top + TOOLBAR_H
  let ch_w = desktop_clamp(content_right - content_left, 1.0, 100000.0)
  let transcript_top = toolbar_top + TOOLBAR_H + ch_h + SP_2 + notice_h
  let (send_visible, send_x, input_w) = desktop_layout_input_geometry(
    width, sidebar_w, ws_w,
  )
  // 审计 P2：窗口极小时（如 360×320 + 多行输入）输入区顶部会顶到聊天标题栏
  // 甚至状态栏上面，视觉上重叠。这里给下界：最多紧贴文稿区顶部，剩下的空间
  // 由调用方按「最小视口」兜底（见 desktop_view_size）。
  // 排队消息面板在输入框上方：输入框始终贴着窗口底部（只让排版在窗口
  // 矮到放不下时兜底下移），队列占用的是输入框上方的空间，不能让整个
  // 输入区跟着队列一起上移。
  let safe_queue_h = if queue_h.is_nan() || queue_h < 0.0 { 0.0 } else { queue_h }
  let queue_gap = if safe_queue_h > 0.0 { 8.0 } else { 0.0 }
  let input_top_raw = height - STATUS_H - input_height - SP_3
  // 极矮窗口：最多紧贴文稿区顶部，并给上方的队列留出空间。
  let input_top_floor = transcript_top + 2.0 + safe_queue_h + queue_gap
  let input_top = if input_top_raw < input_top_floor {
    input_top_floor
  } else {
    input_top_raw
  }
  let queue_top = input_top - safe_queue_h - queue_gap
  let queue_rect = desktop_rect(content_left, queue_top, input_w, safe_queue_h)
  let box_rect = desktop_rect(content_left, input_top, input_w, input_height)
  // 隐藏时给零矩形：pt_in 恒假，绘制侧也据此跳过
  let send_rect = if send_visible {
    desktop_rect(send_x, input_top, SEND_W, input_height)
  } else {
    desktop_rect(0.0, 0.0, 0.0, 0.0)
  }
  let text_w = desktop_layout_text_width(width, sidebar_w, ws_w)
  let msgs_rect = desktop_rect(
    content_left,
    transcript_top,
    text_w,
    desktop_clamp(queue_top - 10.0 - transcript_top, 0.0, 100000.0),
  )
  let track_rect = desktop_rect(
    width - ws_w - 8.0,
    transcript_top,
    4.0,
    msgs_rect.size().height(),
  )
  // fixed welcome block: pinned to the top of the transcript, never scrolls
  let welcome_bottom = transcript_top + WELCOME_H
  let content_top = welcome_bottom
  let visible = desktop_clampi(
    ((queue_top - 10.0 - welcome_bottom) / LINE_HEIGHT).to_int(),
    0,
    100000,
  )
  let track_h = track_rect.size().height()
  SceneLayout::{
    width,
    height,
    sidebar_w,
    workspace_w: ws_w,
    toolbar_top,
    notice_h,
    content_left,
    content_right,
    ch_top,
    ch_h,
    ch_w,
    transcript_top,
    send_visible,
    send_x,
    input_w,
    input_height,
    input_top,
    queue_h: safe_queue_h,
    queue_rect,
    box_rect,
    send_rect,
    msgs_rect,
    track_rect,
    welcome_bottom,
    content_top,
    text_w,
    total_lines: 0,
    visible,
    max_scroll: 0,
    scroll: 0,
    track_h,
    thumb_h: track_h,
    thumb_top: track_rect.top(),
    thumb_rect: track_rect,
  }
}

///|
/// 第二阶段：把消息总行数与滚动位置填进去，算出可滚动量、thumb 尺寸/位置。
fn desktop_layout_with_lines(
  layout : SceneLayout,
  total_lines : Int,
  scroll_raw : Int,
) -> SceneLayout {
  let track_h = layout.track_h
  let visible = layout.visible
  let max_scroll = if total_lines > visible && visible > 0 {
    total_lines - visible
  } else {
    0
  }
  let scroll = desktop_clampi(scroll_raw, 0, max_scroll)

  let thumb_h = if total_lines > 0 {
    desktop_clamp(
      track_h * visible.clamp(min=1, max=100000).to_double() / total_lines.to_double(),
      28.0,
      track_h,
    )
  } else {
    track_h
  }
  // thumb 语义：scroll=0（最新）→ thumb 在底部；scroll 增大（回看历史）→ 上移
  let thumb_top = if max_scroll > 0 {
    layout.track_rect.top() + (1.0 - scroll.to_double() / max_scroll.to_double()) * (track_h - thumb_h)
  } else {
    layout.track_rect.top() + track_h - thumb_h
  }
  let thumb_rect = desktop_rect(layout.track_rect.left(), thumb_top, 4.0, thumb_h)
  {
    ..layout,
    total_lines,
    max_scroll,
    scroll,
    thumb_h,
    thumb_top,
    thumb_rect,
  }
}

///|
/// 把一组定宽「胶囊」折成多行：返回每行的 `(起始下标, 结束下标不含, 行宽)`。
///
/// 欢迎卡片的快捷提示以前是一条横排、按自身总宽居中，卡片被压窄后整排左右
/// 溢出（审计 P2）。折行后行宽永远 <= max_w，超宽的单品自占一行（宁可裁它
/// 也不破坏整体）。
fn desktop_pack_chips(
  widths : Array[Double],
  gap : Double,
  max_w : Double,
) -> Array[(Int, Int, Double)] {
  let rows : Array[(Int, Int, Double)] = []
  let mut start = 0
  let mut w = 0.0
  let mut i = 0
  while i < widths.length() {
    let cw = widths[i]
    if i > start && w + gap + cw > max_w {
      rows.push((start, i, w))
      start = i
      w = cw
    } else if i == start {
      w = cw
    } else {
      w = w + gap + cw
    }
    i = i + 1
  }
  if start < widths.length() {
    rows.push((start, widths.length(), w))
  }
  rows
}
