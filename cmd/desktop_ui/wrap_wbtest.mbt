// 会话区正文按像素宽度折行的护栏测试。
//
// 历史 bug：正文按 `max_units`（字符数）折行，而渲染用等宽/全角实际像素宽度，
// 中文字符约 1.0em、估算却按 0.62em，导致每行过宽被窗口/会话区裁剪。
// 这里钉住 `desktop_wrap_width` / `desktop_wrap_spans_width` 的度量与偏移语义。

///|
fn wrap_test_join(lines : Array[String]) -> String {
  let mut out = ""
  for l in lines {
    out += l
  }
  out
}

///|
fn wrap_test_line_px_width(text : String, size : Double) -> Double {
  let mut w = 0.0
  for ch in text {
    if ch != '\r' && ch.to_int() != 0 {
      w = w + desktop_char_adv(ch, size)
    }
  }
  w
}

///|
test "desktop_wrap_width: CJK 按全角宽度折行" {
  // 15px 字号、150px 宽 → 每行 10 个汉字
  let text = "一二三四五六七八九十甲乙丙丁戊己庚辛壬癸子丑寅卯辰"
  let lines = desktop_wrap_width(text, 150.0, FONT_SIZE)
  assert_eq(lines.length(), 3)
  assert_eq(lines[0].length(), 10)
  assert_eq(lines[1].length(), 10)
  assert_eq(lines[2].length(), 5)
  assert_eq(wrap_test_join(lines), text)
}

///|
test "desktop_wrap_width: ASCII 按 0.62em 折行" {
  // 15px 字号、ASCII 每字 9.3px、100px 宽 → 每行 10 个字符
  let text = "abcdefghijklmnopqrstuvwxy"
  let lines = desktop_wrap_width(text, 100.0, FONT_SIZE)
  assert_eq(lines.length(), 3)
  assert_eq(lines[0].length(), 10)
  assert_eq(lines[1].length(), 10)
  assert_eq(lines[2].length(), 5)
  assert_eq(wrap_test_join(lines), text)
}

///|
test "desktop_wrap_width: 混合中英文每行像素宽度不超过上限" {
  let text = "中文abc混合defghijklmnopqrstuvwxyz0123456789中文结尾ABC"
  let max_w = 120.0
  let lines = desktop_wrap_width(text, max_w, FONT_SIZE)
  assert_true(lines.length() > 1)
  assert_eq(wrap_test_join(lines), text)
  for l in lines {
    assert_true(wrap_test_line_px_width(l, FONT_SIZE) <= max_w + 0.001)
  }
}

///|
test "desktop_wrap_width: 换行符分段并丢弃 CR/NUL" {
  let lines = desktop_wrap_width("a\nbb\n\nccc", 1000.0, FONT_SIZE)
  assert_eq(lines.length(), 4)
  assert_eq(lines[0], "a")
  assert_eq(lines[1], "bb")
  assert_eq(lines[2], "")
  assert_eq(lines[3], "ccc")
  let crlf = desktop_wrap_width("a\r\nb\u{0}c", 1000.0, FONT_SIZE)
  assert_eq(crlf.length(), 2)
  assert_eq(crlf[0], "a")
  assert_eq(crlf[1], "bc")
}

///|
test "desktop_wrap_spans_width: 行文本与偏移切片一致且与 wrap_width 对齐" {
  let text = "第一行主要是中文 abc\nsecond line with ascii 1234567890\n\n尾巴混合ABC中文结束"
  let max_w = 120.0
  let spans = desktop_wrap_spans_width(text, max_w, FONT_SIZE)
  let lines = desktop_wrap_width(text, max_w, FONT_SIZE)
  assert_eq(spans.length(), lines.length())
  assert_true(spans.length() > 1)
  for i in 0..<spans.length() {
    let (line, start, end) = spans[i]
    assert_eq(line, lines[i])
    assert_eq(line, @mooncoder.js_substr(text, start, end - start))
    assert_true(wrap_test_line_px_width(line, FONT_SIZE) <= max_w + 0.001)
  }
}

///|
test "layout: text_w 与 msgs_rect 宽度一致并随窗口/面板变化" {
  for wi in 0..<201 {
    let width = wi.to_double() * 7.0
    for sidebar in [false, true] {
      for workspace in [false, true] {
        let l = desktop_layout_metrics(
          width, 780.0, sidebar, workspace, false, 76.0,
        )
        let expect = desktop_layout_text_width(
          width, l.sidebar_w, l.workspace_w,
        )
        assert_eq(l.text_w, expect)
        assert_eq(l.msgs_rect.size().width(), l.text_w)
        assert_true(l.text_w >= 20.0)
      }
    }
  }
  let wide = desktop_layout_metrics(1180.0, 780.0, false, false, false, 76.0)
  let narrow = desktop_layout_metrics(440.0, 780.0, true, false, false, 76.0)
  assert_true(narrow.text_w < wide.text_w)
}

///|
test "desktop_wrap_width: 会话区变窄后同一段文字行数增加" {
  let text = "一二三四五六七八九十甲乙丙丁戊己庚辛壬癸子丑寅卯辰巳午未申酉戌亥"
  let wide_w = desktop_layout_text_width(1180.0, 0.0, 0.0)
  let narrow_w = desktop_layout_text_width(440.0, 0.0, 240.0)
  assert_true(wide_w > narrow_w)
  let wide_lines = desktop_wrap_width(text, wide_w, FONT_SIZE)
  let narrow_lines = desktop_wrap_width(text, narrow_w, FONT_SIZE)
  assert_true(narrow_lines.length() > wide_lines.length())
  assert_eq(wrap_test_join(narrow_lines), text)
}
