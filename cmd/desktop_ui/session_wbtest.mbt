// 会话持久化护栏：读写往返一致 / v1 迁移 / 截断边界 / 真实文件读写。
//
// 拆分出 session.mbt 之后才有这组测试（之前只能靠重启客户端肉眼验证）：
// serialize / parse 都是纯函数，因此可以完整覆盖字段，不必启动窗口。

///|
fn session_test_parse(content : String) -> (Array[Session], Int) {
  let (sessions, active, _valid) = desktop_parse_sessions_checked(content)
  ignore(desktop_sanitize_sessions(sessions))
  (sessions, active)
}

///|
/// 重复字符 n 次（生成定长字符串，避免手写长字面量）。
fn session_test_repeat(ch : Char, n : Int) -> String {
  let sb = StringBuilder()
  let mut i = 0
  while i < n {
    sb.write_char(ch)
    i = i + 1
  }
  sb.to_string()
}

///|
test "serialize -> parse 保留全部持久化字段" {
  let s0 = desktop_session_new("会话 A", 0, "", "D:\\work")
  s0.summary = "早期摘要"
  s0.compressed_upto = 3
  s0.title = "会话 A"
  s0.msgs.push(desktop_msg("user", "带 \"引号\" 与\n换行"))
  let m1 = desktop_agent_msg("执行者", "结论")
  m1.reasoning = "先看代码"
  m1.show_reasoning = true
  m1.show_tools = false
  m1.tool_log.push("▸ run_command dir")
  m1.tool_log.push("[完成] ok")
  s0.msgs.push(m1)
  let s1 = desktop_session_new("飞书 · 123456", 0, "", "")
  s1.msgs.push(desktop_msg("sys", "镜像说明"))
  // id / parent 走构造器参数，验证非 0 父子关系也能往返
  let s2 = desktop_session_new("子会话", s0.id, "审查者", "")
  let json = desktop_serialize_sessions([s0, s1, s2], 2)
  let (back, active) = session_test_parse(json)
  assert_eq(active, 2)
  assert_eq(back.length(), 3)
  // 会话级字段
  assert_eq(back[0].title, "会话 A")
  assert_eq(back[0].id, s0.id)
  assert_eq(back[0].workdir, "D:\\work")
  assert_eq(back[0].summary, "早期摘要")
  assert_eq(back[0].compressed_upto, 3)
  // 毫秒超出 Int32：必须按 Int64 比较（旧代码 .to_int() 两侧都饱和，测不出问题）
  assert_eq(back[0].created.to_int64(), s0.created.to_int64())
  assert_eq(back[0].msgs.length(), 2)
  // 消息级字段（reasoning / tool_log / show_* 是最容易漏落盘的一组）
  assert_eq(back[0].msgs[0].role, "user")
  assert_eq(back[0].msgs[0].text, "带 \"引号\" 与\n换行")
  assert_eq(back[0].msgs[1].agent, "执行者")
  assert_eq(back[0].msgs[1].text, "结论")
  assert_eq(back[0].msgs[1].reasoning, "先看代码")
  assert_eq(back[0].msgs[1].show_reasoning, true)
  assert_eq(back[0].msgs[1].show_tools, false)
  assert_eq(back[0].msgs[1].tool_log.length(), 2)
  assert_eq(back[0].msgs[1].tool_log[0], "▸ run_command dir")
  assert_eq(back[0].msgs[1].tool_log[1], "[完成] ok")
  // 默认值不应污染缺省项
  assert_eq(back[1].summary, "")
  assert_eq(back[1].msgs[0].reasoning, "")
  assert_eq(back[1].msgs[0].show_tools, true)
  // 父子会话 id 关系在重启后仍然有效
  assert_eq(back[2].parent, s0.id)
  assert_eq(back[2].agent_name, "审查者")
}

