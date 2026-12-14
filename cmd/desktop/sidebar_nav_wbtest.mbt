// 侧栏 / 工作区导航纯函数的小护栏：上级目录解析。
//
// 工作区面板新增「点击文件夹进入 / 上级目录」后，父路径计算是唯一容易
// 出错（多删一个字符、把 C: 当父级）的地方，这里固定住边界。

///|
test "desktop_parent_dir basics" {
  assert_eq(desktop_parent_dir(""), "")
  assert_eq(desktop_parent_dir("."), "")
  assert_eq(desktop_parent_dir("C:\\"), "")
  assert_eq(desktop_parent_dir("C:\\a"), "")
  assert_eq(desktop_parent_dir("C:\\a\\b"), "C:\\a")
  assert_eq(desktop_parent_dir("C:\\a\\b\\"), "C:\\a")
  assert_eq(desktop_parent_dir("D:\\x\\y\\z"), "D:\\x\\y")
  assert_eq(desktop_parent_dir("/a/b"), "/a")
  assert_eq(desktop_parent_dir("/a"), "")
}

///|
test "desktop_queue_height caps visible cards" {
  assert_eq(desktop_queue_height(0), 0.0)
  assert_eq(desktop_queue_height(1), QUEUE_HEADER_H + QUEUE_CARD_H + 2.0)
  // 超过 QUEUE_MAX_CARDS 后不再增高，避免吃掉整个文稿区
  assert_eq(
    desktop_queue_height(QUEUE_MAX_CARDS + 9),
    QUEUE_HEADER_H + QUEUE_MAX_CARDS.to_double() * QUEUE_CARD_H + 2.0,
  )
}

///|
test "desktop_join_messages skips blanks and joins with blank line" {
  assert_eq(desktop_join_messages([]), "")
  assert_eq(desktop_join_messages(["  ", ""]), "")
  assert_eq(desktop_join_messages(["a", "  ", "b"]), "a\n\nb")
  assert_eq(desktop_join_messages([" a \n", " b "]), "a\n\nb")
}

///|
test "desktop_sidebar_collapsed defaults to expanded" {
  assert_true(!desktop_sidebar_collapsed(Map([]), 7))
  let m : Map[Int, Bool] = Map([(7, true), (9, false)])
  assert_true(desktop_sidebar_collapsed(m, 7))
  assert_true(!desktop_sidebar_collapsed(m, 9))
  assert_true(!desktop_sidebar_collapsed(m, 8))
}

///|
test "desktop_sidebar_order hides collapsed subtrees" {
  let parent = desktop_session_new("parent", 0, "", "")
  let child = desktop_session_new("child", parent.id, "planner", "")
  let grand = desktop_session_new("grand", child.id, "executor", "")
  let sessions = [parent, child, grand]
  // 全部展开：父 -> 子 -> 孙
  assert_eq(desktop_sidebar_order(sessions, "", Map([])), [
    (0, 0), (1, 1), (2, 2),
  ])
  // 折叠父会话：直接子会话与孙会话都不出现
  assert_eq(
    desktop_sidebar_order(sessions, "", Map([(parent.id, true)])),
    [(0, 0)],
  )
  // 折叠中间的会话：只隐藏它自己的子树，父会话仍在
  assert_eq(
    desktop_sidebar_order(sessions, "", Map([(child.id, true)])),
    [(0, 0), (1, 1)],
  )
  // 搜索时临时全部展开，避免折叠把匹配项挡住
  assert_eq(
    desktop_sidebar_order(sessions, "grand", Map([(parent.id, true)])),
    [(2, 2)],
  )
  // 折叠状态按会话 id 记忆，不影响其它父会话
  assert_eq(
    desktop_sidebar_order(sessions, "", Map([(grand.id, true)])),
    [(0, 0), (1, 1), (2, 2)],
  )
}
