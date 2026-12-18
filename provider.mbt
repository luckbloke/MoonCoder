// Provider protocol — native async HTTP via moonbitlang/core/async.
// Streaming (SSE) transport for the CLI; sync curl transport for the gpui loop.

pub fn auth_headers(api_key : String) -> Map[@http.CaseInsensitiveString, String] {
  let m : Map[@http.CaseInsensitiveString, String] = Map([])
  // 允许空 token（如 kilo 免费模型）：api_key 非空才加 Authorization 头，
  // 为空就不发该头（绝不发送空 Bearer）。
  if api_key != "" {
    m.set(@http.CaseInsensitiveString("Authorization"), "Bearer " + api_key)
  }
  m.set(@http.CaseInsensitiveString("Content-Type"), "application/json")
  m
}

fn bytes_to_text(b : Bytes) -> String {
  try @utf8.decode(b.exact_view()) catch {
    _ => ""
  }
}

/// Non-streaming native async HTTP POST. Network/TLS errors raise; non-200
/// responses are normalized into `{"error":{"message":...}}`.
pub async fn native_http_post(cfg : Config, body : String) -> String raise {
  // 显式 Content-Length：否则 async/http 会对未知长度请求体用
  // Transfer-Encoding: chunked，部分本地 OpenAI 兼容网关（如 loomy2api）
  // 不解析 chunked 请求体，会把 body 当成空并报 “messages 不能为空”。
  let headers = auth_headers(cfg.api_key)
  headers.set(
    @http.CaseInsensitiveString("Content-Length"),
    @utf8.encode(body).length().to_string(),
  )
  let (header, message_body) = @http.post_text(
    cfg.base_url + "/chat/completions",
    body,
    headers~,
  )
  let text = bytes_to_text(message_body.binary())
  if header.code != 200 {
    return "{\"error\":{\"message\":" +
      json_escape("HTTP \{header.code}: \{text}") +
      "}}"
  }
  text
}

/// 轻量 GET（用于 `GET {base_url}/models` 这类只读接口）。
/// 非 200 响应同样归一化为 `{"error":{"message":...}}`，调用方只需解析一种形状。
pub async fn native_http_get(cfg : Config, path : String) -> String raise {
  let headers = auth_headers(cfg.api_key)
  headers.set(@http.CaseInsensitiveString("Accept"), "application/json")
  let (header, message_body) = @http.get(cfg.base_url + path, headers~)
  let text = bytes_to_text(message_body.binary())
  if header.code != 200 {
    return "{\"error\":{\"message\":" +
      json_escape("HTTP \{header.code}: \{text}") +
      "}}"
  }
  text
}

/// Synchronous curl-based transport (used by the gpui desktop loop).
pub fn curl_post(cfg : Config, body : String) -> String {
  js_http_post(cfg.base_url + "/chat/completions", body, cfg.api_key)
}

// ---- streaming (SSE) ----

/// One accumulating tool-call slot from streamed deltas.
priv struct StreamToolCall {
  mut id : String
  mut name : String
  args : StringBuilder
  mut stream_started : Bool
}

