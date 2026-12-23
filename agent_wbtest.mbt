test "system prompt delegates intent and computer_use decisions to the model" {
  assert_true(system_prompt.contains("自行判断用户意图"))
  assert_true(system_prompt.contains("system_environment"))
  assert_true(system_prompt.contains("已安装软件"))
  assert_true(system_prompt.contains("computer_use"))
  assert_true(system_prompt.contains("不要假设"))
}

test "builtin tools expose environment probe and computer_use tools" {
  let mut has_env = false
  let mut has_windows = false
  for t in builtin_tools() {
    if t.name == "system_environment" {
      has_env = true
      assert_true(t.description.contains("search_paths"))
    }
    if t.name == "computer_windows" {
      has_windows = true
    }
  }
  assert_true(has_env)
  assert_true(has_windows)
  // 环境探测是只读工具，不应被当作需要确认的桌面操作工具。
  assert_true(!is_computer_tool("system_environment"))
}

test "system_environment builds safe filter and capped extra search paths" {
  let script = system_environment_script(
    "7z'",
    ["D:\\Tools", "C:\\O'Brien", "E:\\x", "F:\\y", "G:\\ignored"],
  )
  assert_true(script.contains("$q='7z'''"))
  assert_true(script.contains("'D:\\Tools'"))
  assert_true(script.contains("'C:\\O''Brien'"))
  assert_true(!script.contains("G:\\ignored"))
}

test "encode_request sends unified prompt with tools for any input" {
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let msgs : Array[Msg] = [Msg::System(system_prompt), Msg::User("你好")]
  let body = encode_request(cfg, msgs, tools=true, env_append=false)
  assert_true(body.contains("system_environment"))
  assert_true(body.contains("computer_windows"))
  assert_true(body.contains("自行判断用户意图"))
}

test "response_problem flags unusable model responses" {
  let empty = try @json.parse("") catch {
    _ => @json.null
  }
  assert_true(match response_problem(empty, "") {
    Some(_) => true
    None => false
  })
  let no_choices = try @json.parse("{\"ok\":true}") catch {
    _ => @json.null
  }
  assert_true(match response_problem(no_choices, "{\"ok\":true}") {
    Some(_) => true
    None => false
  })
  let empty_choices = try @json.parse("{\"choices\":[]}") catch {
    _ => @json.null
  }
  assert_true(match response_problem(empty_choices, "{\"choices\":[]}") {
    Some(_) => true
    None => false
  })
  let garbage = try @json.parse("not json") catch {
    _ => @json.null
  }
  assert_true(match response_problem(garbage, "not json") {
    Some(_) => true
    None => false
  })
}

test "response_problem accepts a normal completion" {
  let body = "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"hi\"}}]}"
  let parsed = try @json.parse(body) catch {
    _ => @json.null
  }
  assert_true(match response_problem(parsed, body) {
    Some(_) => false
    None => true
  })
}

test "err_message reads provider error bodies with special characters" {
  let raw = "{\"error\":{\"code\":\"1211\",\"message\":\"Unknown Model \\\"x\\\"\"}}"
  let body = "{\"error\":{\"message\":" + json_escape("HTTP 400: " + raw) + "}}"
  let parsed = try @json.parse(body) catch {
    _ => @json.null
  }
  match err_message(parsed) {
    Some(m) => {
      assert_true(m.contains("HTTP 400"))
      assert_true(m.contains("Unknown Model"))
    }
    None => assert_true(false)
  }
}

test "is_tool_unsupported_error only matches tool capability errors" {
  assert_true(is_tool_unsupported_error("HTTP 400: tools are not supported"))
  assert_true(is_tool_unsupported_error("invalid parameter: function calling"))
  assert_true(is_tool_unsupported_error("unknown field tool_choice"))
  assert_true(!is_tool_unsupported_error("HTTP 401: invalid api key"))
  assert_true(!is_tool_unsupported_error("HTTP 400: model not found"))
  assert_true(!is_tool_unsupported_error("HTTP 500: internal error"))
}

