// Feishu / Lark client: long-connection (WebSocket) event intake plus OpenAPI
// message/file sending. Protocol follows the official Go/Python SDKs:
//   1. POST {domain}/callback/ws/endpoint  {AppID, AppSecret}
//   2. connect WSS with the returned URL
//   3. exchange protobuf `pbbp2.Frame` messages, answer pings, ack data frames
//   4. deliver `im.message.receive_v1` events, send replies via OpenAPI

pub struct FeishuClient {
  config : FeishuConfig
  mut token : String
  mut token_expire_ms : Int64
  mut status : ClientStatus
}

pub fn FeishuClient::new(config : FeishuConfig) -> FeishuClient {
  { config, token: "", token_expire_ms: 0L, status: ClientStatus::Stopped }
}

pub fn FeishuClient::status(self : FeishuClient) -> ClientStatus {
  self.status
}

fn FeishuClient::feishu_domain(self : FeishuClient) -> String {
  let d = trim_trailing_slash(self.config.domain)
  if d == "" {
    "https://open.feishu.cn"
  } else {
    d
  }
}

///|
/// 飞书 OpenAPI 的错误信息：旧版放 `msg`，新版放
/// `error.localizedMessage.message`，两者都可能为空。空的时候退回错误码，
/// 否则界面上只剩一句“失败: 端点错误: ”，等于没说。
pub fn feishu_error_detail(resp : @json.Json, code : Int) -> String {
  let msg = json_str_field(resp, "msg")
  if msg != "" {
    return msg
  }
  let nested = match json_path(resp, ["error", "localizedMessage", "message"]) {
    Some(@json.String(s)) => s
    _ => ""
  }
  if nested != "" {
    return nested
  }
  // 常见凭证类错误码补一句人话，其余原样带码，方便对照开放平台文档。
  let hint = match code {
    1000040345 => "App ID / App Secret 不正确，或应用未启用长连接"
    10014 => "app secret 无效"
    10003 => "请求参数不合法（检查 App ID）"
    _ => ""
  }
  if hint != "" {
    "\{hint}（code=\{code}）"
  } else {
    "code=\{code}"
  }
}

// ---------------------------------------------------------------------------
// OpenAPI token + sending
// ---------------------------------------------------------------------------

async fn FeishuClient::ensure_token(self : FeishuClient) -> String raise {
  let now = @async.now()
  if self.token != "" && now < self.token_expire_ms - 60_000L {
    return self.token
  }
  let body = "{\"app_id\":" +
    json_escape(self.config.app_id) +
    ",\"app_secret\":" +
    json_escape(self.config.app_secret) +
    "}"
  let resp = http_post_json(
    self.feishu_domain() + "/open-apis/auth/v3/tenant_access_token/internal",
    json_headers(""),
    body,
  ) catch {
    e => raise Failure::Failure("飞书 token 请求失败: \{e}")
  }
  let code = match json_int_field(resp, "code") {
    Some(c) => c
    None => -1
  }
  if code != 0 {
    raise Failure::Failure(
      "飞书 token 获取失败: " + feishu_error_detail(resp, code),
    )
  }
  let token = json_str_field(resp, "tenant_access_token")
  if token == "" {
    raise Failure::Failure("飞书 token 为空")
  }
  let expire = match json_int_field(resp, "expire") {
    Some(s) => s
    None => 7200
  }
  self.token = token
  self.token_expire_ms = now + expire.to_int64() * 1000L
  token
}

/// Send one message object. `receive_id_type` is usually "chat_id".
async fn FeishuClient::send_message(
  self : FeishuClient,
  receive_id : String,
  receive_id_type : String,
  msg_type : String,
  content : String,
  reply_to : String,
) -> Bool {
  let token = self.ensure_token() catch {
    _ => return false
  }
  let body = if reply_to != "" {
    "{\"msg_type\":" +
    json_escape(msg_type) +
    ",\"content\":" +
    json_escape(content) +
    "}"
  } else {
    "{\"receive_id\":" +
    json_escape(receive_id) +
    ",\"msg_type\":" +
    json_escape(msg_type) +
    ",\"content\":" +
    json_escape(content) +
    "}"
  }
  let url = if reply_to != "" {
    self.feishu_domain() +
    "/open-apis/im/v1/messages/" +
    percent_encode(reply_to) +
    "/reply"
  } else {
    self.feishu_domain() +
    "/open-apis/im/v1/messages?receive_id_type=" +
    percent_encode(receive_id_type)
  }
  let resp = http_post_json(url, json_headers(token), body) catch {
    _ => return false
  }
  match json_int_field(resp, "code") {
    Some(0) => true
    _ => false
  }
}