///|
test "v1 文件迁移：created 兜底 + 缺省字段回落" {
  // v1 = 没有 schema_version；created 是开机毫秒（旧版 GetTickCount64）。
  let v1 = "{\"active\":0,\"sessions\":[{\"title\":\"旧会话\",\"id\":5,\"created\":3600000," +
    "\"msgs\":[{\"role\":\"user\",\"text\":\"你好\"},{\"role\":\"ai\",\"text\":\"回复\"," +
    "\"tool_log\":[\"旧日志\"]}]}]}"
  let (sessions, active) = session_test_parse(v1)
  assert_eq(sessions.length(), 1)
  assert_eq(active, 0)
  let s = sessions[0]
  assert_eq(s.title, "旧会话")
  assert_eq(s.id, 5)
  // 1 小时开机计时不是合法墙钟 → 用近似加载时间兜底（2020 之后）
  assert_true(s.created > 1577836800000.0)
  assert_eq(s.msgs.length(), 2)
  // 老文件没有 reasoning / show_reasoning：折叠区为空且收起
  assert_eq(s.msgs[0].reasoning, "")
  assert_eq(s.msgs[0].show_reasoning, false)
  // 没有 show_tools：默认展开（单条结果的折叠状态不走 show_tools）
  assert_eq(s.msgs[1].show_tools, true)
  assert_eq(s.msgs[1].tool_log.length(), 1)
}

///|
test "解析容错：坏 json / 错类型 / 未知字段 / 更高版本" {
  let (broken, active0) = session_test_parse("这不是 json")
  assert_eq(broken.length(), 0)
  assert_eq(active0, 0)
  let (wrong_type, _) = session_test_parse("{\"sessions\":\"字符串\"}")
  assert_eq(wrong_type.length(), 0)
  let (future, _) = session_test_parse(
    "{\"schema_version\":99,\"active\":0,\"sessions\":[{\"title\":\"未来\",\"id\":1," +
    "\"unknown_field\":{\"x\":1},\"msgs\":[]}]}",
  )
  assert_eq(future.length(), 1)
  assert_eq(future[0].title, "未来")
  assert_eq(future[0].msgs.length(), 0)
}

///|
test "持久化截断：reasoning 边界（等于上限不截、超 1 字截）" {
  let cap = REASONING_PERSIST_CAP
  let exact = session_test_repeat('a', cap)
  assert_eq(desktop_persist_truncate(exact, cap), exact)
  let head = (cap * 3) / 4
  let tail = cap - head
  let cut = desktop_persist_truncate(session_test_repeat('b', cap + 1), cap)
  assert_true(cut.has_prefix(session_test_repeat('b', head)))
  assert_true(cut.has_suffix(session_test_repeat('b', tail)))
  // 中间是截断标记：保留 head + tail，另外多出标记字符
  let marker = "\n…（已截断 1 字）…\n"
  assert_eq(cut.length(), cap + desktop_char_count(marker))
}

///|
test "持久化截断：tool_log 只落盘最近 60 条" {
  let s = desktop_session_new("T", 0, "", "")
  let m = desktop_msg("ai", "x")
  let mut i = 0
  while i < 70 {
    m.tool_log.push("entry " + i.to_string())
    i = i + 1
  }
  s.msgs.push(m)
  let json = desktop_serialize_sessions([s], 0)
  let (back, _) = session_test_parse(json)
  assert_eq(back[0].msgs[0].tool_log.length(), TOOL_LOG_PERSIST_MAX)
  assert_eq(back[0].msgs[0].tool_log[0], "entry 10")
  assert_eq(back[0].msgs[0].tool_log[59], "entry 69")
}