// ---- 多轮上下文（history）----

fn test_field(j : @json.Json, key : String) -> String {
  match j {
    @json.Object(m) =>
      match m.get(key) {
        Some(@json.String(s)) => s
        _ => ""
      }
    _ => ""
  }
}

test "build_history_msgs keeps recent user/ai turns in order" {
  let entries : Array[(String, String)] = [
    ("sys", "系统提示不应进入历史"),
    ("user", "记住数字 42"),
    ("ai", "已记住数字 42。"),
    ("user", "我刚才说的数字是多少？"),
    ("ai", ""),
  ]
  let h = build_history_msgs(entries)
  assert_eq(h.length(), 3)
  match h[0] {
    Msg::User(t) => assert_eq(t, "记住数字 42")
    _ => assert_true(false)
  }
  match h[1] {
    Msg::Assistant(t) => assert_eq(t, "已记住数字 42。")
    _ => assert_true(false)
  }
  match h[2] {
    Msg::User(t) => assert_eq(t, "我刚才说的数字是多少？")
    _ => assert_true(false)
  }
}

test "build_history_msgs caps message count but keeps the newest" {
  let entries : Array[(String, String)] = []
  for i in 0..<30 {
    entries.push(("user", "u\{i}"))
  }
  let h = build_history_msgs(entries)
  assert_eq(h.length(), 20)
  match h[0] {
    Msg::User(t) => assert_eq(t, "u10")
    _ => assert_true(false)
  }
  match h[19] {
    Msg::User(t) => assert_eq(t, "u29")
    _ => assert_true(false)
  }
}

test "build_history_msgs caps total chars and truncates a huge turn" {
  let big = StringBuilder()
  for _i in 0..<5000 {
    big.write_string("xx")
  }
  let s = big.to_string()
  let h = build_history_msgs([("user", s), ("ai", s), ("user", s)])
  assert_eq(h.length(), 1)
  let one = build_history_msgs([("ai", s + s + s)])
  assert_eq(one.length(), 1)
  match one[0] {
    Msg::Assistant(t) => assert_true(t.contains("历史内容已截断"))
    _ => assert_true(false)
  }
}

test "encode_request carries prior turns for the tool path" {
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let msgs : Array[Msg] = [
    Msg::System("sys"),
    Msg::User("remember number 42"),
    Msg::Assistant("已记住数字 42。"),
    Msg::User("what number did I just say"),
  ]
  let body = encode_request(cfg, msgs, tools=false, env_append=false)
  let parsed = try @json.parse(body) catch {
    _ => @json.null
  }
  let arr = match parsed {
    @json.Object(m) =>
      match m.get("messages") {
        Some(@json.Array(a)) => a
        _ => []
      }
    _ => []
  }
  assert_eq(arr.length(), 4)
  assert_eq(test_field(arr[1], "content"), "remember number 42")
  assert_eq(test_field(arr[2], "role"), "assistant")
  assert_eq(test_field(arr[2], "content"), "已记住数字 42。")
  assert_eq(test_field(arr[3], "content"), "what number did I just say")
}

// ---- 上游账号池 502 失败分类 ----

test "瞬时错误：HTTP 502 / 上游账号池失败可重试" {
  let err =
    "API 错误: HTTP 502: {\"error\": {\"message\": \"上游账号池失败 / all accounts failed\", \"type\": \"upstream_error\", \"code\": 502}}"
  assert_true(is_transient_error(err))
  assert_true(is_upstream_pool_error(err))
  assert_true(collaboration_error_hint(err).contains("上游账号池"))
  // 确定性 400 仍不重试
  let bad = "API 错误: HTTP 400: invalid request"
  assert_false(is_transient_error(bad))
  assert_eq(collaboration_error_hint(bad), "")
}