/// Send a plain-text message to a chat (or reply to a message when
/// `reply_to` is provided).
pub async fn FeishuClient::send_text(
  self : FeishuClient,
  conversation_id : String,
  text : String,
  reply_to~ : String = "",
) -> Bool {
  let content = "{\"text\":" + json_escape(text) + "}"
  self.send_message(conversation_id, "chat_id", "text", content, reply_to)
}

/// Reply to a specific message id in a chat.
pub async fn FeishuClient::reply_text(
  self : FeishuClient,
  message_id : String,
  text : String,
) -> Bool {
  let content = "{\"text\":" + json_escape(text) + "}"
  // The reply endpoint ignores receive_id but the SDK still sends one.
  self.send_message("", "chat_id", "text", content, message_id)
}

/// Upload a file and send it as a file message.
pub async fn FeishuClient::send_file(
  self : FeishuClient,
  conversation_id : String,
  file_name : String,
  data : Bytes,
  text~ : String = "",
) -> Bool {
  if text != "" {
    let _ = self.send_text(conversation_id, text)
  }
  let file_key = self.upload_file(file_name, data) catch {
    _ => return false
  }
  let content = "{\"file_key\":" + json_escape(file_key) + "}"
  self.send_message(conversation_id, "chat_id", "file", content, "")
}

async fn FeishuClient::upload_file(
  self : FeishuClient,
  file_name : String,
  data : Bytes,
) -> String raise {
  let token = self.ensure_token()
  let boundary = "mooncoder" + hex_encode(@utf8.encode(@async.now().to_string()))
  let head = StringBuilder()
  head.write_string("--" + boundary + "\r\n")
  head.write_string(
    "Content-Disposition: form-data; name=\"file_type\"\r\n\r\nstream\r\n",
  )
  head.write_string("--" + boundary + "\r\n")
  head.write_string(
    "Content-Disposition: form-data; name=\"file_name\"\r\n\r\n" +
    file_name +
    "\r\n",
  )
  head.write_string("--" + boundary + "\r\n")
  head.write_string(
    "Content-Disposition: form-data; name=\"file\"; filename=\"" +
    file_name +
    "\"\r\n",
  )
  head.write_string("Content-Type: application/octet-stream\r\n\r\n")
  let tail = "\r\n--" + boundary + "--\r\n"
  let head_bytes = @utf8.encode(head.to_string())
  let tail_bytes = @utf8.encode(tail)
  let body = concat_bytes([head_bytes, data, tail_bytes])
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(
    @http.CaseInsensitiveString("Content-Type"),
    "multipart/form-data; boundary=" + boundary,
  )
  headers.set(
    @http.CaseInsensitiveString("Authorization"),
    "Bearer " + token,
  )
  // 必须按字节上传：文件内容多为二进制，转成 String 会破坏非 UTF-8 字节。
  let resp_text = http_post_binary(
    self.feishu_domain() + "/open-apis/im/v1/files",
    headers,
    body,
  ) catch {
    e => raise Failure::Failure("飞书文件上传失败: \{e}")
  }
  let resp = match parse_json(resp_text) {
    Some(v) => v
    None => raise Failure::Failure("飞书文件上传响应不是 JSON")
  }
  let code = match json_int_field(resp, "code") {
    Some(c) => c
    None => -1
  }
  if code != 0 {
    raise Failure::Failure(
      "飞书文件上传失败: " + feishu_error_detail(resp, code),
    )
  }
  match json_path(resp, ["data", "file_key"]) {
    Some(@json.String(key)) => key
    _ => raise Failure::Failure("飞书文件上传响应缺少 file_key")
  }
}

// ---------------------------------------------------------------------------
// Event parsing
// ---------------------------------------------------------------------------

/// Recursively collect `text` fields from a Feishu rich-text ("post") content.
fn feishu_collect_text(v : @json.Json, out : StringBuilder) -> Unit {
  match v {
    @json.Object(map) => {
      match map.get("text") {
        Some(@json.String(s)) => out.write_string(s)
        _ => ()
      }
      match map.get("content") {
        Some(child) => feishu_collect_text(child, out)
        None => ()
      }
    }
    @json.Array(items) =>
      for child in items {
        feishu_collect_text(child, out)
      }
    _ => ()
  }
}

/// 发送者白名单匹配：`*` 允许全部；空串拒绝全部；其余为逗号分隔的
/// open_id / chat_id 精确匹配。
fn feishu_sender_allowed(allowed : String, sender_id : String, chat_id : String) -> Bool {
  let spec = allowed.trim()
  if spec == "*" {
    return true
  }
  if spec == "" {
    return false
  }
  for raw in spec.split(",") {
    let item = raw.trim().to_owned()
    if item != "" && (item == sender_id || item == chat_id) {
      return true
    }
  }
  false
}

