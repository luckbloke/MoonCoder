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