///|
async test "agent_step_async still records a result when stopped before tool execution" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-agent-stop")
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let resp =
    "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"id\":\"c1\",\"type\":\"function\",\"function\":{\"name\":\"write_file\",\"arguments\":\"{\\\"path\\\":\\\"should-not-exist.txt\\\",\\\"content\\\":\\\"x\\\"}\"}}]}}]}"
  let working : Array[Msg] = []
  let results : Array[String] = []
  let step = agent_step_async(
    cfg,
    working,
    resp,
    on_tool=fn(_, _) { () },
    on_tool_result=fn(r) { results.push(r) },
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
    should_stop=fn() { true },
  )
  match step {
    Ok(_) => ()
    Err(e) => fail("unexpected step error: " + e)
  }
  assert_eq(results.length(), 1)
  assert_true(results[0].contains("已请求停止"))
  assert_true(!js_path_exists(test_path([base, "should-not-exist.txt"])))
  let mut tool_results = 0
  for m in working {
    match m {
      Msg::ToolResult(_, _, _) => tool_results += 1
      _ => ()
    }
  }
  assert_eq(tool_results, 1)
}

test "wrapup rejects pseudo tool call placeholders but accepts real reports" {
  let observed =
    "\n[我调用了工具 read_file（参数: {\"path\": \"src/strategy.py\"}）]\n[我调用了工具 read_file（参数: {\"path\": \"src/term.py\"}）]"
  assert_true(final_wrapup_problem(observed) != "")
  assert_eq(final_wrapup_problem(""), "内容为空")
  let narrative =
    "我调用了工具 read_file 检查配置，并发现 3 个问题：未限制工作区路径、错误处理缺失、测试覆盖不足。建议先修复路径校验，再补充回归测试。"
  assert_eq(final_wrapup_problem(narrative), "")
  let report =
    "审计完成：共检查 437 个 Python 文件，发现 2 个高危问题（路径越界、令牌校验缺失）和 3 个中危问题。已给出修复建议与验证步骤；未完成的依赖扫描可在下一轮继续。"
  assert_eq(final_wrapup_problem(report), "")
  match finalize_wrapup_content(observed, 24) {
    Ok(_) => fail("pseudo tool call output must not be accepted as success")
    Err(e) => {
      assert_true(e.contains("24"))
      assert_true(e.contains("无工具收尾无效"))
    }
  }
  match finalize_wrapup_content(report, 24) {
    Ok(s) => assert_eq(s, report)
    Err(e) => fail("valid report rejected: " + e)
  }
}

test "final wrapup prompt forbids pseudo tool calls and asks for conclusion" {
  let sys = tool_limit_final_system("BASE", 120)
  assert_true(sys.contains("禁止再调用任何工具"))
  assert_true(sys.contains("禁止在正文中输出"))
  assert_true(sys.contains("最终结果"))
  assert_true(wrapup_user_instruction.contains("不要再调用或假装调用任何工具"))
}

test "flatten_history_to_text no longer replays pseudo tool calls" {
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let msgs : Array[Msg] = [
    Msg::System("SYS"),
    Msg::User("检查目录"),
    Msg::AssistantTools(
      "我先看一下",
      [ToolCall::make("c1", "list_dir", "{\"path\":\".\"}")],
    ),
    Msg::ToolResult("c1", "list_dir", "a.py\nb.py"),
  ]
  let body = encode_request(
    cfg,
    flatten_history_to_text(msgs),
    system="SYS",
    tools=false,
    env_append=false,
  )
  assert_true(!body.contains("我调用了工具"))
  assert_true(body.contains("此前已执行工具：list_dir"))
  assert_true(body.contains("【工具返回数据：list_dir】"))
  assert_true(body.contains("a.py"))
}