///|
test "save -> load 走真实文件保持一致" {
  let path = "mooncoder-test-sessions.json"
  let prev_read = g_sessions_path.val
  let prev_write = g_sessions_write_path.val
  g_sessions_path.val = path
  g_sessions_write_path.val = path
  let s = desktop_session_new("落盘会话", 0, "", "")
  s.msgs.push(desktop_msg("user", "写入测试"))
  let m = desktop_msg("ai", "回复")
  m.reasoning = "思考"
  s.msgs.push(m)
  desktop_save_sessions([s], 0)
  assert_true(@mooncoder.js_path_exists(path))
  let (back, active) = desktop_load_sessions()
  g_sessions_path.val = prev_read
  g_sessions_write_path.val = prev_write
  assert_eq(back.length(), 1)
  assert_eq(active, 0)
  assert_eq(back[0].title, "落盘会话")
  assert_eq(back[0].msgs.length(), 2)
  assert_eq(back[0].msgs[0].text, "写入测试")
  assert_eq(back[0].msgs[1].reasoning, "思考")
  assert_true(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
}

///|
test "load 缺文件回落为一个空会话" {
  let path = "mooncoder-test-sessions-missing.json"
  let prev_read = g_sessions_path.val
  let prev_write = g_sessions_write_path.val
  ignore(@mooncoder.js_delete_file(path))
  g_sessions_path.val = path
  g_sessions_write_path.val = path
  let (sessions, active) = desktop_load_sessions()
  g_sessions_path.val = prev_read
  g_sessions_write_path.val = prev_write
  assert_eq(sessions.length(), 1)
  assert_eq(active, 0)
  assert_eq(sessions[0].title, "新会话")
  assert_eq(sessions[0].msgs.length(), 0)
}

///|
test "created 落盘不被 Int32 饱和（1.7e12 仍原样）" {
  // 墙钟毫秒约 1.3e13，Int 只有 32 位：.to_int() 会饱和成 2147483647，
  // 于是 sessions.json 里每个会话的 created 都变成 1970-01-25。
  assert_eq(@mooncoder.js_ms_to_string(1_700_000_000_000.0), "1700000000000")
  assert_eq(@mooncoder.js_ms_to_string(0.0), "0")
  let json = "{\"schema_version\":2,\"active\":0,\"sessions\":[{\"title\":\"t\",\"id\":1," +
    "\"created\":1700000000000,\"msgs\":[]}]}"
  let (sessions, _) = session_test_parse(json)
  // 再写回去：created 必须还是 2200000000000（不是 2147483647）
  let out = desktop_serialize_sessions(sessions, 0)
  let (back, _) = session_test_parse(out)
  assert_eq(back[0].created.to_int64(), 1_700_000_000_000L)
}

///|
test "消息 mid：新建不重复、落盘往返后保持原值" {
  let a = desktop_msg("user", "甲")
  let b = desktop_msg("ai", "乙")
  assert_true(a.mid > 0)
  assert_true(b.mid > a.mid)
  let s = desktop_session_new("mid", 0, "", "")
  s.msgs.push(a)
  s.msgs.push(b)
  let (back, _) = session_test_parse(desktop_serialize_sessions([s], 0))
  assert_eq(back[0].msgs[0].mid, a.mid)
  assert_eq(back[0].msgs[1].mid, b.mid)
  // 读回后新发的号必须大于文件里的最大值
  let c = desktop_msg("sys", "丙")
  assert_true(c.mid > b.mid)
}

///|
test "稳定寻址：会话删除 / 消息消失后写入返回 false 而不是写错位置" {
  let s = desktop_session_new("寻址", 0, "", "")
  let m0 = desktop_msg("user", "问")
  let m1 = desktop_msg("ai", "答")
  s.msgs.push(m0)
  s.msgs.push(m1)
  let sessions : Array[Session] = [s]
  // 命中：写到 m1，m0 不受影响
  let ok = desktop_msg_with(sessions, s.id, m1.mid, fn(m) { m.text = "改过" })
  assert_true(ok)
  assert_eq(s.msgs[1].text, "改过")
  assert_eq(s.msgs[0].text, "问")
  // 消息不存在 → false，任何消息都不变
  let miss = desktop_msg_with(sessions, s.id, m1.mid + 9999, fn(m) { m.text = "不该写" })
  assert_true(!miss)
  assert_eq(s.msgs[1].text, "改过")
  // 会话不存在 → false（模拟会话被删除后后台回调仍在跑）
  let gone = desktop_msg_with(sessions, s.id + 12345, m1.mid, fn(m) { m.text = "不该写" })
  assert_true(!gone)
  assert_eq(s.msgs[1].text, "改过")
}

///|
test "稳定寻址：消息被裁剪后不会落到相邻消息上" {
  // 模拟压缩 / 裁剪把第 0 条移除：旧的下标寻址会写到原来的第 1 条。
  let s = desktop_session_new("裁剪", 0, "", "")
  let keep = desktop_msg("ai", "保留")
  s.msgs.push(desktop_msg("user", "被裁掉"))
  s.msgs.push(keep)
  let sessions : Array[Session] = [s]
  let victim = s.msgs[0].mid
  ignore(s.msgs.remove(0))
  assert_eq(s.msgs.length(), 1)
  let ok = desktop_msg_with(sessions, s.id, victim, fn(m) { m.text = "不该写" })
  assert_true(!ok)
  assert_eq(s.msgs[0].text, "保留")
  // 正确的 mid 仍然命中
  assert_true(desktop_msg_with(sessions, s.id, keep.mid, fn(m) { m.text = "续写" }))
  assert_eq(s.msgs[0].text, "续写")
}

// ---------------------------------------------------------------------------
// 增量持久化：快照 + 追加日志
// ---------------------------------------------------------------------------

///|
/// 把全局落盘状态切到一条测试专用的路径（返回旧的 (read, write) 供还原）。
fn session_test_use_path(path : String) -> (String, String) {
  let prev = (g_sessions_path.val, g_sessions_write_path.val)
  g_sessions_path.val = path
  g_sessions_write_path.val = path
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
  // 模拟进程刚启动：影子里什么都没有
  desktop_shadow_rebuild([], -1)
  g_persist_order.val = []
  g_persist_active.val = -1
  g_journal_ops.val = 0
  g_journal_seq.val = 0
  prev
}

///|
fn session_test_restore_path(prev : (String, String)) -> Unit {
  g_sessions_path.val = prev.0
  g_sessions_write_path.val = prev.1
  desktop_shadow_rebuild([], -1)
  g_persist_order.val = []
  g_persist_active.val = -1
  g_journal_ops.val = 0
  g_journal_seq.val = 0
}

///|
test "增量落盘：新增消息只追加日志，快照不动，加载后一致" {
  let path = "mooncoder-test-inc-add.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("增量", 0, "", "")
  s.msgs.push(desktop_msg("user", "第一句"))
  let sessions : Array[Session] = [s]
  // 首次落盘：没有影子 → 直接写快照
  desktop_persist_incremental(sessions, 0)
  let snap1 = @mooncoder.js_path_size(path)
  assert_true(snap1 > 0)
  // 首次落盘会把日志写成空文件（存在但不占位）
  assert_eq(@mooncoder.js_path_size(path + ".journal"), 0)
  // 追加一条消息：只应写日志，快照字节数不变
  s.msgs.push(desktop_msg("ai", "第二句"))
  desktop_persist_incremental(sessions, 0)
  assert_true(@mooncoder.js_path_exists(path + ".journal"))
  assert_eq(@mooncoder.js_path_size(path), snap1)
  let (back, active) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(active, 0)
  assert_eq(back.length(), 1)
  assert_eq(back[0].msgs.length(), 2)
  assert_eq(back[0].msgs[0].text, "第一句")
  assert_eq(back[0].msgs[1].text, "第二句")
  // 日志小到只有一条记录：远小于快照
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
}

///|
test "增量落盘：流式正文按后缀追加（不是整条重写）" {
  let path = "mooncoder-test-inc-stream.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("流式", 0, "", "")
  let m = desktop_msg("ai", "")
  s.msgs.push(m)
  let sessions : Array[Session] = [s]
  desktop_persist_incremental(sessions, 0)
  let snap1 = @mooncoder.js_path_size(path)
  m.text = m.text + "思考"
  desktop_persist_incremental(sessions, 0)
  let j1 = @mooncoder.js_path_size(path + ".journal")
  m.text = m.text + "完毕，这是一段更长的正文"
  desktop_persist_incremental(sessions, 0)
  let j2 = @mooncoder.js_path_size(path + ".journal")
  assert_eq(@mooncoder.js_path_size(path), snap1)
  // 每次只多写「新增的那几个字」，不会复制整条消息
  assert_true(j2 - j1 < 120)
  let (back, _) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(back[0].msgs[0].text, "思考完毕，这是一段更长的正文")
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
}

///|
test "增量落盘：正文被改写（非追加）时整条替换" {
  let path = "mooncoder-test-inc-rewrite.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("改写", 0, "", "")
  let m = desktop_msg("ai", "原来的回答")
  s.msgs.push(m)
  let sessions : Array[Session] = [s]
  desktop_persist_incremental(sessions, 0)
  // 重新生成：正文换成长度相同但前缀不同 → 必须走整条替换
  m.text = "换掉的回答"
  desktop_persist_incremental(sessions, 0)
  let (back, _) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(back[0].msgs[0].text, "换掉的回答")
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
}

///|
test "增量落盘：删除会话与切换 active 都能重放" {
  let path = "mooncoder-test-inc-del.json"
  let prev = session_test_use_path(path)
  let a = desktop_session_new("A", 0, "", "")
  a.msgs.push(desktop_msg("user", "a"))
  let b = desktop_session_new("B", 0, "", "")
  b.msgs.push(desktop_msg("user", "b"))
  let sessions : Array[Session] = [a, b]
  desktop_persist_incremental(sessions, 0)
  // 删掉 A，并切到 B
  ignore(sessions.remove(0))
  desktop_persist_incremental(sessions, 0)
  let (back, active) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(back.length(), 1)
  assert_eq(back[0].title, "B")
  assert_eq(active, 0)
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
}

///|
test "增量落盘：日志末行被截断时仍能加载（跳过坏行）" {
  let path = "mooncoder-test-inc-trunc.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("截断", 0, "", "")
  s.msgs.push(desktop_msg("user", "完整消息"))
  let sessions : Array[Session] = [s]
  desktop_persist_incremental(sessions, 0)
  s.msgs.push(desktop_msg("ai", "半行消息"))
  desktop_persist_incremental(sessions, 0)
  // 模拟写到一半崩溃：把最后一行砍掉一半
  let jp = path + ".journal"
  let full = @mooncoder.js_read_file(jp)
  let cut = @mooncoder.js_substr(full, 0, full.length() - 12)
  @mooncoder.js_write_file(jp, cut)
  let (back, _) = desktop_load_sessions()
  session_test_restore_path(prev)
  // 快照里的那条必须完好；坏行被丢弃，不应导致整份文件读不出来
  assert_eq(back.length(), 1)
  assert_eq(back[0].msgs.length(), 1)
  assert_eq(back[0].msgs[0].text, "完整消息")
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(jp))
}

