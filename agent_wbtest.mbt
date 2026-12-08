test "looks_like_small_talk matches greetings and thanks" {
  for s in [
    "你好", " 你好！", "您好。", "嗨", "哈喽~", "早上好", "在吗？", "晚安",
    "Hello", "hi!", "hey", "谢谢", "谢谢你", "多谢", "thanks", "thank you",
    "OK", "好的", "收到", "再见", "拜拜", "bye", "你是谁", "介绍一下你自己",
  ] {
    assert_true(looks_like_small_talk(s))
  }
}

test "looks_like_small_talk rejects real requests" {
  for s in [
    "",
    "你好，请帮我修复登录 bug",
    "帮我看看 crawler 目录",
    "写一个排序函数",
    "hello world 这个怎么改",
    "为什么程序会崩溃？请定位根因",
    "帮我把这个文件重命名一下",
  ] {
    assert_true(!looks_like_small_talk(s))
  }
}

test "needs_tool_work routes simple questions away from tools" {
  for s in [
    "你好", "1+1等于几", "1/2等于几", "什么是闭包", "什么是纯函数",
    "解释一下什么是递归", "解释一下这段代码", "如何理解递归",
    "今天北京天气怎么样", "你是谁", "谢谢",
  ] {
    assert_true(!needs_tool_work(s))
  }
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

test "needs_tool_work flags operational requests" {
  for s in [
    "帮我修复登录 bug",
    "帮我改代码",
    "读取 config.json",
    "修改 main.mbt 的标题",
    "运行测试",
    "这个项目是做什么的",
    "看看 crawler 目录",
    "帮我把这个文件重命名一下",
    "这段代码为什么报错",
    "How do I fix the build error?",
  ] {
    assert_true(needs_tool_work(s))
  }
}