test "compact_wrapup_messages keeps tool context and appends final instruction" {
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let msgs : Array[Msg] = [
    Msg::System("SYS"),
    Msg::User("检查目录"),
    Msg::AssistantTools(
      "我先看一下",
      [ToolCall::make("c1", "list_dir", "{\"path\":\".\"}")],
    ),
    Msg::ToolResult("c1", "list_dir", "重要结果-a.py"),
  ]
  let out = compact_wrapup_messages(msgs, 8000)
  assert_true(out.length() >= 2)
  match out[out.length() - 1] {
    Msg::User(s) => assert_true(s.contains("请立即基于以上全部信息"))
    _ => assert_true(false)
  }
  let body = encode_request(
    cfg,
    out,
    system="SYS",
    tools=false,
    env_append=false,
  )
  assert_true(body.contains("重要结果-a.py"))
}

///|
fn parallel_test_tool_call(id : String, name : String, args : String) -> String {
  "{\"id\":\"" +
  id +
  "\",\"type\":\"function\",\"function\":{\"name\":\"" +
  name +
  "\",\"arguments\":" +
  json_escape(args) +
  "}}"
}

///|
fn parallel_test_response(calls : Array[ToolCall]) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[",
  )
  for i, tc in calls {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string(parallel_test_tool_call(tc.id, tc.name, tc.arguments))
  }
  sb.write_string("]}}]}")
  sb.to_string()
}

///|
test "parallel read-only eligibility respects rules, plugins and allow-list" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-agent-parallel-elig")
  for name in ["read_file", "grep", "glob", "list_dir", "path_exists"] {
    assert_true(is_parallel_readonly_tool(name))
  }
  for name in [
    "write_file",
    "edit",
    "run_command",
    "run_script",
    "system_environment",
    "code_mode",
  ] {
    assert_true(!is_parallel_readonly_tool(name))
  }
  let read = ToolCall::make("c1", "read_file", "{\"path\":\"a.txt\"}")
  assert_true(tool_parallel_eligible(read, [], base, [], [], []))
  // 危险列表覆盖只读判定
  assert_true(!tool_parallel_eligible(read, ["read_file"], base, [], [], []))
  // 受限白名单未包含该工具
  assert_true(!tool_parallel_eligible(read, [], base, ["write_file"], [], []))
  assert_true(tool_parallel_eligible(read, [], base, ["read_file"], [], []))
  // 权限规则：ask / deny 退回串行，allow 可并行
  let ask = [PermissionRule::make("ask", "read_file", "*")]
  let deny_rules = [PermissionRule::make("deny", "read_file", "*")]
  let allow_rules = [PermissionRule::make("allow", "*", "*")]
  assert_true(!tool_parallel_eligible(read, [], base, [], ask, []))
  assert_true(!tool_parallel_eligible(read, [], base, [], deny_rules, []))
  assert_true(tool_parallel_eligible(read, [], base, [], allow_rules, []))
  // Policies 只收紧：ask / deny 不并行
  assert_true(!tool_parallel_eligible(read, [], base, [], [], ask))
  assert_true(!tool_parallel_eligible(read, [], base, [], [], deny_rules))
  // 插件同名遮蔽时退回串行
  set_plugin_tools([
    PluginToolDef::make(
      "read_file",
      "shadow",
      "{\"type\":\"object\",\"properties\":{}}",
      "",
      base,
    ),
  ])
  assert_true(!tool_parallel_eligible(read, [], base, [], [], []))
  set_plugin_tools([])
  // 写工具本身不可并行
  let write = ToolCall::make(
    "c2",
    "write_file",
    "{\"path\":\"b.txt\",\"content\":\"x\"}",
  )
  assert_true(!tool_parallel_eligible(write, [], base, [], [], []))
}