///|
test "增量落盘：日志超阈值触发压缩（重写快照 + 清空日志）" {
  let path = "mooncoder-test-inc-compact.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("压缩", 0, "", "")
  s.msgs.push(desktop_msg("user", "起点"))
  let sessions : Array[Session] = [s]
  desktop_persist_incremental(sessions, 0)
  // 攒到阈值附近，再加一条触发压缩
  g_journal_ops.val = JOURNAL_COMPACT_OPS - 1
  s.msgs.push(desktop_msg("ai", "触发压缩"))
  desktop_persist_incremental(sessions, 0)
  // 压缩后日志被写空（不是删除：删除失败会导致重放时二次应用增量）
  assert_eq(@mooncoder.js_path_size(path + ".journal"), 0)
  assert_eq(g_journal_ops.val, 0)
  let (back, _) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(back[0].msgs.length(), 2)
  assert_eq(back[0].msgs[1].text, "触发压缩")
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
}

///|
test "增量落盘：等长中间改写（尾部不变）也会落盘" {
  let path = "mooncoder-test-inc-midrewrite.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("中间改写", 0, "", "")
  let m = desktop_msg("ai", "ABCDEF")
  s.msgs.push(m)
  let sessions : Array[Session] = [s]
  desktop_persist_incremental(sessions, 0)
  // 长度相同、尾部相同，只有中间字符被改写：长度+尾部指纹都看不出变化，
  // 必须靠内容摘要才能发现（审计 P1-3）。
  m.text = "ABXDEF"
  desktop_persist_incremental(sessions, 0)
  let jp = path + ".journal"
  let journal = @mooncoder.js_read_file(jp)
  // 这种改写不能用「追加后缀」表达，必须整条替换。
  assert_true(journal.contains("\"o\":\"r\""))
  let (back, _) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(back[0].msgs.length(), 1)
  assert_eq(back[0].msgs[0].text, "ABXDEF")
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(jp))
}

