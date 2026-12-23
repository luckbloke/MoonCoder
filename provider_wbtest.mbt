// 白盒测试：SSE 解析、流式累积器与请求体 stream 标志。

///|
test "with_stream_flag appends stream true only when missing" {
  let plain = "{\"model\":\"m\",\"messages\":[]}"
  let flagged = with_stream_flag(plain)
  assert_true(flagged.has_suffix(",\"stream\":true}"))
  match parse_json_or(flagged) {
    @json.Object(map) =>
      match map.get("stream") {
        Some(@json.True) => ()
        _ => fail("stream flag missing after append")
      }
    _ => fail("flagged body must be valid JSON object")
  }
  // 尾随空白会先 trim；已有 stream 字段（即使是 false）不重复追加
  let spaced = with_stream_flag("{\"model\":\"m\"}  \n")
  assert_true(spaced.has_suffix(",\"stream\":true}"))
  let existing = with_stream_flag("{\"stream\":false,\"model\":\"m\"}")
  assert_eq(existing, "{\"stream\":false,\"model\":\"m\"}")
  // 非对象 / 空 body 原样返回
  assert_eq(with_stream_flag(""), "")
  assert_eq(with_stream_flag("[1,2]"), "[1,2]")
  assert_eq(with_stream_flag("{\"model\":"), "{\"model\":")
}

///|
test "encode_request emits valid stream flag" {
  let cfg = Config::make("k", "http://127.0.0.1:1/v1", "mock-model")
  let msgs : Array[Msg] = [Msg::User("hi")]
  let streamed = encode_request(
    cfg,
    msgs,
    tools=true,
    env_append=false,
    stream=true,
  )
  match parse_json_or(streamed) {
    @json.Object(map) => {
      match map.get("stream") {
        Some(@json.True) => ()
        _ => fail("stream=true missing in request body")
      }
      match map.get("tools") {
        Some(@json.Array(arr)) => assert_true(arr.length() > 0)
        _ => fail("tools array missing")
      }
      match map.get("messages") {
        Some(@json.Array(arr)) => assert_true(arr.length() >= 2)
        _ => fail("messages array missing")
      }
    }
    _ => fail("streamed request must be valid JSON")
  }
  let no_tools = encode_request(
    cfg,
    msgs,
    tools=false,
    env_append=false,
    stream=true,
  )
  match parse_json_or(no_tools) {
    @json.Object(map) => {
      assert_true(map.get("tools") is None)
      match map.get("stream") {
        Some(@json.True) => ()
        _ => fail("stream=true missing when tools=false")
      }
    }
    _ => fail("wrap-up request must be valid JSON")
  }
  let plain = encode_request(cfg, msgs, tools=false, env_append=false)
  match parse_json_or(plain) {
    @json.Object(map) =>
      match map.get("stream") {
        Some(_) => fail("stream flag should not be emitted by default")
        None => ()
      }
    _ => fail("plain request must be valid JSON")
  }
}

///|
test "bytes_to_text keeps text when UTF-8 is invalid" {
  let raw : Bytes = b"\xFF\xFEhello\xE4\xB8"
  let text = bytes_to_text(raw)
  assert_true(text.contains("hello"))
  assert_true(text.length() > 0)
  assert_eq(bytes_to_text(b"plain-utf8"), "plain-utf8")
}

