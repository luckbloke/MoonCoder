// 会话内文件改动（diff）护栏：行级 diff 算法 / 展示格式 / JSON 往返 /
// 工具执行前后捕获 / 增量日志整条替换。

///|
fn diff_test_join_kinds(lines : Array[DiffLine]) -> String {
  let sb = StringBuilder()
  for l in lines {
    if sb.to_string() != "" {
      sb.write_string(",")
    }
    sb.write_string(l.kind)
  }
  sb.to_string()
}

///|
test "diff 算法：相同内容无改动" {
  let (lines, add, del) = desktop_diff_compute("a\nb\n", "a\nb\n")
  assert_eq(lines.length(), 0)
  assert_eq(add, 0)
  assert_eq(del, 0)
}

///|
test "diff 算法：修改中间一行产生 ctx/del/add 与正确行号" {
  let old_text = "line1\nline2\nline3\nline4\nline5\n"
  let new_text = "line1\nline2\nline3-changed\nline4\nline5\n"
  let (lines, add, del) = desktop_diff_compute(old_text, new_text)
  assert_eq(add, 1)
  assert_eq(del, 1)
  // 3 行上下文窗口内保留所有行
  assert_eq(diff_test_join_kinds(lines), "ctx,ctx,del,add,ctx,ctx")
  // 删除行：旧行号 3，新行号 0
  assert_eq(lines[2].kind, "del")
  assert_eq(lines[2].old_no, 3)
  assert_eq(lines[2].new_no, 0)
  assert_eq(lines[2].text, "line3")
  // 新增行：旧行号 0，新行号 3
  assert_eq(lines[3].kind, "add")
  assert_eq(lines[3].old_no, 0)
  assert_eq(lines[3].new_no, 3)
  assert_eq(lines[3].text, "line3-changed")
}

///|
test "diff 算法：新增文件全部为 add" {
  let (lines, add, del) = desktop_diff_compute("", "x\ny\n")
  assert_eq(add, 2)
  assert_eq(del, 0)
  assert_eq(diff_test_join_kinds(lines), "add,add")
  assert_eq(lines[0].text, "x")
  assert_eq(lines[1].text, "y")
}

///|
test "diff 算法：远离改动的上下文折叠为 meta …" {
  let old_sb = StringBuilder()
  let new_sb = StringBuilder()
  let mut i = 1
  while i <= 20 {
    let l = "row-" + i.to_string()
    old_sb.write_string(l + "\n")
    if i == 5 || i == 20 {
      new_sb.write_string("row-" + i.to_string() + "-modified\n")
    } else {
      new_sb.write_string(l + "\n")
    }
    i += 1
  }
  let (lines, add, del) = desktop_diff_compute(
    old_sb.to_string(),
    new_sb.to_string(),
  )
  assert_eq(add, 2)
  assert_eq(del, 2)
  let mut has_meta = false
  for l in lines {
    if l.kind == "meta" && l.text == "…" {
      has_meta = true
    }
  }
  assert_true(has_meta)
  // 改动点前后各 3 行上下文，中间缺口折叠为一行 meta，远少于全量 20 行
  assert_true(lines.length() <= 14)
}

///|
test "diff 展示格式：行号补零与增删标记" {
  let add = desktop_diff_raw_line("add", 0, 2, "new")
  assert_eq(desktop_diff_line_display(add), "        2 +new")
  let del = desktop_diff_raw_line("del", 3, 0, "old")
  assert_eq(desktop_diff_line_display(del), "   3      -old")
  let ctx = desktop_diff_raw_line("ctx", 4, 5, "same")
  assert_eq(desktop_diff_line_display(ctx), "   4    5  same")
  let meta = desktop_diff_raw_line("meta", 0, 0, "…")
  assert_eq(desktop_diff_line_display(meta), "…")
}