///|
test "日志重放幂等：快照已包含的日志行不会重复应用" {
  let path = "mooncoder-test-journal-idem.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("幂等", 0, "", "")
  s.msgs.push(desktop_msg("user", "第一条"))
  let sessions : Array[Session] = [s]
  desktop_persist_incremental(sessions, 0)
  s.msgs.push(desktop_msg("ai", "只应出现一次"))
  desktop_persist_incremental(sessions, 0)
  let jp = path + ".journal"
  let journal_before = @mooncoder.js_read_file(jp)
  assert_true(journal_before.contains("\"q\":"))
  // 模拟「快照写完、日志清空前崩溃」：快照已包含新消息和 jq，
  // 但日志还是清空前的旧内容（同一条增量）。重放时必须跳过 q <= jq。
  desktop_save_sessions(sessions, 0)
  @mooncoder.js_write_file(jp, journal_before)
  let (back, _) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(back[0].msgs.length(), 2)
  assert_eq(back[0].msgs[0].text, "第一条")
  assert_eq(back[0].msgs[1].text, "只应出现一次")
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(jp))
}

///|
fn session_test_cleanup_files(path : String) -> Unit {
  ignore(@mooncoder.js_delete_file(path))
  ignore(@mooncoder.js_delete_file(path + ".journal"))
  ignore(@mooncoder.js_delete_file(path + ".tmp"))
  ignore(@mooncoder.js_delete_file(path + ".corrupt"))
}