/// Parse a Feishu event payload into a `PlatformMessage`.
/// Returns `None` for non-message events, non-text content, bot senders and
/// senders outside `allowed_senders` (default `"*"` keeps parse-only tests
/// permissive; the live client always passes its configured allowlist).
pub fn feishu_parse_event(
  payload : String,
  allowed_senders~ : String = "*",
) -> PlatformMessage? {
  let json = match parse_json(payload) {
    Some(v) => v
    None => return None
  }
  let header = match json_field(json, "header") {
    Some(h) => h
    None => return None
  }
  let event_type = json_str_field(header, "event_type")
  if event_type != "im.message.receive_v1" {
    return None
  }
  let message = match json_path(json, ["event", "message"]) {
    Some(m) => m
    None => return None
  }
  let sender_type = match json_path(json, ["event", "sender", "sender_type"]) {
    Some(@json.String(s)) => s
    _ => ""
  }
  if sender_type == "app" {
    return None
  }
  let message_type = json_str_field(message, "message_type")
  let content_text = json_str_field(message, "content")
  let text = if message_type == "text" {
    match parse_json(content_text) {
      Some(content) => json_str_field(content, "text")
      None => ""
    }
  } else if message_type == "post" {
    let sb = StringBuilder()
    match parse_json(content_text) {
      Some(content) => {
        match json_field(content, "title") {
          Some(@json.String(t)) =>
            if t != "" {
              sb.write_string(t + "\n")
            }
          _ => ()
        }
        match json_field(content, "content") {
          Some(body) => feishu_collect_text(body, sb)
          None => ()
        }
      }
      None => ()
    }
    sb.to_string()
  } else {
    ""
  }
  if text.trim() == "" {
    return None
  }
  let message_id = json_str_field(message, "message_id")
  let chat_id = json_str_field(message, "chat_id")
  let sender_id = match json_path(json, [
    "event", "sender", "sender_id", "open_id",
  ]) {
    Some(@json.String(s)) => s
    _ => ""
  }
  if !feishu_sender_allowed(allowed_senders, sender_id, chat_id) {
    return None
  }
  let msg = PlatformMessage::make(
    "feishu",
    chat_id,
    sender_id,
    text,
    message_id,
  )
  let raw = "{}"
  Some({ ..msg, reply_to: message_id, raw })
}

// ---------------------------------------------------------------------------
// Long connection
// ---------------------------------------------------------------------------

priv struct FeishuEndpoint {
  url : String
  ping_interval_s : Int
}

async fn FeishuClient::fetch_endpoint(self : FeishuClient) -> FeishuEndpoint raise {
  let body = "{\"AppID\":" +
    json_escape(self.config.app_id) +
    ",\"AppSecret\":" +
    json_escape(self.config.app_secret) +
    "}"
  let resp = http_post_json(
    self.feishu_domain() + "/callback/ws/endpoint",
    json_headers(""),
    body,
  ) catch {
    e => raise Failure::Failure("飞书长连接端点请求失败: \{e}")
  }
  let code = match json_int_field(resp, "code") {
    Some(c) => c
    None => -1
  }
  if code != 0 {
    raise Failure::Failure(
      "飞书长连接端点错误: " + feishu_error_detail(resp, code),
    )
  }
  let url = match json_path(resp, ["data", "URL"]) {
    Some(@json.String(u)) if u != "" => u
    _ => raise Failure::Failure("飞书长连接端点缺少 URL")
  }
  let ping = match json_path(resp, ["data", "ClientConfig", "PingInterval"]) {
    Some(@json.Number(n, ..)) => n.to_int()
    _ => 120
  }
  {
    url,
    ping_interval_s: if ping > 0 { ping } else { 120 },
  }
}

async fn feishu_ping_loop(
  conn : @websocket.Conn,
  service : Int,
  interval_s : Int,
) -> Unit {
  while true {
    @async.sleep(interval_s * 1000)
    let frame = PbFrame::make(0UL, 0UL, service, 0)
    frame.set_header("type", "ping")
    let bytes = pb_encode_frame(frame)
    conn.send_binary(bytes)
  }
}

/// Handle one complete data frame payload: ack + dispatch.
fn feishu_handle_payload(
  conn : @websocket.Conn,
  frame : PbFrame,
  payload : Bytes,
  handler : async (PlatformMessage) -> Unit,
  tg : @async.TaskGroup,
  allowed_senders : String,
) -> Unit {
  let text = @utf8.decode_lossy(payload)
  // Ack immediately so the gateway does not redeliver.
  let ack = PbFrame::make(frame.seq_id, frame.log_id, frame.service, frame.frame_type)
  for h in frame.headers {
    ack.set_header(h.key, h.value)
  }
  ack.set_header("biz_rt", "0")
  ack.payload = b"{\"code\":200}"
  ack.payload_encoding = "json"
  let ack_bytes = pb_encode_frame(ack)
  tg.spawn_bg(() => conn.send_binary(ack_bytes), no_wait=true, allow_failure=true)
  match feishu_parse_event(text, allowed_senders~) {
    Some(msg) => tg.spawn_bg(() => handler(msg), no_wait=true, allow_failure=true)
    None => ()
  }
}