///|
test "SseBuffer handles multiline data, CRLF, comments and flush" {
  // 多行 data 以 \n 连接，空行派发
  let sse = SseBuffer::new()
  assert_true(sse.feed_line("data: {\"a\":") is None)
  assert_true(sse.feed_line("data: 1}") is None)
  assert_true(sse.feed_line("event: message") is None)
  match sse.feed_line("") {
    Some(payload) => assert_eq(payload, "{\"a\":\n1}")
    None => fail("expected dispatched multiline payload")
  }
  // 无待派发数据时空行返回 None
  assert_true(sse.feed_line("") is None)
  // CRLF 行尾与注释心跳
  assert_true(sse.feed_line(": keep-alive") is None)
  assert_true(sse.feed_line("data: hi\r") is None)
  match sse.feed_line("\r") {
    Some(payload) => assert_eq(payload, "hi")
    None => fail("expected CRLF dispatched payload")
  }
  // 冒号后只去掉一个可选空格；数据内的冒号保留
  assert_true(sse.feed_line("data:  two") is None)
  match sse.feed_line("") {
    Some(payload) => assert_eq(payload, " two")
    None => fail("expected second space preserved")
  }
  assert_true(sse.feed_line("data: http://x") is None)
  match sse.feed_line("") {
    Some(payload) => assert_eq(payload, "http://x")
    None => fail("expected url payload")
  }
  // 末尾无空行：flush 派发残留缓冲
  assert_true(sse.feed_line("data: tail") is None)
  match sse.flush() {
    Some(payload) => assert_eq(payload, "tail")
    None => fail("expected flush to dispatch pending data")
  }
  assert_true(sse.flush() is None)
  // 无冒号字段（如裸文本）忽略
  assert_true(sse.feed_line("garbage line") is None)
  assert_true(sse.feed_line("") is None)
}

///|
fn sse_payload(line : String) -> String {
  "data: " + line
}

///|
test "StreamAccumulator merges parallel tool calls split across chunks" {
  let acc = StreamAccumulator::new()
  let deltas : Array[String] = []
  let reasonings : Array[String] = []
  let on_delta = fn(s : String) { deltas.push(s) }
  let on_reasoning = fn(s : String) { reasonings.push(s) }
  let chunks : Array[String] = [
    sse_payload(
      "{\"choices\":[{\"delta\":{\"reasoning_content\":\"think\",\"tool_calls\":[{\"index\":0,\"id\":\"call_a\",\"type\":\"function\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\"}}]}}]}",
    ),
    sse_payload(
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"id\":\"call_b\",\"type\":\"function\",\"function\":{\"name\":\"grep\",\"arguments\":\"{\\\"pattern\\\":\"}}]}}]}",
    ),
    sse_payload(
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"a.txt\\\"}\"}}]}}]}",
    ),
    sse_payload(
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"function\":{\"arguments\":\"\\\"x\\\"}\"}}]}}]}",
    ),
    sse_payload(
      "{\"choices\":[{\"delta\":{\"content\":\"hello \"}}]}",
    ),
    sse_payload(
      "{\"choices\":[{\"delta\":{\"content\":\"world\"},\"finish_reason\":\"tool_calls\"}]}",
    ),
  ]
  for c in chunks {
    let p = match c.find(":") {
      Some(i) => c[i + 1:].to_owned().trim().to_owned()
      None => c
    }
    acc.feed_payload(p, on_delta, on_reasoning)
  }
  assert_true(acc.done)
  assert_eq(acc.content.to_string(), "hello world")
  assert_eq(acc.tools.length(), 2)
  assert_eq(acc.tools[0].id, "call_a")
  assert_eq(acc.tools[0].name, "read_file")
  assert_eq(acc.tools[0].args.to_string(), "{\"path\":\"a.txt\"}")
  assert_eq(acc.tools[1].id, "call_b")
  assert_eq(acc.tools[1].name, "grep")
  assert_eq(acc.tools[1].args.to_string(), "{\"pattern\":\"x\"}")
  assert_eq(deltas.length(), 2)
  assert_eq(reasonings.length(), 1)
  // 合成响应：可被 agent_step 的解析逻辑正常消费
  let synth = acc.synth_response(false)
  assert_true(!synth.contains("stop_hit"))
  let parsed = parse_json_or(synth)
  let msg = first_choice_message(parsed)
  assert_eq(choice_string(msg, "content"), "hello world")
  let calls = choice_tool_calls(msg)
  assert_eq(calls.length(), 2)
  assert_eq(calls[0].id, "call_a")
  assert_eq(calls[0].name, "read_file")
  assert_eq(calls[0].arguments, "{\"path\":\"a.txt\"}")
  assert_eq(calls[1].id, "call_b")
  assert_eq(calls[1].name, "grep")
  assert_eq(calls[1].arguments, "{\"pattern\":\"x\"}")
  // stop_hit 标记
  let stopped = acc.synth_response(true)
  match parse_json_or(stopped) {
    @json.Object(map) =>
      match map.get("stop_hit") {
        Some(@json.True) => ()
        _ => fail("stop_hit=true missing")
      }
    _ => fail("stopped synth response must be valid JSON")
  }
}