/// POST with `"stream":true`, parse SSE deltas, invoke `on_delta` for each
/// content fragment, and return a synthesized non-stream response JSON
/// (`{"choices":[{"message":{"content":..,"tool_calls":[..]}}]}`) that
/// `agent_step` can consume unchanged.
pub async fn native_http_post_stream(
  cfg : Config,
  body : String,
  on_delta~ : (String) -> Unit,
  on_reasoning~ : (String) -> Unit = _ => (),
  should_stop~ : () -> Bool = fn() { false },
) -> String raise {
  let sse_debug = js_env_get("MOONCODER_DEBUG") == "2"
  let stream_body = if body.contains("\"messages\"") {
    // insert "stream":true before the closing brace
    let n = body.length()
    body[0:n - 1].to_owned() + ",\"stream\":true}"
  } else {
    body
  }
  // 显式 Content-Length 避免 chunked 请求体：loomy2api 等本地网关只按
  // Content-Length 读取 body，chunked 会被当成空体而报 “messages 不能为空”。
  let headers = auth_headers(cfg.api_key)
  headers.set(
    @http.CaseInsensitiveString("Content-Length"),
    @utf8.encode(stream_body).length().to_string(),
  )
  let conn = @http.post_stream(
    cfg.base_url + "/chat/completions",
    headers~,
  )
  conn.text.write_string(stream_body)
  log_append("stream 请求体 \{stream_body.length()} 字符")
  let header = conn.end_request()
  log_append("stream 连接建立, HTTP \{header.code}")
  if header.code != 200 {
    let all = conn.text.read_all()
    log_append("stream 非200响应 \{all.length()} 字节")
    return "{\"error\":{\"message\":" +
      json_escape("HTTP \{header.code}: \{all}") +
      "}}"
  }
  let content = StringBuilder()
  let tools : Array[StreamToolCall] = []
  let mut done = false
  let mut line_count = 0
  let mut saw_reasoning = false
  let mut saw_content = false
  let mut timed_out = false
  let mut idle_ms = 0
  let mut stop_hit = false
  while !done {
    if should_stop() {
      stop_hit = true
      log_append("stream 收到停止请求，保留已收内容")
      break
    }
    // hardening: 60s 无数据视为超时；但把大超时拆成 500ms 短超时轮询，
    // 停止请求（should_stop）可即时中断阻塞中的读（Bug A：点停止最长等 60s）
    let line = match @async.with_timeout_opt(500, async fn() {
      try conn.text.read_line() catch {
        _ => None // transport error → treated like server close below
      }
    }) {
      Some(l) => l
      None => {
        idle_ms = idle_ms + 500
        if idle_ms >= 60000 {
          timed_out = true
          log_append("stream read_line 超时(60s)，共 \{line_count} 行")
          break
        }
        continue // 继续轮询（未超 60s 累计空闲）
      }
    }
    idle_ms = 0 // 收到数据即重置空闲计时
    match line {
      Some(l) => {
        line_count = line_count + 1
        if line_count == 1 || line_count % 50 == 0 {
          log_append("stream 行 \{line_count}")
        }
        let l = l.trim().to_owned()
        if l == "" || l.has_prefix(":") {
          continue
        }
        let payload = if l.has_prefix("data:") {
l[5:].to_owned().trim().to_owned()
        } else {
          continue
        }
        if payload == "[DONE]" {
          log_append("stream 收到 [DONE]")
          break
        }
        if payload.contains("tool_calls") || payload.contains("finish_reason") {
          log_append("stream raw delta \{payload.length()} 字符")
        }
        // 诊断：MOONCODER_DEBUG=2 时才逐行记录 SSE 片段（高频写入，默认关闭）。
        if sse_debug {
          let pcut = if payload.length() > 300 { 300 } else { payload.length() }
          log_append("SSE: " + payload[0:pcut].to_owned())
        }
        let parsed = parse_json_or(payload)
        match parsed {
          @json.Object(map) => {
            // {"choices":[{"delta":{"content":..,"tool_calls":[..]},"finish_reason":..}]}
            let delta = match map.get("choices") {
              Some(@json.Array(arr)) if arr.length() > 0 =>
                match arr[0] {
                  @json.Object(c) =>
                    match c.get("delta") {
                      Some(@json.Object(d)) => Some(d)
                      _ => None
                    }
                  _ => None
                }
              _ => None
            }
            match delta {
              Some(d) => {
                match d.get("reasoning_content") {
                  Some(@json.String(s)) if s != "" => {
                    if !saw_reasoning {
                      saw_reasoning = true
                      log_append("stream 首个 reasoning delta")
                    }
                    on_reasoning(s)
                  }
                  _ => ()
                }
                match d.get("content") {
                  Some(@json.String(s)) if s != "" => {
                    if !saw_content {
                      saw_content = true
                      log_append("stream 首个 content delta")
                    }
                    on_delta(s)
                    content.write_string(s)
                  }
                  _ => ()
                }
                match d.get("tool_calls") {
                  Some(@json.Array(arr)) =>
                    for tc in arr {
                      match tc {
                        @json.Object(o) => {
                          let id = str_field(o, "id")
                          // GLM streams the id double-encoded (a JSON string
                          // containing quoted text); strip wrapping quotes.
                          let id = strip_wrap_quotes(id)
                          // a new id (or the first slot) starts a new tool call
                          if tools.length() == 0 || id != "" {
                            let last = if tools.length() > 0 {
                              Some(tools[tools.length() - 1])
                            } else {
                              None
                            }
                            let is_new = match last {
                              None => true
                              Some(slot) => id != "" && slot.name != "" && id != slot.id
                            }
                            if is_new {
                              tools.push({ id, name: "", args: StringBuilder(), stream_started: false })
                            }
                          }
                          let slot = tools[tools.length() - 1]
                          if id != "" {
                            slot.id = id
                          }
                          if !slot.stream_started {
                            slot.stream_started = true
                            log_append("stream 工具调用开始 (slot \{tools.length() - 1})")
                          }
                          match o.get("function") {
                            Some(@json.Object(f)) => {
                              let name = str_field(f, "name")
                              if name != "" {
                                slot.name = name
                              }
                              match f.get("arguments") {
                                Some(@json.String(a)) => slot.args.write_string(a)
                                _ => ()
                              }
                            }
                            _ => ()
                          }
                        }
                        _ => ()
                      }
                    }
                  _ => ()
                }
              }
              None => ()
            }
            // finish_reason present → the model turn is complete
            match map.get("choices") {
              Some(@json.Array(arr)) if arr.length() > 0 =>
                match arr[0] {
                  @json.Object(c) =>
                    match c.get("finish_reason") {
                      Some(@json.String(fr)) => {
                        log_append("stream finish_reason=\{fr}")
                        done = true
                      }
                      _ => ()
                    }
                  _ => ()
                }
              _ => ()
            }
          }
          _ => ()
        }
      }
      // stream closed by the server
      None => {
        log_append("stream 服务器关闭连接, 共 \{line_count} 行")
        done = true
      }
    }
  }
  if timed_out && content.to_string() == "" && tools.length() == 0 {
    // 60s 无数据且无任何内容：返回瞬时错误文本（重试链会识别 timeout）
    return "{\"error\":{\"message\":\"SSE timeout: 60 秒无数据，连接中断\"}}"
  }
  // synthesize a non-stream style response
  let buf = StringBuilder()
  buf.write_string("{\"choices\":[{\"message\":{\"content\":")
  buf.write_string(json_escape(content.to_string()))
  buf.write_string(",\"tool_calls\":")
  if tools.length() == 0 {
    buf.write_string("null")
  } else {
    buf.write_string("[")
    for i, t in tools {
      if i > 0 {
        buf.write_string(",")
      }
      buf.write_string(
        "{\"id\":" +
        json_escape(if t.id == "" { "call_\{i}" } else { t.id }) +
        ",\"type\":\"function\",\"function\":{\"name\":" +
        json_escape(t.name) +
        ",\"arguments\":" +
        json_escape(t.args.to_string()) +
        "}}",
      )
    }
    buf.write_string("]")
  }
  buf.write_string("}}") // message + choice 对象闭合
  buf.write_string("]") // choices 数组闭合
  if stop_hit {
    // 停止请求：外层对象标注已停止，保留已收内容（UI 追加 ⏹ 标注）
    buf.write_string(",\"stop_hit\":true")
  }
  buf.write_string("}") // 外层对象闭合
  let synth = buf.to_string()
  log_append("stream 合成响应 \{synth.length()} 字符")
  synth
}
