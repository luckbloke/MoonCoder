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

// 白盒测试：写操作的工作区边界（审计 P1-3）。四类逃逸必须被拒绝：
// 兄弟目录同名前缀、上级目录、其它盘、.. 回溯。
test "path_within_root rejects escapes" {
  let root = "D:\\work\\proj"
  assert_true(path_within_root(root, "D:\\work\\proj\\a.txt"))
  assert_true(path_within_root(root, "D:\\work\\proj\\sub\\b.txt"))
  // 中间段 .. 回溯回工作区内仍算在内
  assert_true(path_within_root(root, "D:\\work\\proj\\sub\\..\\c.txt"))
  // 前缀相同的兄弟目录不是工作区
  assert_true(!path_within_root(root, "D:\\work\\proj-evil\\a.txt"))
  assert_true(!path_within_root(root, "D:\\work\\a.txt"))
  assert_true(!path_within_root(root, "D:\\work\\proj\\..\\escape.txt"))
  assert_true(!path_within_root(root, "C:\\Windows\\x.txt"))
  // 未设置工作区（CLI 裸跑）时不做限制
  assert_true(path_within_root("", "C:\\anywhere\\x.txt"))
}

// 白盒测试：显式 workdir 优先，未传时退回进程级 tool_cwd（桌面并行执行者靠这个隔离）。
test "resolve_tool_path_in prefers explicit workdir" {
  assert_eq(resolve_tool_path_in("a.txt", "D:\\w1"), "D:\\w1\\a.txt")
  assert_eq(resolve_tool_path_in("a.txt", "D:\\w2"), "D:\\w2\\a.txt")
  let prev = tool_cwd()
  set_tool_cwd("D:\\global")
  assert_eq(resolve_tool_path_in("a.txt", "D:\\explicit"), "D:\\explicit\\a.txt")
  assert_eq(resolve_tool_path_in("a.txt", ""), "D:\\global\\a.txt")
  set_tool_cwd(prev)
}

// 白盒测试：path_allowed 同时做解析与边界判断（工具层对外的入口）。
test "path_allowed combines resolution and boundary" {
  assert_true(!path_allowed("D:\\work\\proj", "..\\outside.txt"))
  assert_true(!path_allowed("D:\\work\\proj", "D:\\other\\x.txt"))
  assert_true(path_allowed("D:\\work\\proj", "sub\\ok.txt"))
  assert_true(path_allowed("", "D:\\other\\x.txt"))
}

// Windows 路径大小写不敏感：大小写变体不能绕过边界。
test "path_within_root is case-insensitive on Windows" {
  assert_true(path_within_root("D:\\Work\\Proj", "d:\\work\\proj\\a.txt"))
  assert_true(path_within_root("D:\\Work\\Proj", "D:\\WORK\\PROJ\\SUB\\b.txt"))
  assert_true(!path_within_root("D:\\Work\\Proj", "D:\\Work\\ProjEvil\\a.txt"))
}

// 集成受限模式：空白名单 = 不限制；非空白名单只放行列出的工具。
test "tool allowlist filters integration tools" {
  assert_true(tool_allowed([], "read_file"))
  assert_true(tool_allowed(["read_file", "list_dir"], "list_dir"))
  assert_true(!tool_allowed(["read_file"], "write_file"))
  assert_true(!tool_allowed(["read_file"], "run_command"))
  assert_true(!tool_allowed(["read_file"], "integration_send_file"))
}
