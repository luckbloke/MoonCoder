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
  // 严格 UTF-8 优先；非法字节用替换字符兜底，避免编码问题被伪装成“空响应”。
  try @utf8.decode(b.exact_view()) catch {
    _ => @utf8.decode_lossy(b.exact_view())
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

/// 防御性补 `"stream":true`：正常请求体已由 `encode_request(..., stream=true)`
/// 生成；仍兼容直接传入的旧 body（尾随空白/非对象 body 保持原样，已有 stream 字段不重复拼接）。
fn with_stream_flag(body : String) -> String {
  let t = body.trim().to_owned()
  if t == "" || !t.has_suffix("}") {
    return body
  }
  let mut is_obj = false
  let mut has_stream = false
  match parse_json_or(t) {
    @json.Object(map) => {
      is_obj = true
      match map.get("stream") {
        Some(_) => has_stream = true
        None => ()
      }
    }
    _ => ()
  }
  if !is_obj {
    return body
  }
  if has_stream {
    return t
  }
  let n = t.length()
  t[0:n - 1].to_owned() + ",\"stream\":true}"
}

/// SSE 行缓冲：按规范把 `data:` 字段累积到空行再派发，多条 data 用 `\n` 连接
/// （支持跨行 JSON）；注释行与 event/id/retry 等非 data 字段忽略。
priv struct SseBuffer {
  data : StringBuilder
  mut has_data : Bool
}

fn SseBuffer::new() -> SseBuffer {
  { data: StringBuilder(), has_data: false }
}

fn SseBuffer::dispatch(self : SseBuffer) -> String? {
  if !self.has_data {
    return None
  }
  let payload = self.data.to_string()
  self.data.reset()
  self.has_data = false
  Some(payload)
}

fn SseBuffer::feed_line(self : SseBuffer, raw : String) -> String? {
  let line = if raw.has_suffix("\r") {
    raw[0:raw.length() - 1].to_owned()
  } else {
    raw
  }
  if line == "" {
    return self.dispatch()
  }
  if line.has_prefix(":") {
    return None // SSE 注释/心跳
  }
  let colon = match line.find(":") {
    Some(i) => i
    None => return None
  }
  let field = line[0:colon].to_owned()
  if field != "data" {
    return None
  }
  let mut value = line[colon + 1:].to_owned()
  // 规范：冒号后仅去掉一个可选前导空格，其余空白属于数据本身。
  if value.has_prefix(" ") {
    value = value[1:].to_owned()
  }
  if self.has_data {
    self.data.write_char('\n')
  }
  self.data.write_string(value)
  self.has_data = true
  None
}

fn SseBuffer::flush(self : SseBuffer) -> String? {
  self.dispatch()
}

/// One accumulating tool-call slot from streamed deltas.
priv struct StreamToolCall {
  mut id : String
  mut name : String
  args : StringBuilder
  mut stream_started : Bool
  mut index : Int
}

fn find_tool_slot_by_index(tools : Array[StreamToolCall], idx : Int) -> Int? {
  for i, t in tools {
    if t.index == idx {
      return Some(i)
    }
  }
  None
}

fn find_tool_slot_by_id(tools : Array[StreamToolCall], id : String) -> Int? {
  if id == "" {
    return None
  }
  for i, t in tools {
    if t.id == id {
      return Some(i)
    }
  }
  None
}

/// 纯状态累积器：SSE 事件归并 + 响应合成，与网络读取解耦以便单测。
priv struct StreamAccumulator {
  content : StringBuilder
  tools : Array[StreamToolCall]
  mut done : Bool
  mut saw_content : Bool
  mut saw_reasoning : Bool
}

fn StreamAccumulator::new() -> StreamAccumulator {
  {
    content: StringBuilder(),
    tools: [],
    done: false,
    saw_content: false,
    saw_reasoning: false,
  }
}

fn StreamAccumulator::apply_tool_delta(
  self : StreamAccumulator,
  o : Map[String, @json.Json],
) -> Unit {
  let raw_id = strip_wrap_quotes(str_field(o, "id"))
  let idx_opt : Int? = match o.get("index") {
    Some(@json.Number(n, ..)) => Some(n.to_int())
    _ => None
  }
  let slot_idx : Int = match idx_opt {
    Some(idx) =>
      // 标准 OpenAI 流：同一工具调用的后续 chunk 只带 index（不再带 id）。
      match find_tool_slot_by_index(self.tools, idx) {
        Some(s) => s
        None =>
          // 兼容首个 chunk 缺 index、后续补 index 的网关：按 id 认领旧槽位。
          match find_tool_slot_by_id(self.tools, raw_id) {
            Some(s) => {
              if self.tools[s].index < 0 {
                self.tools[s].index = idx
              }
              s
            }
            None => {
              self.tools.push({
                id: raw_id,
                name: "",
                args: StringBuilder(),
                stream_started: false,
                index: idx,
              })
              self.tools.length() - 1
            }
          }
      }
    None => {
      // 无 index 的非标准流：按 id 归并；无 id 或上一个槽位尚无 id 时视为续片。
      match find_tool_slot_by_id(self.tools, raw_id) {
        Some(s) => s
        None => {
          let reuse_last = if self.tools.length() == 0 {
            false
          } else if raw_id == "" {
            true
          } else {
            self.tools[self.tools.length() - 1].id == ""
          }
          if reuse_last {
            self.tools.length() - 1
          } else {
            self.tools.push({
              id: raw_id,
              name: "",
              args: StringBuilder(),
              stream_started: false,
              index: -1,
            })
            self.tools.length() - 1
          }
        }
      }
    }
  }
  let slot = self.tools[slot_idx]
  if raw_id != "" {
    slot.id = raw_id
  }
  if !slot.stream_started {
    slot.stream_started = true
    log_debug("stream 工具调用开始 (slot \{slot_idx})")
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

fn StreamAccumulator::feed_payload(
  self : StreamAccumulator,
  payload : String,
  on_delta : (String) -> Unit,
  on_reasoning : (String) -> Unit,
) -> Unit {
  if payload.contains("tool_calls") || payload.contains("finish_reason") {
    log_debug("stream raw delta \{payload.length()} 字符")
  }
  if js_env_get("MOONCODER_DEBUG") == "2" {
    let pcut = if payload.length() > 300 { 300 } else { payload.length() }
    log_debug("SSE: " + payload[0:pcut].to_owned())
  }
  match parse_json_or(payload) {
    @json.Object(map) => {
      let choice : Map[String, @json.Json]? = match map.get("choices") {
        Some(@json.Array(arr)) if arr.length() > 0 =>
          match arr[0] {
            @json.Object(c) => Some(c)
            _ => None
          }
        _ => None
      }
      match choice {
        Some(c) => {
          match c.get("delta") {
            Some(@json.Object(d)) => {
              match d.get("reasoning_content") {
                Some(@json.String(s)) if s != "" => {
                  if !self.saw_reasoning {
                    self.saw_reasoning = true
                    log_debug("stream 首个 reasoning delta")
                  }
                  on_reasoning(s)
                }
                _ => ()
              }
              match d.get("content") {
                Some(@json.String(s)) if s != "" => {
                  if !self.saw_content {
                    self.saw_content = true
                    log_debug("stream 首个 content delta")
                  }
                  on_delta(s)
                  self.content.write_string(s)
                }
                _ => ()
              }
              match d.get("tool_calls") {
                Some(@json.Array(arr)) =>
                  for tc in arr {
                    match tc {
                      @json.Object(o) => self.apply_tool_delta(o)
                      _ => ()
                    }
                  }
                _ => ()
              }
            }
            _ => ()
          }
          // finish_reason 出现 → 模型本轮结束
          match c.get("finish_reason") {
            Some(@json.String(fr)) => {
              log_debug("stream finish_reason=\{fr}")
              self.done = true
            }
            _ => ()
          }
        }
        None => ()
      }
    }
    _ => {
      // 坏 JSON 片段：忽略并记日志，不让整个流崩溃或伪装成空响应。
      if payload.trim() != "" {
        log_debug("stream 忽略无效 JSON 片段 (\{payload.length()} 字符)")
      }
    }
  }
}

/// 合成非流式响应 JSON，供 agent_step / agent_step_async 复用。
fn StreamAccumulator::synth_response(
  self : StreamAccumulator,
  stop_hit : Bool,
) -> String {
  let buf = StringBuilder()
  buf.write_string("{\"choices\":[{\"message\":{\"content\":")
  buf.write_string(json_escape(self.content.to_string()))
  buf.write_string(",\"tool_calls\":")
  if self.tools.length() == 0 {
    buf.write_string("null")
  } else {
    buf.write_string("[")
    for i, t in self.tools {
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
  buf.to_string()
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
  let stream_body = with_stream_flag(body)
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
  log_debug("stream 请求体 \{stream_body.length()} 字符")
  let header = conn.end_request()
  log_append("stream 连接建立, HTTP \{header.code}")
  if header.code != 200 {
    let all = conn.text.read_all()
    log_append("stream 非200响应 \{all.length()} 字节")
    return "{\"error\":{\"message\":" +
      json_escape("HTTP \{header.code}: \{all}") +
      "}}"
  }
  let acc = StreamAccumulator::new()
  let sse = SseBuffer::new()
  let mut done = false
  let mut line_count = 0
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
          log_debug("stream 行 \{line_count}")
        }
        match sse.feed_line(l) {
          Some(payload) => {
            let p = payload.trim().to_owned()
            if p == "" {
              continue
            }
            if p == "[DONE]" {
              log_debug("stream 收到 [DONE]")
              done = true
            } else {
              acc.feed_payload(p, on_delta, on_reasoning)
              if acc.done {
                done = true
              }
            }
          }
          None => ()
        }
      }
      // stream closed by the server
      None => {
        log_debug("stream 服务器关闭连接, 共 \{line_count} 行")
        match sse.flush() {
          Some(payload) => {
            let p = payload.trim().to_owned()
            if p != "" && p != "[DONE]" {
              acc.feed_payload(p, on_delta, on_reasoning)
            }
          }
          None => ()
        }
        done = true
      }
    }
  }
  // 停止/超时打断时，缓冲里可能还有已读取但未以空行派发的事件，尽量保留。
  if (stop_hit || timed_out) && !acc.done {
    match sse.flush() {
      Some(payload) => {
        let p = payload.trim().to_owned()
        if p != "" && p != "[DONE]" {
          acc.feed_payload(p, on_delta, on_reasoning)
        }
      }
      None => ()
    }
  }
  if timed_out && acc.content.to_string() == "" && acc.tools.length() == 0 {
    // 60s 无数据且无任何内容：返回瞬时错误文本（重试链会识别 timeout）
    return "{\"error\":{\"message\":\"SSE timeout: 60 秒无数据，连接中断\"}}"
  }
  let synth = acc.synth_response(stop_hit)
  log_debug("stream 合成响应 \{synth.length()} 字符")
  synth
}
