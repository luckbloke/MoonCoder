// 白盒测试：工具相对路径必须锚定到当前工作目录（tool_cwd），
// 避免从盘符根启动时把 list_dir(".") 解析到整盘根目录。

test "resolve_tool_path anchors relative paths to tool cwd" {
  let prev = tool_cwd()
  set_tool_cwd("D:\\work\\proj")
  assert_eq(resolve_tool_path("."), "D:\\work\\proj")
  assert_eq(resolve_tool_path(""), "D:\\work\\proj")
  assert_eq(resolve_tool_path("src\\main.mbt"), "D:\\work\\proj\\src\\main.mbt")
  assert_eq(resolve_tool_path("src/main.mbt"), "D:\\work\\proj\\src/main.mbt")
  // 绝对路径原样返回（不重复拼接）
  assert_eq(resolve_tool_path("D:\\other\\x.txt"), "D:\\other\\x.txt")
  assert_eq(resolve_tool_path("\\\\server\\share\\a"), "\\\\server\\share\\a")
  assert_eq(resolve_tool_path("\\rooted"), "\\rooted")
  // cwd 带尾分隔符时不产生双斜杠
  set_tool_cwd("D:\\work\\proj\\")
  assert_eq(resolve_tool_path("a.txt"), "D:\\work\\proj\\a.txt")
  set_tool_cwd("")
  assert_eq(resolve_tool_path("a.txt"), "a.txt")
  set_tool_cwd(prev)
}