///|
test "StreamAccumulator falls back to id merging without index" {
  let acc = StreamAccumulator::new()
  let noop = fn(_s : String) { () }
  let chunks : Array[String] = [
    "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"id\":\"call_1\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\"}}]}}]}",
    "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"id\":\"call_1\",\"function\":{\"arguments\":\"\\\"b\\\"\"}}]}}]}",
    // 无 id 且无 index 的续片：归并到上一个槽位
    "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"function\":{\"arguments\":\"}\"}}]}}]}",
    "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"id\":\"call_2\",\"function\":{\"name\":\"list_dir\",\"arguments\":\"{\\\"path\\\":\\\".\\\"}\"}}]}}]}",
  ]
  for c in chunks {
    acc.feed_payload(c, noop, noop)
  }
  assert_eq(acc.tools.length(), 2)
  assert_eq(acc.tools[0].id, "call_1")
  assert_eq(acc.tools[0].name, "read_file")
  assert_eq(acc.tools[0].args.to_string(), "{\"path\":\"b\"}")
  assert_eq(acc.tools[1].id, "call_2")
  assert_eq(acc.tools[1].name, "list_dir")
  assert_eq(acc.tools[1].args.to_string(), "{\"path\":\".\"}")
  // 缺 id 的合成工具调用生成占位 id
  let acc2 = StreamAccumulator::new()
  acc2.feed_payload(
    "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"function\":{\"name\":\"glob\",\"arguments\":\"{}\"}}]}}]}",
    noop,
    noop,
  )
  let calls = choice_tool_calls(first_choice_message(parse_json_or(acc2.synth_response(false))))
  assert_eq(calls.length(), 1)
  assert_eq(calls[0].id, "call_0")
  assert_eq(calls[0].name, "glob")
}

///|
test "StreamAccumulator ignores bad json and unquotes double-encoded ids" {
  let acc = StreamAccumulator::new()
  let deltas : Array[String] = []
  let on_delta = fn(s : String) { deltas.push(s) }
  let noop = fn(_s : String) { () }
  // 坏 JSON 片段不应影响后续正常 chunk
  acc.feed_payload("{not valid json", on_delta, noop)
  assert_eq(acc.content.to_string(), "")
  assert_eq(deltas.length(), 0)
  acc.feed_payload(
    "{\"choices\":[{\"delta\":{\"content\":\"ok\",\"tool_calls\":[{\"index\":0,\"id\":\"\\\"call_q\\\"\",\"function\":{\"name\":\"glob\",\"arguments\":\"{}\"}}]},\"finish_reason\":\"stop\"}]}",
    on_delta,
    noop,
  )
  assert_true(acc.done)
  assert_eq(acc.content.to_string(), "ok")
  assert_eq(deltas.length(), 1)
  assert_eq(acc.tools.length(), 1)
  assert_eq(acc.tools[0].id, "call_q")
  // finish_reason: null 不应置 done
  let acc2 = StreamAccumulator::new()
  acc2.feed_payload(
    "{\"choices\":[{\"delta\":{\"content\":\"x\"},\"finish_reason\":null}]}",
    noop,
    noop,
  )
  assert_true(!acc2.done)
  assert_eq(acc2.content.to_string(), "x")
}
