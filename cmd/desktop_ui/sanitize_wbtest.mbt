///|
test "desktop_sanitize_line strips PUA and binary garbage" {
  // 私有区字符（损坏会话/二进制 read_file 结果）没有字形，会让整帧
  // present 返回 unsupported_capability。
  assert_eq(desktop_sanitize_line("a\u{E34C}b\u{F8F5}c\u{E000}d"), "abcd")
  // 非 BMP 字符与未分配码位同样可能缺字形。
  assert_eq(desktop_sanitize_line("x\u{1F600}y\u{20000}z"), "xyz")
  assert_eq(desktop_sanitize_line("a\u{2073}b\u{FFFE}c"), "abc")
}

///|
test "desktop_sanitize_line normalizes whitespace and controls" {
  assert_eq(
    desktop_sanitize_line("a\nb\rc\td\u{0}e\u{1F}"),
    "a b c de",
  )
}

///|
test "desktop_sanitize_line keeps UI symbols and Chinese" {
  let s = "中文（测试）、…→☰▤⚙◈•"
  assert_eq(desktop_sanitize_line(s), s)
}

///|
test "desktop_sanitize_line ascii fallback keeps only ASCII" {
  assert_eq(desktop_sanitize_line_impl("中文 a\tb…+", true), " a b+")
}