///|
test "损坏的 sessions.json（截断 / 乱码 / 深层嵌套）不会卡死并自动重建" {
  let path = "mooncoder-test-corrupt-snapshot.json"
  let prev = session_test_use_path(path)
  // 1) 截断的 JSON
  @mooncoder.js_write_file(path, "{\"schema_version\":2,\"sessions\":[{\"title\":\"半截")
  let (sessions, active) = desktop_load_sessions()
  assert_eq(sessions.length(), 1)
  assert_eq(active, 0)
  assert_eq(sessions[0].title, "新会话")
  // 加载后应立刻写回一份可解析的干净快照（下次启动不再走损坏恢复）
  let repaired = @mooncoder.js_read_file(path)
  let (back, _) = session_test_parse(repaired)
  assert_eq(back.length(), 1)
  // 原损坏文件被隔离备份
  assert_true(@mooncoder.js_path_exists(path + ".corrupt"))
  session_test_cleanup_files(path)

  // 2) 几千层嵌套的 JSON：递归解析器若直接吃下去会栈溢出
  let deep = session_test_repeat('[', 5000) + session_test_repeat(']', 5000)
  @mooncoder.js_write_file(path, deep)
  let (s2, a2) = desktop_load_sessions()
  assert_eq(s2.length(), 1)
  assert_eq(a2, 0)
  session_test_cleanup_files(path)

  // 3) 非 JSON 文本
  @mooncoder.js_write_file(path, "not json at all \u0000\u0001")
  let (s3, a3) = desktop_load_sessions()
  assert_eq(s3.length(), 1)
  assert_eq(a3, 0)
  session_test_cleanup_files(path)
  session_test_restore_path(prev)
}

