///|
/// 控制台（conhost）字库没有 emoji：写出去只会显示缺字方框，看起来像乱码。
/// 这里验证过滤逻辑只删「真渲染不了」的码点，CLI 自己用的符号必须保留。
test "console_strip_pictographs drops emoji and joiners" {
  assert_eq(console_strip_pictographs("hi! \u{1F60A} 你好"), "hi!  你好")
  assert_eq(console_strip_pictographs("a\u{FE0F}b"), "ab")
  assert_eq(console_strip_pictographs("a\u{200D}b"), "ab")
  assert_eq(console_strip_pictographs("x\u{FFFD}y"), "xy")
  assert_eq(console_strip_pictographs("\u{1F1E8}\u{1F1F3}"), "")
}

///|
test "console_strip_pictographs keeps console-safe symbols" {
  assert_eq(console_strip_pictographs("no emoji"), "no emoji")
  assert_eq(console_strip_pictographs("» · … × ✓ ▶ ◆"), "» · … × ✓ ▶ ◆")
  assert_eq(console_strip_pictographs("中文，世界"), "中文，世界")
}