///|
test "collect_parallel_batch keeps contiguous runs and breaks on writes, duplicates and stop" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-agent-parallel-batch")
  let calls : Array[ToolCall] = [
    ToolCall::make("1", "read_file", "{\"path\":\"a.txt\"}"),
    ToolCall::make("2", "glob", "{\"pattern\":\"*.txt\"}"),
    ToolCall::make("3", "write_file", "{\"path\":\"b.txt\",\"content\":\"x\"}"),
    ToolCall::make("4", "list_dir", "{\"path\":\".\"}"),
    ToolCall::make("5", "read_file", "{\"path\":\"a.txt\"}"),
  ]
  let seen : Map[String, String] = Map([])
  let b0 = collect_parallel_batch(
    calls,
    0,
    seen,
    [],
    base,
    [],
    [],
    [],
    fn() { false },
  )
  assert_eq(b0.length(), 2)
  let b2 = collect_parallel_batch(
    calls,
    2,
    seen,
    [],
    base,
    [],
    [],
    [],
    fn() { false },
  )
  assert_eq(b2.length(), 0)
  let b3 = collect_parallel_batch(
    calls,
    3,
    seen,
    [],
    base,
    [],
    [],
    [],
    fn() { false },
  )
  // 下标 3 起是 list_dir + read_file，连续只读可成一批
  assert_eq(b3.length(), 2)
  // 批内重复签名截断
  let dup : Array[ToolCall] = [
    ToolCall::make("d1", "read_file", "{\"path\":\"a.txt\"}"),
    ToolCall::make("d2", "read_file", "{\"path\":\"a.txt\"}"),
  ]
  let bd = collect_parallel_batch(
    dup,
    0,
    seen,
    [],
    base,
    [],
    [],
    [],
    fn() { false },
  )
  assert_eq(bd.length(), 1)
  // 已执行过的签名不再入批
  seen.set("read_file\u0000{\"path\":\"a.txt\"}", "cached")
  let bs = collect_parallel_batch(
    calls,
    0,
    seen,
    [],
    base,
    [],
    [],
    [],
    fn() { false },
  )
  assert_eq(bs.length(), 0)
  ignore(seen.remove("read_file\u0000{\"path\":\"a.txt\"}"))
  // 停止请求时不收集
  let bstop = collect_parallel_batch(
    calls,
    0,
    seen,
    [],
    base,
    [],
    [],
    [],
    fn() { true },
  )
  assert_eq(bstop.length(), 0)
}

///|
async test "agent_step_async runs adjacent read-only tools in order and dedupes" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-agent-parallel-run")
  js_write_file(test_path([base, "a.txt"]), "AAA-content")
  js_write_file(test_path([base, "b.txt"]), "BBB-content")
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let calls : Array[ToolCall] = [
    ToolCall::make("c1", "read_file", "{\"path\":\"a.txt\"}"),
    ToolCall::make("c2", "glob", "{\"pattern\":\"*.txt\"}"),
    ToolCall::make("c3", "read_file", "{\"path\":\"a.txt\"}"),
    ToolCall::make("c4", "list_dir", "{\"path\":\".\"}"),
  ]
  let working : Array[Msg] = []
  let tool_events : Array[String] = []
  let results : Array[String] = []
  let confirm_calls = Ref(0)
  let step = agent_step_async(
    cfg,
    working,
    parallel_test_response(calls),
    on_tool=fn(name, args) { tool_events.push(name + ":" + args) },
    on_tool_result=fn(r) { results.push(r) },
    confirm=fn(_, _) {
      confirm_calls.val += 1
      true
    },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
    should_stop=fn() { false },
  )
  match step {
    Ok(_) => ()
    Err(e) => fail("unexpected step error: " + e)
  }
  assert_eq(confirm_calls.val, 0)
  // 重复调用不触发 on_tool（与原串行去重逻辑一致）
  assert_eq(tool_events.length(), 3)
  assert_true(tool_events[0].has_prefix("read_file:"))
  assert_true(tool_events[1].has_prefix("glob:"))
  assert_true(tool_events[2].has_prefix("list_dir:"))
  assert_eq(results.length(), 3)
  assert_true(results[0].contains("AAA-content"))
  assert_true(results[1].contains("a.txt"))
  assert_true(results[1].contains("b.txt"))
  assert_true(results[2].contains("a.txt"))
  let entries : Array[(String, String, String)] = []
  for m in working {
    match m {
      Msg::ToolResult(id, name, content) => entries.push((id, name, content))
      _ => ()
    }
  }
  assert_eq(entries.length(), 4)
  assert_eq(entries[0].0, "c1")
  assert_true(entries[0].2.contains("AAA-content"))
  assert_eq(entries[1].0, "c2")
  assert_true(entries[1].2.contains("b.txt"))
  assert_eq(entries[2].0, "c3")
  assert_true(entries[2].2.contains("重复调用"))
  assert_eq(entries[3].0, "c4")
  assert_true(entries[3].2.contains("a.txt"))
}

