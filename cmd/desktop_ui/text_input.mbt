// 文本测量、折行、输入框编辑、选区与光标（从 main.mbt 拆出）。
///|
/// UTF-16 code units occupied by one char (surrogate pair = 2).
fn desktop_char_units(ch : Char) -> Int {
  if ch.to_int() > 0xFFFF {
    2
  } else {
    1
  }
}

///|
/// Clamp a caret/offset index into `[0, text.length()]`.
fn desktop_clamp_index(text : String, idx : Int) -> Int {
  if idx < 0 {
    0
  } else if idx > text.length() {
    text.length()
  } else {
    idx
  }
}

///|
/// Replace `[start, end)` in `text` with `ins` (indices are code units).
fn desktop_splice_text(text : String, start : Int, end : Int, ins : String) -> String {
  let n = text.length()
  let a = desktop_clamp_index(text, start)
  let b = desktop_clamp_index(text, end)
  let lo = if a < b { a } else { b }
  let hi = if a < b { b } else { a }
  @mooncoder.js_substr(text, 0, lo) + ins + @mooncoder.js_substr(text, hi, n - hi)
}

///|
/// Width of the first `units` code units of `text` (same metric as desktop_text_width).
fn desktop_prefix_width(text : String, units : Int, size : Double) -> Double {
  let mut w = 0.0
  let mut i = 0
  for ch in text {
    if i >= units {
      break
    }
    let adv = if ch.to_int() >= 0x2000 { size } else { size * 0.55 }
    w = w + adv
    i = i + desktop_char_units(ch)
  }
  w
}

///|
/// Caret index (code units) nearest to `x` inside a single rendered line.
fn desktop_index_at_x(text : String, x : Double, size : Double) -> Int {
  let mut w = 0.0
  let mut i = 0
  for ch in text {
    let adv = if ch.to_int() >= 0x2000 { size } else { size * 0.55 }
    if x < w + adv * 0.5 {
      return i
    }
    w = w + adv
    i = i + desktop_char_units(ch)
  }
  i
}

///|
/// Measure a single-line text run with the same font/size the renderer uses
/// for scene text. Adapters inject their platform measurement hook.
fn desktop_native_measure(
  text : String,
  size : Double,
) -> @text_layout.TextMeasurement? {
  match g_desktop_measure.val {
    Some(measure) => measure(text, size)
    None => None
  }
}

///|
/// Caret x-offset (from the text origin) using real glyph advances, falling
/// back to the coarse estimate if DirectWrite cannot lay the run out.
fn desktop_measured_prefix_width(text : String, units : Int, size : Double) -> Double {
  let target = desktop_clamp_index(text, units)
  match desktop_native_measure(text, size) {
    Some(m) =>
      match m.caret_at(target) {
        Ok(c) => c.strong().left()
        Err(_) => {
          let mut best = 0.0
          let mut best_d = 1.0e9
          for c in m.carets() {
            let d = (c.utf16_offset() - target).to_double().abs()
            if d < best_d {
              best_d = d
              best = c.strong().left()
            }
          }
          best
        }
      }
    None => desktop_prefix_width(text, target, size)
  }
}

///|
/// Caret index nearest to `x` using real glyph geometry (settings fields).
fn desktop_measured_index_at_x(text : String, x : Double, size : Double) -> Int {
  match desktop_native_measure(text, size) {
    Some(m) => {
      let mut best = 0
      let mut best_d = 1.0e9
      for c in m.carets() {
        let d = (c.strong().left() - x).abs()
        if d < best_d {
          best_d = d
          best = c.utf16_offset()
        }
      }
      desktop_clamp_index(text, best)
    }
    None => desktop_index_at_x(text, x, size)
  }
}

