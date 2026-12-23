// 上下文 token 预算 / 工具结果封顶 / 超限错误恢复的单元测试。

///|
fn ctx_test_repeat(s : String, n : Int) -> String {
  let sb = StringBuilder()
  let mut i = 0
  while i < n {
    sb.write_string(s)
    i += 1
  }
  sb.to_string()
}

///|
test "estimate_tokens: ASCII 与中文都保守估算" {
  assert_eq(estimate_tokens(""), 0)
  // 8 个 ASCII ≈ 2 tokens
  assert_eq(estimate_tokens("abcdefgh"), 2)
  // 中文按 1 字符/token
  assert_eq(estimate_tokens("你好世界"), 4)
  assert_true(estimate_tokens("hello world this is a test") > 0)
}

///|
test "estimate_msg_tokens: 图片按固定视觉 token 估算而非 base64 长度" {
  let tiny = Msg::UserMultimodal("看图", [("image/png", "AAAA")])
  let big = Msg::UserMultimodal(
    "看图",
    [("image/png", ctx_test_repeat("A", 100000))],
  )
  assert_eq(estimate_msg_tokens(tiny), estimate_msg_tokens(big))
  assert_true(estimate_msg_tokens(tiny) >= 1200)
}

///|
test "cap_tool_result_for_context: 超长工具结果保留头尾并省略中间" {
  let huge = "HEAD-" + ctx_test_repeat("x", 80000) + "-TAIL"
  let capped = cap_tool_result_for_context(huge)
  assert_true(estimate_tokens(capped) <= 6000)
  assert_true(capped.has_prefix("HEAD-"))
  assert_true(capped.has_suffix("-TAIL"))
  assert_true(capped.contains("中间部分已省略"))
  // 小结果原样返回
  assert_eq(cap_tool_result_for_context("ok"), "ok")
}

///|
test "sanitize_tool_arguments: 空 / 非法 JSON 修正为中性空对象，合法参数原样保留" {
  assert_eq(sanitize_tool_arguments(""), "{}")
  assert_eq(sanitize_tool_arguments("   "), "{}")
  assert_eq(sanitize_tool_arguments("{\"path\":\".\"}"), "{\"path\":\".\"}")
  let broken = sanitize_tool_arguments("{\"path\":\"a")
  // 不能使用 _invalid_arguments 之类的自定义占位字段：模型会模仿它。
  assert_eq(broken, "{}")
  assert_true(!broken.contains("_invalid_arguments"))
  assert_true(!is_valid_json_object("{\"path\":\"a"))
  assert_true(is_valid_json_object("{\"path\":\".\"}"))
  assert_true(!is_valid_json_object(""))
  assert_true(!is_valid_json_object("[1,2]"))
  // 非法参数经编码后不再以截断 JSON 形式发给网关
  let encoded = encode_messages([
    Msg::AssistantTools("", [ToolCall::make("c1", "read_file", "")]),
  ])
  assert_true(encoded.contains("\"arguments\":\"{}\""))
}

///|
test "last_tool_round_failure_signature: 识别相同参数连续失败，成功时不触发" {
  let working : Array[Msg] = [
    Msg::User("写文件"),
    Msg::AssistantTools("", [ToolCall::make("c1", "write_file", "{}")]),
    Msg::ToolResult("c1", "write_file", "ERROR: 缺少参数 path/content"),
  ]
  let sig = last_tool_round_failure_signature(working)
  assert_true(sig.contains("write_file"))
  // 重复调用同一签名应稳定一致
  let working2 : Array[Msg] = [
    Msg::AssistantTools("", [ToolCall::make("c9", "write_file", "{}")]),
    Msg::ToolResult("c9", "write_file", "ERROR: 缺少参数 path/content"),
  ]
  assert_eq(sig, last_tool_round_failure_signature(working2))
  // 成功结果不触发
  let ok : Array[Msg] = [
    Msg::AssistantTools("", [
      ToolCall::make("c2", "write_file", "{\"path\":\"a\",\"content\":\"x\"}"),
    ]),
    Msg::ToolResult("c2", "write_file", "OK: 已写入 a"),
  ]
  assert_eq(last_tool_round_failure_signature(ok), "")
}

///|
test "is_context_length_error / parse_context_limit_from_error: 识别真实 400 文案" {
  let e = "API 错误: HTTP 400: {\"error\":{\"message\":\"litellm.ContextWindowExceededError: Hosted_vllmException - The input (340209 tokens) is longer than the model's context length (262144 tokens).\"}}"
  assert_true(is_context_length_error(e))
  assert_eq(parse_context_limit_from_error(e), 262144)
  assert_true(
    is_context_length_error("This model's maximum context length is 8192 tokens."),
  )
  assert_eq(
    parse_context_limit_from_error("This model's maximum context length is 8192 tokens."),
    8192,
  )
  assert_eq(
    parse_context_limit_from_error("prompt is too long: 213941 tokens > 200000 maximum"),
    200000,
  )
  // 非上下文错误不误判
  assert_true(!is_context_length_error("HTTP 401: invalid api key"))
  assert_true(!is_context_length_error("HTTP 400: tools are not supported"))
  assert_true(
    !is_context_length_error(
      "API 错误: HTTP 400: Input is a zero-length, empty document",
    ),
  )
}