///|
test "diff JSON 往返：字段保留且 expanded 默认折叠" {
  let m = desktop_msg("ai", "修改了文件")
  let (lines, add, del) = desktop_diff_compute("a\nb\n", "a\nc\n")
  let d = FileDiff::{
    path: "src/main.mbt",
    abs_path: "D:\\work\\src\\main.mbt",
    tool: "edit",
    additions: add,
    deletions: del,
    expanded: true,
    lines,
  }
  desktop_msg_push_diff(m, d)
  // 展开状态仅内存：序列化后不保留
  let json = desktop_msg_diffs_json(m.diffs)
  assert_eq(json, desktop_msg_diffs_json(m.diffs))
  let s = desktop_session_new("diff 往返", 0, "", "")
  s.msgs.push(m)
  let json_all = desktop_serialize_sessions([s], 0)
  let (back, _) = session_test_parse(json_all)
  assert_eq(back[0].msgs[0].diffs.length(), 1)
  let bd = back[0].msgs[0].diffs[0]
  assert_eq(bd.path, "src/main.mbt")
  assert_eq(bd.abs_path, "D:\\work\\src\\main.mbt")
  assert_eq(bd.tool, "edit")
  assert_eq(bd.additions, 1)
  assert_eq(bd.deletions, 1)
  assert_eq(bd.expanded, false)
  assert_eq(bd.lines.length(), 3)
}

///|
test "diff 挂载：同文件同工具替换并保留展开状态，超出上限淘汰最旧" {
  let m = desktop_msg("ai", "")
  let d1 = FileDiff::{
    path: "a.txt",
    abs_path: "D:\\a.txt",
    tool: "write_file",
    additions: 1,
    deletions: 0,
    expanded: true,
    lines: [desktop_diff_raw_line("add", 0, 1, "one")],
  }
  desktop_msg_push_diff(m, d1)
  m.diffs[0] = FileDiff::{
    path: m.diffs[0].path,
    abs_path: m.diffs[0].abs_path,
    tool: m.diffs[0].tool,
    additions: m.diffs[0].additions,
    deletions: m.diffs[0].deletions,
    expanded: true,
    lines: m.diffs[0].lines,
  }
  let d2 = FileDiff::{
    path: "a.txt",
    abs_path: "D:\\a.txt",
    tool: "write_file",
    additions: 2,
    deletions: 0,
    expanded: false,
    lines: [
      desktop_diff_raw_line("add", 0, 1, "one"),
      desktop_diff_raw_line("add", 0, 2, "two"),
    ],
  }
  desktop_msg_push_diff(m, d2)
  assert_eq(m.diffs.length(), 1)
  assert_eq(m.diffs[0].additions, 2)
  // 替换时应沿用旧卡片的展开状态
  assert_eq(m.diffs[0].expanded, true)
  // 不同工具视为独立卡片
  let d3 = FileDiff::{
    path: "a.txt",
    abs_path: "D:\\a.txt",
    tool: "edit",
    additions: 1,
    deletions: 1,
    expanded: false,
    lines: [desktop_diff_raw_line("ctx", 1, 1, "one")],
  }
  desktop_msg_push_diff(m, d3)
  assert_eq(m.diffs.length(), 2)
  // 超出 DIFF_MAX_PER_MSG 时淘汰最旧
  let mut i = 0
  while i < DIFF_MAX_PER_MSG + 5 {
    let d = FileDiff::{
      path: "f" + i.to_string() + ".txt",
      abs_path: "D:\\f" + i.to_string() + ".txt",
      tool: "write_file",
      additions: 1,
      deletions: 0,
      expanded: false,
      lines: [desktop_diff_raw_line("add", 0, 1, "x")],
    }
    desktop_msg_push_diff(m, d)
    i += 1
  }
  assert_eq(m.diffs.length(), DIFF_MAX_PER_MSG)
}