///|
/// Measured prefix for short runs; falls back to the cheap estimate for very
/// large buffers so a whole-input selection cannot trigger thousands of layouts.
fn desktop_line_prefix_width(
  text : String,
  units : Int,
  size : Double,
  measured : Bool,
) -> Double {
  if measured {
    desktop_measured_prefix_width(text, units, size)
  } else {
    desktop_prefix_width(text, units, size)
  }
}

///|
/// Wrap like desktop_wrap but by rendered pixel width (same metric as
/// desktop_wrap_width), keeping each line's `[start, end)` offset in the
/// original text so mouse selection can map back to the source string.
fn desktop_wrap_spans_width(
  text : String,
  max_width : Double,
  size : Double,
) -> Array[(String, Int, Int)] {
  let lines : Array[(String, Int, Int)] = []
  let width = if max_width > 8.0 { max_width } else { 8.0 }
  let mut current = StringBuilder()
  let mut cur_w = 0.0
  let mut start = 0
  let mut pos = 0
  for ch in text {
    let cu = desktop_char_units(ch)
    if ch == '\n' {
      lines.push((current.to_string(), start, pos))
      current = StringBuilder()
      cur_w = 0.0
      pos = pos + cu
      start = pos
    } else if ch == '\r' || ch.to_int() == 0 {
      pos = pos + cu
    } else {
      let adv = desktop_char_adv(ch, size)
      if cur_w + adv > width && cur_w > 0.0 {
        lines.push((current.to_string(), start, pos))
        current = StringBuilder()
        cur_w = 0.0
        start = pos
      }
      current.write_char(ch)
      cur_w = cur_w + adv
      pos = pos + cu
    }
  }
  lines.push((current.to_string(), start, pos))
  lines
}

///|
/// Advance (pixels) of one character at `size`; a slightly conservative
/// estimate so wrapped rows never overflow the text area.
fn desktop_char_adv(ch : Char, size : Double) -> Double {
  if ch.to_int() >= 0x2000 {
    size
  } else {
    size * 0.62
  }
}

///|
/// Wrap the input text by rendered pixel width (not by logical lines), keeping
/// each row's `[start, end)` offset in the source so caret/selection can map
/// back to the original string. CJK glyphs take a full em, ASCII ~0.62em.
fn desktop_input_wrap(text : String, max_width : Double) -> Array[(String, Int, Int)] {
  let rows : Array[(String, Int, Int)] = []
  let width = if max_width > 8.0 { max_width } else { 8.0 }
  let mut current = StringBuilder()
  let mut cur_w = 0.0
  let mut start = 0
  let mut pos = 0
  for ch in text {
    let cu = desktop_char_units(ch)
    if ch == '\n' {
      rows.push((current.to_string(), start, pos))
      current = StringBuilder()
      cur_w = 0.0
      pos = pos + cu
      start = pos
    } else if ch == '\r' || ch.to_int() == 0 {
      pos = pos + cu
    } else {
      let adv = desktop_char_adv(ch, FONT_SIZE)
      if cur_w + adv > width && cur_w > 0.0 {
        rows.push((current.to_string(), start, pos))
        current = StringBuilder()
        cur_w = 0.0
        start = pos
      }
      current.write_char(ch)
      cur_w = cur_w + adv
      pos = pos + cu
    }
  }
  rows.push((current.to_string(), start, pos))
  rows
}

///|
/// Locate (row index, column) for a caret offset inside wrapped input rows.
fn desktop_input_caret_loc(
  rows : Array[(String, Int, Int)],
  caret : Int,
) -> (Int, Int) {
  let n = rows.length()
  let mut i = 0
  while i < n {
    let (line, start, end) = rows[i]
    if caret <= end || i == n - 1 {
      let col = (caret - start).clamp(min=0, max=line.length())
      return (i, col)
    }
    i = i + 1
  }
  (0, 0)
}

///|
/// Sorted selection range of the main input box.
fn desktop_input_sel_range(state : AppState) -> (Int, Int) {
  let a = desktop_clamp_index(state.input, state.input_anchor)
  let b = desktop_clamp_index(state.input, state.input_caret)
  if a <= b {
    (a, b)
  } else {
    (b, a)
  }
}