///|
async test "agent_step_async keeps write-before-read order across batches" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-agent-parallel-write")
  let p = test_path([base, "b.txt"])
  js_write_file(p, "OLD-value")
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  // 前后两次读参数不同（避免被同响应去重复用），验证写操作夹在两批读之间：
  // 先读到的必须是旧内容，写后读到的必须是新内容。
  let calls : Array[ToolCall] = [
    ToolCall::make("w1", "read_file", "{\"path\":\"b.txt\",\"limit\":5}"),
    ToolCall::make(
      "w2",
      "write_file",
      "{\"path\":\"b.txt\",\"content\":\"NEW-value\"}",
    ),
    ToolCall::make("w3", "read_file", "{\"path\":\"b.txt\"}"),
  ]
  let working : Array[Msg] = []
  let step = agent_step_async(
    cfg,
    working,
    parallel_test_response(calls),
    on_tool=fn(_, _) { () },
    on_tool_result=fn(_) { () },
    confirm=fn(_, _) { true },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
  )
  match step {
    Ok(_) => ()
    Err(e) => fail("unexpected step error: " + e)
  }
  let entries : Array[String] = []
  for m in working {
    match m {
      Msg::ToolResult(_, _, content) => entries.push(content)
      _ => ()
    }
  }
  assert_eq(entries.length(), 3)
  assert_true(entries[0].contains("OLD-value"))
  assert_true(entries[1].contains("OK"))
  assert_true(entries[2].contains("NEW-value"))
  assert_true(js_read_file(p).contains("NEW-value"))
}

///|
async test "agent_step_async serializes read-only tools when rule asks" {
  set_permission_rules([], [])
  let base = test_tmp_base("mooncoder-agent-parallel-ask")
  js_write_file(test_path([base, "a.txt"]), "A-ask")
  js_write_file(test_path([base, "b.txt"]), "B-ask")
  let cfg = Config::make("", "http://127.0.0.1:1/v1", "mock")
  let calls : Array[ToolCall] = [
    ToolCall::make("r1", "read_file", "{\"path\":\"a.txt\"}"),
    ToolCall::make("r2", "read_file", "{\"path\":\"b.txt\"}"),
  ]
  let ask_rules = [PermissionRule::make("ask", "read_file", "*")]
  let working : Array[Msg] = []
  let confirm_names : Array[String] = []
  let step = agent_step_async(
    cfg,
    working,
    parallel_test_response(calls),
    on_tool=fn(_, _) { () },
    on_tool_result=fn(_) { () },
    confirm=fn(name, _args) {
      confirm_names.push(name)
      true
    },
    dangerous=[],
    workdir=base,
    sandbox_paths=true,
    rules=ask_rules,
  )
  match step {
    Ok(_) => ()
    Err(e) => fail("unexpected step error: " + e)
  }
  assert_eq(confirm_names.length(), 2)
  assert_eq(confirm_names[0], "read_file")
  assert_eq(confirm_names[1], "read_file")
  let entries : Array[String] = []
  for m in working {
    match m {
      Msg::ToolResult(_, _, content) => entries.push(content)
      _ => ()
    }
  }
  assert_eq(entries.length(), 2)
  assert_true(entries[0].contains("A-ask"))
  assert_true(entries[1].contains("B-ask"))
  // 首调即 ask → 并行批次不收集任何调用
  let seen : Map[String, String] = Map([])
  let batch = collect_parallel_batch(
    calls,
    0,
    seen,
    [],
    base,
    [],
    ask_rules,
    [],
    fn() { false },
  )
  assert_eq(batch.length(), 0)
}