///|
test "diff 捕获：write_file 新建 / 修改 / 失败与无变化" {
  let file = "mooncoder-test-diff-capture.tmp"
  ignore(@mooncoder.js_delete_file(file))
  let args = "{\"path\":\"mooncoder-test-diff-capture.tmp\"}"
  // 1) 新建文件：之前不存在 → 全部为新增
  let p0 = desktop_diff_prepare("", "write_file", args)
  assert_true(p0 is Some(_))
  @mooncoder.js_write_file(file, "hello\nworld\n")
  match p0 {
    Some(p) => {
      assert_eq(p.existed, false)
      assert_eq(p.display_path, file)
      match desktop_diff_finish(p, "OK: 已写入") {
        Some(d) => {
          assert_eq(d.additions, 2)
          assert_eq(d.deletions, 0)
          assert_eq(d.tool, "write_file")
          assert_eq(d.lines.length(), 2)
        }
        None => fail("expected diff for new file")
      }
    }
    None => fail("expected pending edit")
  }
  // 2) 修改已有文件：捕获改动前后差异
  let p1 = desktop_diff_prepare("", "write_file", args)
  @mooncoder.js_write_file(file, "hello\nmoonbit\n")
  match p1 {
    Some(p) => {
      assert_eq(p.existed, true)
      assert_eq(p.before, "hello\nworld\n")
      match desktop_diff_finish(p, "OK") {
        Some(d) => {
          assert_eq(d.additions, 1)
          assert_eq(d.deletions, 1)
        }
        None => fail("expected diff for modified file")
      }
    }
    None => fail("expected pending edit")
  }
  // 3) 工具失败：不以 OK 开头的结果不产生 diff
  let p2 = desktop_diff_prepare("", "edit", args)
  match p2 {
    Some(p) => {
      assert_true(desktop_diff_finish(p, "ERROR: old_text 未找到") is None)
    }
    None => fail("expected pending edit")
  }
  // 4) 结果 OK 但内容未变化：不产生空 diff
  let p3 = desktop_diff_prepare("", "edit", args)
  match p3 {
    Some(p) => {
      assert_true(desktop_diff_finish(p, "OK: 完成") is None)
    }
    None => fail("expected pending edit")
  }
  // 5) 非跟踪工具 / 非法参数：不准备快照
  assert_true(desktop_diff_prepare("", "read_file", args) is None)
  assert_true(desktop_diff_prepare("", "write_file", "not-json") is None)
  assert_true(desktop_diff_prepare("", "write_file", "{\"path\":\"\"}") is None)
  // 6) 相对路径按 workdir 解析并生成展示路径
  match
    desktop_diff_prepare(
      "D:\\work",
      "write_file",
      "{\"path\":\"src\\\\foo.mbt\"}",
    ) {
    Some(p) => {
      assert_eq(p.abs_path, "D:\\work\\src\\foo.mbt")
      assert_eq(p.display_path, "src/foo.mbt")
    }
    None => fail("expected pending edit for relative path")
  }
  ignore(@mooncoder.js_delete_file(file))
}

///|
test "diff 持久化：diffs 变化触发整条替换，重载后保留" {
  let path = "mooncoder-test-diff-persist.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("diff 落盘", 0, "", "")
  let m = desktop_msg("ai", "正在修改")
  s.msgs.push(m)
  let sessions : Array[Session] = [s]
  // 首次快照
  desktop_persist_incremental(sessions, 0)
  // 追加 diff（正文长度不变、tool_log 未变）：必须走整条 r 而不是 p
  let diff = FileDiff::{
    path: "main.mbt",
    abs_path: "D:\\work\\main.mbt",
    tool: "edit",
    additions: 1,
    deletions: 1,
    expanded: false,
    lines: [
      desktop_diff_raw_line("del", 2, 0, "old"),
      desktop_diff_raw_line("add", 0, 2, "new"),
    ],
  }
  desktop_msg_push_diff(m, diff)
  desktop_persist_incremental(sessions, 0)
  // 再追加一条 tool_log（不改变正文与 diffs）：也必须整条替换
  m.tool_log.push("[调用] edit {\"path\":\"main.mbt\"}")
  desktop_persist_incremental(sessions, 0)
  let (back, _) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(back.length(), 1)
  let bm = back[0].msgs[0]
  assert_eq(bm.text, "正在修改")
  assert_eq(bm.tool_log.length(), 1)
  assert_eq(bm.diffs.length(), 1)
  assert_eq(bm.diffs[0].path, "main.mbt")
  assert_eq(bm.diffs[0].additions, 1)
  assert_eq(bm.diffs[0].deletions, 1)
  assert_eq(bm.diffs[0].lines.length(), 2)
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
}