async fn feishu_recv_loop(
  conn : @websocket.Conn,
  handler : async (PlatformMessage) -> Unit,
  tg : @async.TaskGroup,
  allowed_senders : String,
) -> Unit {
  let parts : Map[String, Array[Bytes]] = Map([])
  // 事件去重：服务器可能重投同一 message_id；只保留最近 512 个。
  let seen : Map[String, Int] = Map([])
  let seen_order : Array[String] = []
  let mut shard_count = 0
  while true {
    let ws_msg = conn.recv()
    let data = match ws_msg.kind {
      @websocket.Binary => ws_msg.read_all()
      @websocket.Text => @utf8.encode(ws_msg.text.read_all())
    }
    let frame = pb_decode_frame(data)
    if frame.frame_type == 0 {
      // control frame: pong / handshake status; nothing to do
      continue
    }
    let header_type = frame.header("type")
    let sum = @string.parse_int(frame.header("sum")) catch {
      _ => 0
    }
    let seq = @string.parse_int(frame.header("seq")) catch {
      _ => 0
    }
    let message_id = frame.header("message_id")
    let mut payload = frame.payload
    if sum > 1 {
      // 分片上限：防止服务器/恶意帧用超大 sum 直接申请巨量内存。
      if sum > 64 {
        continue
      }
      let buf = match parts.get(message_id) {
        Some(existing) =>
          if existing.length() == sum {
            existing
          } else {
            let created : Array[Bytes] = Array::make(sum, b"")
            parts.set(message_id, created)
            created
          }
        None => {
          if shard_count >= 16 {
            parts.clear()
            shard_count = 0
          }
          shard_count += 1
          let created : Array[Bytes] = Array::make(sum, b"")
          parts.set(message_id, created)
          created
        }
      }
      if seq >= 0 && seq < buf.length() {
        buf[seq] = payload
      }
      let mut complete = true
      for piece in buf {
        if piece.length() == 0 {
          complete = false
        }
      }
      if !complete {
        continue
      }
      let joined : Array[Bytes] = []
      for piece in buf {
        joined.push(piece)
      }
      parts.remove(message_id)
      if shard_count > 0 {
        shard_count -= 1
      }
      payload = concat_bytes(joined)
    }
    if header_type == "event" {
      if message_id != "" {
        if seen.get(message_id) is Some(_) {
          continue
        }
        seen.set(message_id, 1)
        seen_order.push(message_id)
        if seen_order.length() > 512 {
          let old = seen_order.remove(0)
          seen.remove(old)
        }
      }
      feishu_handle_payload(
        conn,
        frame,
        payload,
        handler,
        tg,
        allowed_senders,
      )
    }
  }
}

async fn FeishuClient::listen_once(
  self : FeishuClient,
  handler : async (PlatformMessage) -> Unit,
) -> Unit raise {
  let endpoint = self.fetch_endpoint()
  let service = @string.parse_int(url_query_param(endpoint.url, "service_id")) catch {
    _ => 0
  }
  // 握手失败常见于：机器时间偏差 / 代理拦截 wss / 端点 URL 被截断。
  // 单独包一层，错误信息里能区分“拿端点”与“连端点”。
  let conn = try {
    @websocket.Conn::connect(endpoint.url)
  } catch {
    e => raise Failure::Failure("WebSocket 握手失败: \{e}")
  }
  self.status = ClientStatus::Online
  let ping = endpoint.ping_interval_s
  @async.with_task_group(tg => {
    tg.spawn_bg(() => feishu_ping_loop(conn, service, ping))
    feishu_recv_loop(conn, handler, tg, self.config.allowed_senders)
  })
}

/// Run the long connection forever, reconnecting with backoff. Intended to be
/// spawned as a background task; cancel the surrounding task group to stop it.
pub async fn FeishuClient::listen(
  self : FeishuClient,
  handler : async (PlatformMessage) -> Unit,
) -> Unit {
  let mut backoff = 5
  while true {
    self.status = ClientStatus::Connecting
    let result = try {
      self.listen_once(handler)
      Ok(())
    } catch {
      e => Err(e)
    }
    match result {
      Ok(_) => backoff = 5
      // 把真实原因带到状态里：设置 → 集成 / 日志能看到具体失败点
      // （端点请求 / WebSocket 握手 / 收帧），否则只有一句“连接中断”无从排查。
      Err(e) => self.status = ClientStatus::Failed("连接中断: \{e}")
    }
    @async.sleep(backoff * 1000)
    if backoff < 60 {
      backoff = backoff * 2
    }
  }
}
