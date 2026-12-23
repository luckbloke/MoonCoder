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
test "desktop_sidebar_tree hides collapsed subtrees" {
  let parent = desktop_session_new("parent", 0, "", "")
  let child = desktop_session_new("child", parent.id, "planner", "")
  let grand = desktop_session_new("grand", child.id, "executor", "")
  let sessions = [parent, child, grand]
  // 全部展开：父 -> 子 -> 孙
  assert_eq(desktop_sidebar_tree(sessions, Map([]), false), [
    (0, 0), (1, 1), (2, 2),
  ])
  // 折叠父会话：直接子会话与孙会话都不出现
  assert_eq(
    desktop_sidebar_tree(sessions, Map([(parent.id, true)]), false),
    [(0, 0)],
  )
  // 折叠中间的会话：只隐藏它自己的子树，父会话仍在
  assert_eq(
    desktop_sidebar_tree(sessions, Map([(child.id, true)]), false),
    [(0, 0), (1, 1)],
  )
  // 搜索时临时全部展开（expand_all=true），避免折叠把匹配项挡住
  assert_eq(
    desktop_sidebar_tree(sessions, Map([(parent.id, true)]), true),
    [(0, 0), (1, 1), (2, 2)],
  )
  // 折叠状态按会话 id 记忆，不影响其它父会话
  assert_eq(
    desktop_sidebar_tree(sessions, Map([(grand.id, true)]), false),
    [(0, 0), (1, 1), (2, 2)],
  )
}

///|
test "desktop_sidebar_rows groups by workspace and matches workspace names" {
  let a = desktop_session_new("alpha", 0, "", "D:\\proj\\alpha")
  let b = desktop_session_new("beta", 0, "", "D:\\proj\\beta")
  let child = desktop_session_new("planner", a.id, "planner", "D:\\proj\\alpha")
  let sessions = [a, b, child]
  let rows = desktop_sidebar_rows(sessions, "", "", Map([]), Map([]))
  // alpha 组（头 + 主会话 + 子会话）+ beta 组（头 + 主会话）
  assert_eq(rows.length(), 5)
  assert_eq(rows[0].kind, 0)
  assert_eq(rows[0].label, "alpha")
  assert_eq(rows[0].count, 2)
  // 工作区头保留原始大小写的路径，供「＋」新建会话直接使用
  assert_eq(rows[0].workdir, "D:\\proj\\alpha")
  assert_eq(rows[0].key, "d:\\proj\\alpha")
  assert_eq(rows[3].workdir, "D:\\proj\\beta")
  assert_eq(rows[1].kind, 1)
  assert_eq(rows[1].idx, 0)
  assert_eq(rows[2].idx, 2)
  assert_eq(rows[2].depth, 1)
  assert_eq(rows[3].kind, 0)
  assert_eq(rows[3].label, "beta")
  assert_eq(rows[4].idx, 1)
  // 搜索工作区名：命中 alpha 组，整组会话都显示（即使标题不含 alpha）
  let hit = desktop_sidebar_rows(sessions, "", "alpha", Map([]), Map([]))
  assert_eq(hit.length(), 3)
  assert_eq(hit[0].label, "alpha")
  assert_eq(hit[0].count, 2)
  // 折叠 alpha 组：只剩组头 + beta 组
  let folded = desktop_sidebar_rows(
    sessions,
    "",
    "",
    Map([]),
    Map([("d:\\proj\\alpha", true)]),
  )
  assert_eq(folded.length(), 3)
  assert_true(folded[0].collapsed)
  assert_eq(folded[0].label, "alpha")
  assert_eq(folded[1].label, "beta")
  assert_eq(folded[2].idx, 1)
}

///|
test "desktop_sidebar_rows folds multiple executors as one clickable group" {
  let root = desktop_session_new("main", 0, "", "D:\\proj\\alpha")
  let planner = desktop_session_new("规划者", root.id, "规划者", "D:\\proj\\alpha")
  let ex1 = desktop_session_new("执行者 1/2", root.id, "执行者 1/2", "D:\\proj\\alpha")
  let ex2 = desktop_session_new("执行者 2/2", root.id, "执行者 2/2", "D:\\proj\\alpha")
  let reviewer = desktop_session_new("审查者", root.id, "审查者", "D:\\proj\\alpha")
  let sessions = [root, planner, ex1, ex2, reviewer]
  let rows = desktop_sidebar_rows(sessions, "", "", Map([]), Map([]))
  // 工作区头 + 根会话 + 规划者 + 执行者小组头 + 2 个执行者 + 审查者
  assert_eq(rows.length(), 7)
  assert_eq(rows[3].kind, 2)
  assert_eq(rows[3].label, "执行者")
  assert_eq(rows[3].count, 2)
  assert_eq(rows[4].idx, 2)
  assert_eq(rows[4].depth, 2)
  assert_eq(rows[5].idx, 3)
  assert_eq(rows[6].idx, 4)
  // 折叠执行者小组：两名执行者一起收起，其余会话不受影响
  let exec_key = "#exec:" + root.id.to_string()
  let folded = desktop_sidebar_rows(sessions, "", "", Map([]), Map([(exec_key, true)]))
  assert_eq(folded.length(), 5)
  assert_true(folded[3].collapsed)
  assert_eq(folded[3].count, 2)
  assert_eq(folded[4].idx, 4)
  // 搜索时临时展开小组，只保留命中的执行者
  let hit = desktop_sidebar_rows(
    sessions,
    "",
    "执行者 2",
    Map([]),
    Map([(exec_key, true)]),
  )
  assert_eq(hit.length(), 2)
  assert_eq(hit[1].idx, 3)
}

///|
test "desktop_sidebar_tree survives cyclic / duplicate session ids" {
  // 运行期数据被破坏时的最后一道防线：树遍历不能无限递归。
  let root = desktop_session_new("root", 0, "", "")
  let child = desktop_session_new("child", root.id, "", "")
  // 构造互环 + 重复 id
  root.parent = child.id
  child.parent = root.id
  let cyc = [root, child]
  let tree = desktop_sidebar_tree(cyc, Map([]), false)
  assert_true(tree.length() <= cyc.length())
  // 自环
  let self = desktop_session_new("self", 0, "", "")
  self.parent = self.id
  let tree2 = desktop_sidebar_tree([self], Map([]), false)
  assert_true(tree2.length() <= 1)
  // 重复 id：子会话 id 与父会话相同，仍不能递归爆栈
  let p = desktop_session_new("p", 0, "", "")
  let c = desktop_session_new("c", p.id, "", "")
  c.id = p.id
  let tree3 = desktop_sidebar_tree([p, c], Map([]), false)
  assert_true(tree3.length() <= 2)
}