///|
fn desktop_input_has_selection(state : AppState) -> Bool {
  let (a, b) = desktop_input_sel_range(state)
  a != b
}

///|
/// Replace the current input selection (or insert at the caret).
fn desktop_input_insert(ctx : DesktopCtx, text : String) -> Unit {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  let next = desktop_splice_text(state.input, a, b, text)
  let caret = a + text.length()
  ctx.state.val = { ..state, input: next, input_caret: caret, input_anchor: caret }
  ctx.dirty.val = true
}

///|
/// Delete the input selection, or one code unit before the caret.
fn desktop_input_backspace(ctx : DesktopCtx) -> Unit {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  if a != b {
    let next = desktop_splice_text(state.input, a, b, "")
    ctx.state.val = { ..state, input: next, input_caret: a, input_anchor: a }
  } else if a > 0 {
    let lo = a - 1
    let next = desktop_splice_text(state.input, lo, a, "")
    ctx.state.val = { ..state, input: next, input_caret: lo, input_anchor: lo }
  }
  ctx.dirty.val = true
}

///|
/// Delete the input selection, or one code unit after the caret.
fn desktop_input_delete(ctx : DesktopCtx) -> Unit {
  let state = ctx.state.val
  let (a, b) = desktop_input_sel_range(state)
  if a != b {
    let next = desktop_splice_text(state.input, a, b, "")
    ctx.state.val = { ..state, input: next, input_caret: a, input_anchor: a }
  } else if b < state.input.length() {
    let next = desktop_splice_text(state.input, b, b + 1, "")
    ctx.state.val = { ..state, input: next, input_caret: b, input_anchor: b }
  }
  ctx.dirty.val = true
}