///|
test "损坏字段修复：重复 id / 自环与互环 parent / 越界数值 / 重复 mid" {
  let bad = "{\"schema_version\":2,\"active\":999999999,\"sessions\":[" +
    "{\"title\":\"根\",\"id\":10,\"parent\":11,\"compressed_upto\":99," +
    "\"msgs\":[{\"mid\":7,\"role\":\"user\",\"text\":\"a\"},{\"mid\":7,\"role\":\"ai\",\"text\":\"b\"}]}," +
    "{\"title\":\"环\",\"id\":11,\"parent\":10,\"msgs\":[]}," +
    "{\"title\":\"自环\",\"id\":12,\"parent\":12,\"msgs\":[]}," +
    "{\"title\":\"重复id\",\"id\":10,\"parent\":10,\"msgs\":[]}," +
    "{\"title\":\"非法id\",\"id\":-5,\"parent\":-3,\"compressed_upto\":-9,\"msgs\":[]}," +
    "{\"title\":\"超大id\",\"id\":1e300,\"parent\":1e300,\"msgs\":[]}" +
    "]}"
  let (sessions, _active) = session_test_parse(bad)
  assert_eq(sessions.length(), 6)
  // id 全部为正且唯一
  let ids : Map[Int, Bool] = Map([])
  for s in sessions {
    assert_true(s.id > 0 && s.id <= MAX_SESSION_ID)
    assert_true(!desktop_map_has_int(ids, s.id))
    ids.set(s.id, true)
  }
  // parent 要么 0，要么指向存在且不同的会话，且沿父链一定能走到 0
  for s in sessions {
    if s.parent != 0 {
      assert_true(s.parent != s.id)
      assert_true(desktop_map_has_int(ids, s.parent))
    }
    let mut cur = s.parent
    let mut hops = 0
    while cur != 0 && hops <= sessions.length() + 1 {
      match desktop_session_by_id(sessions, cur) {
        Some(p) => cur = p.parent
        None => break
      }
      hops += 1
    }
    assert_eq(cur, 0)
  }
  // compressed_upto 不为负 + 会话内 mid 唯一
  for s in sessions {
    assert_true(s.compressed_upto >= 0 && s.compressed_upto <= MAX_SESSION_ID)
    let mids : Map[Int, Bool] = Map([])
    for m in s.msgs {
      assert_true(m.mid > 0)
      assert_true(!desktop_map_has_int(mids, m.mid))
      mids.set(m.mid, true)
    }
  }
  // 新发号不能与任何已修复 id 冲突
  let fresh = desktop_session_new("新", 0, "", "")
  assert_true(!desktop_map_has_int(ids, fresh.id))
}

///|
test "损坏快照 + 合法 .tmp 可从 .tmp 恢复" {
  let path = "mooncoder-test-tmp-recover.json"
  let prev = session_test_use_path(path)
  let s = desktop_session_new("tmp 里的会话", 0, "", "")
  s.msgs.push(desktop_msg("user", "恢复我"))
  @mooncoder.js_write_file_atomic(path + ".tmp", desktop_serialize_sessions([s], 0))
  @mooncoder.js_write_file(path, "{broken")
  let (sessions, active) = desktop_load_sessions()
  session_test_restore_path(prev)
  assert_eq(active, 0)
  assert_eq(sessions.length(), 1)
  assert_eq(sessions[0].title, "tmp 里的会话")
  assert_eq(sessions[0].msgs.length(), 1)
  session_test_cleanup_files(path)
}