///|
test "next_shrunk_message_budget: 解析并记住短上下文模型上限" {
  let cfg = Config::make("", "http://example.invalid", "test-short-ctx-model")
  let err = "HTTP 400: The input (40000 tokens) is longer than the model's context length (32768 tokens)."
  let next = next_shrunk_message_budget(cfg, "system", true, 60000, err)
  assert_eq(learned_context_limit("test-short-ctx-model"), 32768)
  assert_true(next < 60000)
  assert_true(next >= 1024)
  // 无法解析上限时按比例收紧
  let cfg2 = Config::make("", "http://example.invalid", "test-unknown-ctx-model")
  let next2 = next_shrunk_message_budget(cfg2, "system", true, 10000, "context length exceeded")
  assert_true(next2 < 10000)
  assert_true(next2 >= 1024)
}

///|
test "compact_messages_for_budget: 保留 system + 当前任务 + 最近工具轮，丢弃最旧历史" {
  let huge = "RESULT-" + ctx_test_repeat("z", 60000) + "-END"
  let messages : Array[Msg] = [
    Msg::System("SYS"),
    Msg::User("很旧的问题"),
    Msg::Assistant("很旧的回答"),
    Msg::User("当前任务：分析数据"),
    Msg::AssistantTools("", [ToolCall::make("c1", "read_file", "{\"path\":\"a\"}")]),
    Msg::ToolResult("c1", "read_file", huge),
    Msg::AssistantTools("", [ToolCall::make("c2", "run_command", "{\"command\":\"dir\"}")]),
    Msg::ToolResult("c2", "run_command", huge),
  ]
  let out = compact_messages_for_budget(messages, 4000)
  assert_true(estimate_messages_tokens(out) <= 4000)
  let first_ok = match out[0] {
    Msg::System(s) => s == "SYS"
    _ => false
  }
  assert_true(first_ok)
  // 最旧历史被丢弃，当前任务保留
  let mut has_old = false
  let mut has_task = false
  for m in out {
    match m {
      Msg::User(s) =>
        if s.contains("很旧的问题") {
          has_old = true
        } else if s.contains("当前任务") {
          has_task = true
        }
      _ => ()
    }
  }
  assert_true(!has_old)
  assert_true(has_task)
  // 最新工具轮保留且 assistant(tool_calls) 与 tool 结果配对完整
  let n = out.length()
  let pair_ok = match (out[n - 2], out[n - 1]) {
    (Msg::AssistantTools(_, _), Msg::ToolResult(id, name, _)) =>
      id == "c2" && name == "run_command"
    _ => false
  }
  assert_true(pair_ok)
  // 超大工具结果被截断而不是整组丢弃
  match out[n - 1] {
    Msg::ToolResult(_, _, c) => {
      assert_true(c.has_prefix("RESULT-"))
      assert_true(c.has_suffix("-END"))
      assert_true(c.contains("中间部分已省略"))
    }
    _ => abort("expected tool result")
  }
  // 未超预算时原样返回（副本）
  let small : Array[Msg] = [Msg::User("hi"), Msg::Assistant("hello")]
  let same = compact_messages_for_budget(small, 4000)
  assert_eq(estimate_messages_tokens(same), estimate_messages_tokens(small))
}

///|
test "compact_messages_for_budget: 历史过多时保留最近消息且不拆分工具配对" {
  let messages : Array[Msg] = [Msg::System("SYS")]
  let mut i = 0
  while i < 30 {
    messages.push(Msg::User("question " + i.to_string() + " " + ctx_test_repeat("a", 200)))
    messages.push(
      Msg::Assistant("answer " + i.to_string() + " " + ctx_test_repeat("b", 200)),
    )
    i += 1
  }
  messages.push(Msg::User("final task"))
  messages.push(
    Msg::AssistantTools("", [ToolCall::make("c1", "list_dir", "{\"path\":\".\"}")]),
  )
  messages.push(Msg::ToolResult("c1", "list_dir", "file1\nfile2"))
  let out = compact_messages_for_budget(messages, 2500)
  assert_true(estimate_messages_tokens(out) <= 2500)
  // 最后的当前任务与工具轮都在
  let mut has_final = false
  for m in out {
    match m {
      Msg::User(s) =>
        if s == "final task" {
          has_final = true
        }
      _ => ()
    }
  }
  assert_true(has_final)
  let last_ok = match out[out.length() - 1] {
    Msg::ToolResult(id, _, content) => id == "c1" && content == "file1\nfile2"
    _ => false
  }
  assert_true(last_ok)
  // 工具调用后必须紧跟 tool 结果，保持协议配对
  let mut i2 = 0
  while i2 < out.length() {
    match out[i2] {
      Msg::AssistantTools(_, _) => {
        let paired = i2 + 1 < out.length() &&
          (match out[i2 + 1] {
            Msg::ToolResult(_, _, _) => true
            _ => false
          })
        assert_true(paired)
      }
      _ => ()
    }
    i2 += 1
  }
}