///|
/// Move the input caret horizontally, optionally selectinging the selection.
fn desktop_input_move(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  let state = ctx.state.val
  let mut caret = desktop_clamp_index(state.input, state.input_caret)
  let mut anchor = state.input_anchor
  if !selecting {
    let (a, b) = desktop_input_sel_range(state)
    if a != b {
      caret = if delta < 0 { a } else { b }
      anchor = caret
      ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
      ctx.dirty.val = true
      return
    }
  } else {
    anchor = state.input_anchor
  }
  caret = desktop_clamp_index(state.input, caret + delta)
  if !selecting {
    anchor = caret
  }
  ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Home / End in the input box (current visual row).
fn desktop_input_home_end(ctx : DesktopCtx, end : Bool, selecting : Bool) -> Unit {
  let state = ctx.state.val
  let rows = desktop_input_rows(ctx)
  let (li, _col) = desktop_input_caret_loc(rows, state.input_caret)
  let (line, start, _e) = rows[li]
  let caret = if end { start + line.length() } else { start }
  let anchor = if selecting { state.input_anchor } else { caret }
  ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Vertical caret movement in the input box (previous / next visual row).
fn desktop_input_move_vertical(ctx : DesktopCtx, delta : Int, selecting : Bool) -> Unit {
  let state = ctx.state.val
  let rows = desktop_input_rows(ctx)
  let (li, col) = desktop_input_caret_loc(rows, state.input_caret)
  let target = (li + delta).clamp(min=0, max=rows.length() - 1)
  let (line, start, _e) = rows[target]
  let caret = start + col.clamp(min=0, max=line.length())
  let anchor = if selecting { state.input_anchor } else { caret }
  ctx.state.val = { ..state, input_caret: caret, input_anchor: anchor }
  ctx.dirty.val = true
}

///|
/// Ctrl+A: select the whole input.
fn desktop_input_select_all(ctx : DesktopCtx) -> Unit {
  let state = ctx.state.val
  ctx.state.val = { ..state, input_anchor: 0, input_caret: state.input.length() }
  ctx.dirty.val = true
}

///|
/// Sorted message selection range: (start msg, start off, end msg, end off).
fn desktop_msg_sel_range(state : AppState) -> (Int, Int, Int, Int) {
  let am = state.sel_msg_a
  let bm = state.sel_msg_b
  if am < 0 || bm < 0 {
    return (-1, 0, -1, 0)
  }
  let a_before = am < bm || (am == bm && state.sel_off_a <= state.sel_off_b)
  if a_before {
    (am, state.sel_off_a, bm, state.sel_off_b)
  } else {
    (bm, state.sel_off_b, am, state.sel_off_a)
  }
}

///|
/// Extract selected transcript text across one or more messages.
fn desktop_selected_text(state : AppState) -> String {
  let (m1, o1, m2, o2) = desktop_msg_sel_range(state)
  if m1 < 0 || m1 >= state.msgs.length() {
    return ""
  }
  let buf = StringBuilder()
  let mut i = m1
  let last = if m2 < state.msgs.length() { m2 } else { state.msgs.length() - 1 }
  while i <= last {
    let text = state.msgs[i].text
    let s = if i == m1 { desktop_clamp_index(text, o1) } else { 0 }
    let e = if i == last { desktop_clamp_index(text, o2) } else { text.length() }
    if e > s {
      buf.write_string(@mooncoder.js_substr(text, s, e - s))
    }
    if i < last {
      buf.write_string("\n")
    }
    i = i + 1
  }
  buf.to_string()
}

///|
/// Copy the current transcript selection if there is one.
fn desktop_copy_selection(ctx : DesktopCtx) -> Bool {
  let text = desktop_selected_text(ctx.state.val)
  if text == "" {
    return false
  }
  match ctx.host.write_clipboard(text) {
    Ok(_) => desktop_sys_msg(ctx, "已复制选中内容（\{desktop_char_count(text)} 字）。")
    Err(_) => desktop_sys_msg(ctx, "复制失败。")
  }
  true
}

///|
fn desktop_drop_last(text : String) -> String {
  let total = text.length()
  if total <= 0 {
    return ""
  }
  let buf = StringBuilder()
  let mut index = 0
  for ch in text {
    if index < total - 1 {
      buf.write_char(ch)
    }
    index += 1
  }
  buf.to_string()
}

///|
/// Rough monospace-ish advance estimate used for right-alignment.
/// CJK 感知：全角（≥ U+2E80）按 1.0×字号，其余按 0.55×字号。
fn desktop_text_width(text : String, size : Double) -> Double {
  let mut w = 0.0
  for ch in text {
    if ch.to_int() >= 0x2000 {
      w = w + size * 1.0
    } else {
      w = w + size * 0.55
    }
  }
  w
}

///|
fn desktop_wrap(text : String, max_units : Int) -> Array[String] {
  let lines : Array[String] = []
  let mut current = StringBuilder()
  let mut count = 0
  for ch in text {
    if ch == '\n' {
      lines.push(current.to_string())
      current = StringBuilder()
      count = 0
    } else if ch == '\r' || ch.to_int() == 0 {
      // drop control chars here so the per-frame render path never needs to
      // allocate sanitized copies of every visible line
    } else {
      current.write_char(ch)
      count += 1
      if count >= max_units {
        lines.push(current.to_string())
        current = StringBuilder()
        count = 0
      }
    }
  }
  lines.push(current.to_string())
  lines
}

///|
/// Wrap transcript text by rendered pixel width: CJK glyphs use one em and
/// ASCII uses a conservative 0.62em, matching desktop_input_wrap. Callers pass
/// the conversation area width so wrapping follows window/panel resizes.
fn desktop_wrap_width(
  text : String,
  max_width : Double,
  size : Double,
) -> Array[String] {
  let lines : Array[String] = []
  let width = if max_width > 8.0 { max_width } else { 8.0 }
  let mut current = StringBuilder()
  let mut cur_w = 0.0
  for ch in text {
    if ch == '\n' {
      lines.push(current.to_string())
      current = StringBuilder()
      cur_w = 0.0
    } else if ch == '\r' || ch.to_int() == 0 {
      // drop control chars here so the per-frame render path never needs to
      // allocate sanitized copies of every visible line
    } else {
      let adv = desktop_char_adv(ch, size)
      if cur_w + adv > width && cur_w > 0.0 {
        lines.push(current.to_string())
        current = StringBuilder()
        cur_w = 0.0
      }
      current.write_char(ch)
      cur_w = cur_w + adv
    }
  }
  lines.push(current.to_string())
  lines
}

///|
/// Wrapped lines cached by a stable slot id (message index + section),
/// text, size and pixel width. Streaming changes only the last message, so
/// other entries are pure cache hits and the streaming entry is replaced in
/// place.
fn desktop_wrap_cached(
  ctx : DesktopCtx,
  slot : String,
  text : String,
  max_width : Double,
  size : Double,
) -> Array[String] {
  let cache = ctx.wrap_cache
  let key = "\{slot}|\{size.to_int()}|\{max_width.to_int()}"
  match cache.val.get(key) {
    Some(entry) =>
      if entry.text == text {
        entry.lines
      } else {
        let lines = desktop_wrap_width(text, max_width, size)
        cache.val.set(key, WrapEntry::{ text, lines })
        lines
      }
    None => {
      if cache.val.length() > 4096 {
        cache.val.clear()
      }
      let lines = desktop_wrap_width(text, max_width, size)
      cache.val.set(key, WrapEntry::{ text, lines })
      lines
    }
  }
}

///|
/// 仅按 '\n' 拆行（用于输入框多行渲染）。
fn desktop_split_lines(text : String) -> Array[String] {
  let lines : Array[String] = []
  let mut current = StringBuilder()
  for ch in text {
    if ch == '\n' {
      lines.push(current.to_string())
      current = StringBuilder()
    } else {
      current.write_char(ch)
    }
  }
  lines.push(current.to_string())
  lines
}

///|
/// 输入框文本区宽度（容器减去左右内边距）。
fn desktop_input_text_width(input_w : Double) -> Double {
  (input_w - 24.0).clamp(min=1.0, max=100000.0)
}

///|
/// 输入框容器宽度（受侧栏 / 工作区 / 发送按钮影响），与绘制布局保持一致。
fn desktop_input_box_width(
  state : AppState,
  sidebar_w : Double,
  workspace_w : Double,
) -> Double {
  // 与绘制布局共用同一个纯函数（layout.mbt），两处算法分叉过一次：
  // 这里曾独立写 `send_x - 8 - content_left`，窄窗口下与 layout 算出的宽度不一致。
  desktop_layout_input_width(state.width, sidebar_w, workspace_w)
}

///|
/// 按当前可视宽度换行后的输入行（含源文本偏移）。
fn desktop_input_rows(ctx : DesktopCtx) -> Array[(String, Int, Int)] {
  let state = ctx.state.val
  let side = if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }
  let wsp = desktop_workspace_layout_width(ctx)
  let input_w = desktop_input_box_width(state, side, wsp)
  desktop_input_wrap(state.input, desktop_input_text_width(input_w))
}

///|
/// 输入文本按可视宽度换行后的行数。
fn desktop_input_row_count(ctx : DesktopCtx) -> Int {
  desktop_input_rows(ctx).length()
}

///|
/// 当前输入框高度（内部两行：按钮行 26px + 文本行随换行后的行数扩展）。
fn desktop_input_height(state : AppState, input_w : Double) -> Double {
  let rows = desktop_input_wrap(state.input, desktop_input_text_width(input_w)).length()
  let visible = if rows < 1 { 1 } else if rows > 6 { 6 } else { rows }
  let chip_row = if state.attachments.length() > 0 { 30.0 } else { 0.0 }
  32.0 + visible.to_double() * LINE_HEIGHT + 6.0 + chip_row
}

///|
fn desktop_input_height_of(ctx : DesktopCtx) -> Double {
  let side = if ctx.sidebar_open.val { SIDEBAR_W } else { 0.0 }
  let wsp = desktop_workspace_layout_width(ctx)
  let input_w = desktop_input_box_width(ctx.state.val, side, wsp)
  let queue_h = desktop_queue_height(desktop_queue_active(ctx).length())
  let queue_gap = if queue_h > 0.0 { 8.0 } else { 0.0 }
  desktop_input_height(ctx.state.val, input_w) + queue_h + queue_gap
}

///|
fn desktop_msg_prefix(role : String) -> String {
  match role {
    "user" => ""
    "ai" => ""
    _ => "• "
  }
}

///|
/// 工具日志条目按行拆分并去掉空行（与 desktop_tool_log_display 相同规则）。
fn desktop_tool_log_lines(entry : String) -> Array[String] {
  let lines : Array[String] = []
  for line in entry.split("\n") {
    let t = line.trim().to_owned()
    if t != "" {
      lines.push(t)
    }
  }
  lines
}

///|
/// 单条工具执行结果是否可折叠：多行结果默认折叠成首行一行，点击再展开（类似 diff 卡片）。
fn desktop_tool_entry_foldable(entry : String) -> Bool {
  desktop_tool_log_lines(entry).length() > 1
}

///|
/// 单条工具执行结果当前是否展开（缺省折叠；状态仅内存，与 diff 卡片一致）。
fn desktop_tool_entry_expanded(msg : ChatMsg, entry_idx : Int) -> Bool {
  match msg.tool_open.get(entry_idx) {
    Some(v) => v
    None => false
  }
}

///|
/// 单条工具执行结果头部：单行直接显示；多行折叠为 `▸ 首行  …（+N 行）`，展开为 `▾ 首行`。
fn desktop_tool_entry_header(entry : String, expanded : Bool) -> String {
  let lines = desktop_tool_log_lines(entry)
  if lines.length() == 0 {
    ""
  } else if lines.length() == 1 {
    lines[0]
  } else if expanded {
    "▾ " + lines[0]
  } else {
    "▸ " + lines[0] + "  …（+" + (lines.length() - 1).to_string() + " 行）"
  }
}

///|
/// 展开时的正文（去掉已作为头部的首行）；折叠或单行时为空串。
fn desktop_tool_entry_body(entry : String) -> String {
  let lines = desktop_tool_log_lines(entry)
  if lines.length() <= 1 {
    return ""
  }
  let sb = StringBuilder()
  for i in 1..<lines.length() {
    if i > 1 {
      sb.write_char('\n')
    }
    sb.write_string(lines[i])
  }
  sb.to_string()
}

///|
fn desktop_msg_lines(
  ctx : DesktopCtx,
  msg : ChatMsg,
  slot : Int,
  max_width : Double,
) -> Array[String] {
  let prefix = desktop_msg_prefix(msg.role)
  let text = if prefix == "" { msg.text } else { prefix + msg.text }
  let size = if msg.role == "sys" { SMALL_SIZE } else { FONT_SIZE }
  desktop_wrap_cached(ctx, "\{slot}:b", text, max_width, size)
}

///|
/// Extra visual rows for the reasoning / tool-log fold sections of a message.
fn desktop_msg_extra_rows(
  ctx : DesktopCtx,
  msg : ChatMsg,
  slot : Int,
  max_width : Double,
) -> Int {
  let mut n = 0
  if msg.reasoning != "" {
    n += 1
    if msg.show_reasoning {
      n += desktop_wrap_cached(
        ctx,
        "\{slot}:r",
        msg.reasoning,
        max_width,
        SMALL_SIZE,
      ).length()
    }
  }
  if msg.tool_log.length() > 0 {
    n += 1
    if msg.show_tools {
      for i, entry in msg.tool_log {
        let foldable = desktop_tool_entry_foldable(entry)
        let expanded = desktop_tool_entry_expanded(msg, i)
        n += desktop_wrap_cached(
          ctx,
          "\{slot}:t\{i}:h",
          desktop_tool_entry_header(entry, foldable && expanded),
          max_width,
          SMALL_SIZE,
        ).length()
        if foldable && expanded {
          let body = desktop_tool_entry_body(entry)
          if body != "" {
            n += desktop_wrap_cached(
              ctx,
              "\{slot}:t\{i}:b",
              body,
              max_width,
              SMALL_SIZE,
            ).length()
          }
        }
      }
    }
  }
  for di, d in msg.diffs {
    n += 1
    if d.expanded {
      for li, ln in d.lines {
        n += desktop_wrap_cached(
          ctx,
          "\{slot}:d\{di}:\{li}",
          desktop_diff_line_display(ln),
          max_width,
          SMALL_SIZE,
        ).length()
      }
    }
  }
  n
}

///|
fn desktop_total_lines(
  ctx : DesktopCtx,
  state : AppState,
  text_w : Double,
) -> Int {
  let mut total = 0
  for i, msg in state.msgs {
    // 用户/AI 消息额外占 1 行角色名 + 约 1 行消息间隙；系统消息仅间隙
    total += desktop_msg_lines(ctx, msg, i, text_w).length() +
      desktop_msg_extra_rows(ctx, msg, i, text_w) +
      (if msg.role == "sys" { 1 } else { 2 })
  }
  total
}

///|
fn pt_in(rect : @primitives.Rect, p : @primitives.Point) -> Bool {
  rect.contains(p)
}

///|
/// Desired cursor for the current pointer position (0 arrow / 1 hand / 2 text).
fn desktop_cursor_for(ctx : DesktopCtx, p : @primitives.Point) -> Int {
  let l = ctx.layout.val
  // Dragging the workspace edge always shows the horizontal resize cursor.
  if ctx.workspace_resize_drag.val {
    return 3
  }
  // Confirm dialog is the topmost layer.
  if ctx.pending_confirm.val is Some(_) {
    if pt_in(l.confirm_allow_rect, p) ||
      pt_in(l.confirm_always_rect, p) ||
      pt_in(l.confirm_deny_rect, p) {
      return 1
    }
    return 0
  }
  // Settings dialog swallows everything behind it.
  if ctx.settings_open.val {
    // 只认正文可视区内的字段：滚出可视区的输入框不该再把光标变成 I 形
    let body = l.settings_body_rect
    for _, (_, r) in l.settings_field_rects {
      if pt_in(r, p) && pt_in(body, p) {
        return 2
      }
    }
    for _, (_, r) in l.settings_nav_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_preset_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_toggle_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_rule_del_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    if pt_in(l.settings_close_rect, p) ||
      pt_in(l.settings_rule_add_rect, p) ||
      pt_in(l.settings_add_rect, p) ||
      pt_in(l.settings_form_fetch_rect, p) ||
      pt_in(l.settings_fetch_all_rect, p) ||
      pt_in(l.settings_fetch_close_rect, p) ||
      pt_in(l.settings_openfile_rect, p) ||
      pt_in(l.settings_edit_save_rect, p) ||
      pt_in(l.settings_edit_cancel_rect, p) ||
      pt_in(l.settings_save_rect, p) ||
      pt_in(l.settings_cancel_rect, p) {
      return 1
    }
    for _, (_, r) in l.settings_theme_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_model_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_model_del_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_card_edit_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_fetch_item_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_fetch_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    for _, (_, r) in l.settings_provider_del_rects {
      if pt_in(r, p) {
        return 1
      }
    }
    return 0
  }
  // Help modal swallows everything behind it.
  if ctx.help_open.val {
    if pt_in(l.help_close_rect, p) {
      return 1
    }
    return 0
  }
  if ctx.dropdown_open.val {
    for _, (_, r) in l.dropdown_items {
      if pt_in(r, p) {
        return 1
      }
    }
    if pt_in(l.model_manage_rect, p) {
      return 1
    }
    if pt_in(l.panel_rect, p) {
      return 0
    }
  }
  for _, (_, r) in l.menu_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.queue_edit_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.queue_send_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.queue_remove_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  if pt_in(l.send_rect, p) ||
    pt_in(l.track_rect, p) ||
    pt_in(l.att_rect, p) ||
    pt_in(l.inp_ws_rect, p) ||
    pt_in(l.inp_model_rect, p) ||
    pt_in(l.inp_perm_rect, p) ||
    pt_in(l.tb_sessions_rect, p) ||
    pt_in(l.tb_workspace_rect, p) ||
    pt_in(l.tb_settings_rect, p) ||
    pt_in(l.sidebar_new_rect, p) ||
    pt_in(l.sidebar_refresh_rect, p) ||
    pt_in(l.sidebar_new_ws_rect, p) ||
    pt_in(l.sidebar_search_icon_rect, p) ||
    pt_in(l.workspace_pick_rect, p) ||
    pt_in(l.workspace_refresh_rect, p) {
    return 1
  }
  for _, (_, r) in l.sidebar_menu_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.sidebar_ws_new_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.sidebar_ws_toggle_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  if pt_in(l.sidebar_search_rect, p) {
    return 2
  }
  if ctx.panel_open.val == 2 && pt_in(l.model_search_rect, p) {
    return 2
  }
  if ctx.workspace_open.val && pt_in(l.workspace_resize_rect, p) {
    return 3
  }
  for _, (_, r) in l.workspace_file_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.workspace_tab_rects {
    if pt_in(r, p) {
      return 1
    }
  }
  if ctx.workspace_open.val && ctx.workspace_tab.val == "browser" {
    if pt_in(l.browser_back_rect, p) ||
      pt_in(l.browser_forward_rect, p) ||
      pt_in(l.browser_reload_rect, p) {
      return 1
    }
    if pt_in(l.browser_url_rect, p) {
      return 2
    }
    if pt_in(l.browser_body_rect, p) {
      return 0
    }
  }
  if ctx.workspace_open.val && pt_in(l.preview_body_rect, p) {
    return 0
  }
  for _, (_, _, r) in l.diff_headers {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.model_panel_items {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.ws_panel_items {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.perm_panel_items {
    if pt_in(r, p) {
      return 1
    }
  }
  // 空状态快捷提示胶囊 / 快捷键胶囊 → 手型
  for _, (_, r) in l.quick_prompts {
    if pt_in(r, p) {
      return 1
    }
  }
  for _, (_, r) in l.welcome_actions {
    if pt_in(r, p) {
      return 1
    }
  }
  if pt_in(l.input_rect, p) {
    return 2
  }
  0
}

///|
/// Apply the hover cursor if it changed since the last frame.
fn desktop_update_cursor(ctx : DesktopCtx) -> Unit {
  let (p, inside) = ctx.hover_pos.val
  let want = if inside { desktop_cursor_for(ctx, p) } else { 0 }
  let prev = ctx.cursor_kind.val
  if want != prev {
    ctx.cursor_kind.val = want
    let cur = match want {
      1 => @platform.Cursor::PointingHand
      2 => @platform.Cursor::Text
      _ => @platform.Cursor::Arrow
    }
    ignore(ctx.host.set_cursor(cur))
  }
  // 工作区边界左右拖动光标：平台 Cursor 枚举没有水平缩放，走自定义 FFI。
  let hwnd = g_desktop_hwnd.val
  if want == 3 {
    ignore(desktop_set_hresize_cursor(hwnd, 1))
  } else if prev == 3 {
    ignore(desktop_set_hresize_cursor(hwnd, 0))
  }
}
