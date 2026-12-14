// Weaver OA client: e-mobile HTTP login (RSA-encrypted credentials) plus the
// XMPP-over-WebSocket bridge used for chat (SASL SCRAM-SHA-1 + bind/session).
// Mirrors the reference Python client, including its limitation that sending
// files is not supported.

pub struct WeaverClient {
  config : WeaverConfig
  mut conn : @websocket.Conn?
  mut access_token : String
  mut base_user_id : String
  /// 实际用于过滤的发送者身份：`config.user_id`，留空则取登录返回的 base_user_id
  /// （在切换账号之前确定，与参考实现的取值时机一致）。
  mut filter_user : String
  mut msg_token : String
  mut sysid : String
  mut cookie : String
  mut authenticated : Bool
  mut status : ClientStatus
}

pub fn WeaverClient::new(config : WeaverConfig) -> WeaverClient {
  {
    config,
    conn: None,
    access_token: "",
    base_user_id: "",
    filter_user: "",
    msg_token: "",
    sysid: "",
    cookie: "",
    authenticated: false,
    status: ClientStatus::Stopped,
  }
}

pub fn WeaverClient::status(self : WeaverClient) -> ClientStatus {
  self.status
}

fn weaver_api(client : WeaverClient) -> String {
  trim_trailing_slash(client.config.api_url)
}

fn weaver_own_jid(client : WeaverClient) -> String {
  client.base_user_id + "|a@weaver/pc"
}

fn weaver_headers(
  client : WeaverClient,
  with_auth : Bool,
) -> Map[@http.CaseInsensitiveString, String] {
  let m : Map[@http.CaseInsensitiveString, String] = Map([])
  m.set(
    @http.CaseInsensitiveString("User-Agent"),
    "Mozilla/5.0 (Windows NT 10.0; WOW64)",
  )
  m.set(
    @http.CaseInsensitiveString("Accept"),
    "application/json, text/plain, */*",
  )
  m.set(
    @http.CaseInsensitiveString("Content-Type"),
    "application/json; charset=utf-8",
  )
  if client.cookie != "" {
    m.set(@http.CaseInsensitiveString("Cookie"), client.cookie)
  }
  if with_auth && client.access_token != "" {
    m.set(@http.CaseInsensitiveString("emaccesstk"), client.access_token)
    m.set(@http.CaseInsensitiveString("access_token"), client.access_token)
  }
  m
}

fn cookie_value(set_cookie : String, name : String) -> String {
  let needle = name + "="
  guard set_cookie.find(needle) is Some(i) else { return "" }
  let rest = set_cookie[i + needle.length():]
  let value = match rest.find(";") {
    Some(end) => rest[:end].to_owned()
    None => rest.to_owned()
  }
  value.trim().to_owned()
}

fn json_value_string(v : @json.Json, key : String) -> String {
  match json_field(v, key) {
    Some(@json.String(s)) => s
    Some(@json.Number(n, ..)) => n.to_int().to_string()
    _ => ""
  }
}

fn json_resp_code(v : @json.Json) -> Int {
  match json_field(v, "errcode") {
    Some(@json.Number(n, ..)) => n.to_int()
    _ => -1
  }
}

/// Run the login flow until `msg_token` is available. Idempotent.
async fn WeaverClient::ensure_login(self : WeaverClient) -> Unit raise {
  if self.access_token != "" && self.msg_token != "" {
    return
  }
  let api = weaver_api(self)
  if api == "" {
    raise Failure::Failure("泛微 OA 未配置 api_url")
  }
  // 1. emobilecluster cookie
  let (status, headers, _body) = http_get_full(
    api + "/emp/passport/getsetting",
    weaver_headers(self, false),
  ) catch {
    e => raise Failure::Failure("泛微 getsetting 失败: \{e}")
  }
  if status != 200 {
    raise Failure::Failure("泛微 getsetting HTTP \{status}")
  }
  match headers.get(@http.CaseInsensitiveString("set-cookie")) {
    Some(cookie) => {
      let cluster = cookie_value(cookie, "emobilecluster")
      if cluster != "" {
        self.cookie = "emobilecluster=" + cluster
      }
    }
    None => ()
  }
  // 2. RSA public key
  let login_uuid = scram_nonce()
  let (status2, _h2, body2) = http_get_full(
    api + "/emp/passport/securitysetting/get?loginUUID=" + login_uuid,
    weaver_headers(self, false),
  ) catch {
    e => raise Failure::Failure("泛微获取公钥失败: \{e}")
  }
  if status2 != 200 {
    raise Failure::Failure("泛微获取公钥 HTTP \{status2}")
  }
  let key_resp = match parse_json(body2) {
    Some(v) => v
    None => raise Failure::Failure("泛微公钥响应不是 JSON")
  }
  let public_key = json_str_field(key_resp, "publicKey")
  if public_key == "" {
    raise Failure::Failure("泛微公钥为空")
  }
  // 3. login
  let enc_password = rsa_encrypt(public_key, self.config.password) catch {
    e => raise Failure::Failure("泛微密码加密失败: \{e}")
  }
  let enc_loginid = rsa_encrypt(public_key, self.config.username) catch {
    e => raise Failure::Failure("泛微账号加密失败: \{e}")
  }
  let login_body = "{\"username\":" +
    json_escape(self.config.username) +
    ",\"password\":" +
    json_escape(enc_password) +
    ",\"key\":" +
    json_escape(login_uuid) +
    ",\"loginid\":" +
    json_escape(enc_loginid) +
    ",\"client_version\":\"7.2.8\"" +
    ",\"os_version\":\"win32_ia32 Windows_NT 10.0.19045\"" +
    ",\"user_agent\":\"Mozilla/5.0 (Windows NT 10.0; WOW64) E-Mobile/7.2.8\"" +
    ",\"login_type\":1,\"lang_type\":\"zh\",\"client_type\":1" +
    ",\"loginUUID\":" +
    json_escape(login_uuid) +
    "}"
  let (status3, _h3, body3) = http_post_full(
    api + "/emp/passport/login",
    weaver_headers(self, false),
    login_body,
  ) catch {
    e => raise Failure::Failure("泛微登录请求失败: \{e}")
  }
  if status3 != 200 {
    raise Failure::Failure("泛微登录 HTTP \{status3}")
  }
  let login_resp = match parse_json(body3) {
    Some(v) => v
    None => raise Failure::Failure("泛微登录响应不是 JSON")
  }
  if json_resp_code(login_resp) != 0 {
    raise Failure::Failure(
      "泛微登录失败: " + json_str_field(login_resp, "errmsg"),
    )
  }
  self.access_token = json_value_string(login_resp, "access_token")
  self.base_user_id = json_value_string(login_resp, "base_user_id")
  if self.access_token == "" || self.base_user_id == "" {
    raise Failure::Failure("泛微登录响应缺少 access_token/base_user_id")
  }
  // 过滤身份在切换账号之前确定（参考实现的 from_user_id 也是这个时机取的）
  self.filter_user = weaver_filter_uid(
    self.config.user_id,
    self.base_user_id,
  )
  // 4. init data (msg_token / sysid)
  self.fetch_init(api)
  // 5. optional account switch (参考实现里的 account_id)
  if self.config.account_id != "" {
    self.switch_account(api, self.config.account_id)
    self.fetch_init(api)
  }
}

async fn WeaverClient::fetch_init(self : WeaverClient, api : String) -> Unit raise {
  let url = api +
    "/emp/api/passport/getinit?getTime=" +
    @async.now().to_string() +
    "&client_type=1"
  let (status, _h, body) = http_get_full(url, weaver_headers(self, true)) catch {
    e => raise Failure::Failure("泛微 getinit 失败: \{e}")
  }
  if status != 200 {
    raise Failure::Failure("泛微 getinit HTTP \{status}")
  }
  let init = match parse_json(body) {
    Some(v) => v
    None => raise Failure::Failure("泛微 getinit 响应不是 JSON")
  }
  if json_resp_code(init) != 0 {
    raise Failure::Failure(
      "泛微 getinit 失败: " + json_str_field(init, "errmsg"),
    )
  }
  self.msg_token = match json_path(init, ["msg_info", "msg_token"]) {
    Some(@json.String(s)) => s
    _ => ""
  }
  if self.msg_token == "" {
    raise Failure::Failure("泛微 getinit 缺少 msg_token")
  }
  self.sysid = match json_path(init, ["sys_info"]) {
    Some(@json.Array(items)) =>
      if items.length() > 0 {
        json_value_string(items[0], "sysid")
      } else {
        ""
      }
    _ => ""
  }
}

async fn WeaverClient::switch_account(
  self : WeaverClient,
  api : String,
  account_id : String,
) -> Unit raise {
  let body = "{\"sysid\":" +
    json_escape(self.sysid) +
    ",\"account_id\":" +
    json_escape(account_id) +
    ",\"em_client_type\":1}"
  let (status, _h, resp_body) = http_post_full(
    api + "/emp/api/integrate/client/account/switch",
    weaver_headers(self, true),
    body,
  ) catch {
    e => raise Failure::Failure("泛微切换账号失败: \{e}")
  }
  if status != 200 {
    raise Failure::Failure("泛微切换账号 HTTP \{status}")
  }
  let resp = match parse_json(resp_body) {
    Some(v) => v
    None => raise Failure::Failure("泛微切换账号响应不是 JSON")
  }
  if json_resp_code(resp) != 0 {
    raise Failure::Failure(
      "泛微切换账号失败: " + json_str_field(resp, "errmsg"),
    )
  }
  let token = json_value_string(resp, "access_token")
  if token != "" {
    self.access_token = token
  }
  let uid = json_value_string(resp, "base_user_id")
  if uid != "" {
    self.base_user_id = uid
  }
}

// ---------------------------------------------------------------------------
// XMPP helpers
// ---------------------------------------------------------------------------

async fn weaver_recv_text(conn : @websocket.Conn) -> String raise {
  let msg = conn.recv()
  match msg.kind {
    @websocket.Text => msg.text.read_all()
    @websocket.Binary => @utf8.decode_lossy(msg.read_all())
  }
}

/// 读取 WebSocket 帧直到出现目标 stanza。
///
/// 泛微的 XMPP 服务端不会保证「一次 recv = 一个 stanza」：发送 `<open>` 后
/// 通常先回一帧 `<open .../>`，下一帧才是 `<stream:features>`；SASL 阶段也可
/// 能夹着其它帧。只读一帧就把结果当 features/challenge 会让认证必然失败，
/// 所以这里按帧循环，直到命中目标或收到 `<failure>`。
async fn weaver_recv_until(
  conn : @websocket.Conn,
  needles : Array[String],
  what : String,
) -> String raise {
  let mut last = ""
  for _i = 0; _i < 20; _i = _i + 1 {
    let text = weaver_recv_text(conn)
    last = text
    for n in needles {
      if text.contains(n) {
        return text
      }
    }
    if text.contains("<failure") {
      raise Failure::Failure("泛微 \{what} 失败: " + text)
    }
  }
  raise Failure::Failure("泛微 \{what} 未收到响应: " + last)
}

async fn weaver_sasl(client : WeaverClient, conn : @websocket.Conn) -> Unit raise {
  // 先等真正的 stream features（可能先收到一帧 <open> 响应）。
  let _features = weaver_recv_until(conn, ["stream:features"], "stream features")
  let scram = ScramClient::new(
    client.base_user_id + "|a",
    client.msg_token,
    scram_nonce(),
  )
  let first_b64 = @base64.encode(@utf8.encode(scram.client_first()))
  conn.send_text(
    "<auth mechanism=\"SCRAM-SHA-1\" xmlns=\"urn:ietf:params:xml:ns:xmpp-sasl\">" +
    first_b64 +
    "</auth>",
  )
  let challenge = weaver_recv_until(conn, ["<challenge"], "SASL challenge")
  let challenge_b64 = xml_element_text(challenge, "challenge")
  if challenge_b64 == "" {
    raise Failure::Failure("泛微 SASL 未收到 challenge: " + challenge)
  }
  let server_first = @utf8.decode(@base64.decode(challenge_b64)) catch {
    e => raise Failure::Failure("泛微 challenge 解码失败: \{e}")
  }
  let final_msg = scram.client_final(server_first)
  conn.send_text(
    "<response xmlns=\"urn:ietf:params:xml:ns:xmpp-sasl\">" +
    @base64.encode(@utf8.encode(final_msg)) +
    "</response>",
  )
  let success = weaver_recv_until(conn, ["<success"], "SASL 认证")
  if !success.contains("<success") {
    raise Failure::Failure("泛微 SASL 认证失败: " + success)
  }
}

async fn weaver_bind_and_session(
  _client : WeaverClient,
  conn : @websocket.Conn,
) -> Unit raise {
  conn.send_text(
    "<iq type=\"set\" id=\"bind_1\" xmlns=\"jabber:client\"><bind xmlns=\"urn:ietf:params:xml:ns:xmpp-bind\"><resource>pc</resource></bind></iq>",
  )
  let bind_resp = weaver_recv_until(conn, ["<jid", "type=\"result\""], "资源绑定")
  if xml_element_text(bind_resp, "jid") == "" &&
    !bind_resp.contains("type=\"result\"") {
    raise Failure::Failure("泛微资源绑定失败: " + bind_resp)
  }
  conn.send_text(
    "<iq type=\"set\" id=\"session_1\" xmlns=\"jabber:client\"><session xmlns=\"urn:ietf:params:xml:ns:xmpp-session\"/></iq>",
  )
  let session_resp = weaver_recv_until(
    conn,
    ["type=\"result\"", "<session"],
    "会话建立",
  )
  if !session_resp.contains("type=\"result\"") &&
    !session_resp.contains("<session") {
    raise Failure::Failure("泛微会话建立失败: " + session_resp)
  }
  conn.send_text(
    "<presence id=\"" +
    scram_nonce() +
    ":sendPresence\" xmlns=\"jabber:client\"><device>pc</device><priority>127</priority></presence>",
  )
}

/// 生效的发送者过滤身份：配置了 `user_id` 用它，否则回落到登录账号
/// `base_user_id`（对齐参考实现 `if not self.from_user_id: from_user_id = base_user_id`）。
pub fn weaver_filter_uid(config_uid : String, base_uid : String) -> String {
  if config_uid != "" {
    config_uid
  } else {
    base_uid
  }
}

/// 发送者过滤，对齐参考实现 `weaveroa.py` 的 `_handle_message`，并补上
/// 切换账号后的本人身份：
/// - 接受 `user_id` 本人移动端的消息（`<uid>|a@weaver/mobile`）；
/// - 配置了 `account_id` 且与 `user_id` 不同时，放宽到 `user_id` 任意资源
///   （`<uid>|a@weaver*`），对应切换账号后从别的端发上来的情况；
/// - 切换后的账号 `<account_id>|a@weaver*` 同样是本人（同一自然人可能在
///   手机端也切到了该账号），一并接受；
/// - `user_id` / `account_id` 都为空时一律不收。
pub fn weaver_sender_allowed(
  from : String,
  user_id : String,
  account_id : String,
) -> Bool {
  if user_id == "" && account_id == "" {
    return false
  }
  if user_id != "" {
    if from == user_id + "|a@weaver/mobile" {
      return true
    }
    if account_id != "" && user_id != account_id &&
      from.has_prefix(user_id + "|a@weaver") {
      return true
    }
  }
  if account_id != "" {
    if from == account_id + "|a@weaver/mobile" {
      return true
    }
    if from.has_prefix(account_id + "|a@weaver") {
      return true
    }
  }
  false
}

/// Parse an incoming stanza. Returns `None` for non-chat traffic.
pub fn weaver_parse_message(
  stanza : String,
  own_jid : String,
) -> PlatformMessage? {
  if !stanza.contains("<message") {
    return None
  }
  let from = xml_attr(stanza, "from")
  let id = xml_attr(stanza, "id")
  let body = xml_element_text(stanza, "body")
  if body == "" || from == "" || from == own_jid {
    return None
  }
  let parsed = match parse_json(body) {
    Some(v) => v
    None => return None
  }
  if json_str_field(parsed, "objectName") != "RC:TxtMsg" {
    return None
  }
  let content = json_str_field(parsed, "content")
  if content.trim() == "" {
    return None
  }
  // 参考实现会丢掉内容恰好是 `<uid>|a` 的占位消息（会话建立时的回显）。
  let own_uid = match own_jid.find("|") {
    Some(i) => own_jid[:i].to_owned()
    None => ""
  }
  if own_uid != "" && content.trim() == own_uid + "|a" {
    return None
  }
  let msg = PlatformMessage::make("weaveroa", from, from, content, id)
  Some({ ..msg, reply_to: id, raw: stanza })
}

fn weaver_build_message_xml(
  client : WeaverClient,
  to_jid : String,
  text : String,
  reply_to : String,
) -> String {
  let msg_id = scram_nonce()
  let receiver_ids = match to_jid.find("|") {
    Some(i) => to_jid[:i].to_owned()
    None => to_jid
  }
  let send_time = @async.now()
  let extra = "{\"msg_id\":" +
    json_escape(msg_id) +
    ",\"bubblecolor\":\"\",\"receiverids\":" +
    json_escape(receiver_ids) +
    "}"
  let body_json = "{\"content\":" +
    json_escape(text) +
    ",\"extra\":" +
    json_escape(extra) +
    ",\"objectName\":\"RC:TxtMsg\",\"sendTime\":" +
    send_time.to_string() +
    "}"
  let xml = "<message xmlns=\"jabber:client\" id=\"" +
    xml_escape_attr(msg_id) +
    "\" to=\"" +
    xml_escape_attr(to_jid) +
    "\" type=\"chat\" from=\"" +
    xml_escape_attr(weaver_own_jid(client)) +
    "\"><body>" +
    xml_escape_text(body_json) +
    "</body>"
  if reply_to != "" {
    xml + "<thread>" + xml_escape_text(reply_to) + "</thread></message>"
  } else {
    xml + "</message>"
  }
}

/// Send a text message to a full JID (e.g. `1234|a@weaver/mobile`).
pub async fn WeaverClient::send_text(
  self : WeaverClient,
  conversation_id : String,
  text : String,
  reply_to~ : String = "",
) -> Bool {
  if !self.authenticated {
    return false
  }
  match self.conn {
    Some(conn) => {
      let xml = weaver_build_message_xml(self, conversation_id, text, reply_to)
      try {
        conn.send_text(xml)
        true
      } catch {
        _ => false
      }
    }
    None => false
  }
}

/// Weaver OA does not support sending files from this client.
pub fn WeaverClient::supports_file(self : WeaverClient) -> Bool {
  ignore(self)
  false
}

async fn weaver_heartbeat_loop(client : WeaverClient) -> Unit {
  while true {
    @async.sleep(30_000)
    match client.conn {
      Some(conn) => {
        if client.authenticated {
          try {
            conn.send_text(
              "<presence><from>" + weaver_own_jid(client) + "</from></presence>",
            )
            conn.send_text(
              "<iq type=\"get\" id=\"heartbeat_" +
              @async.now().to_string() +
              "\" to=\"weaver\" xmlns=\"jabber:client\"><ping xmlns=\"urn:xmpp:ping\"/></iq>",
            )
          } catch {
            // 发送失败交给主循环（recv 也会失败）重连，心跳本身不中断。
            _ => ()
          }
        }
      }
      None => ()
    }
  }
}

async fn weaver_recv_loop(
  client : WeaverClient,
  conn : @websocket.Conn,
  handler : async (PlatformMessage) -> Unit,
  tg : @async.TaskGroup,
) -> Unit {
  let own = weaver_own_jid(client)
  while true {
    let stanza = weaver_recv_text(conn)
    if stanza.contains("<close") {
      raise Failure::Failure("泛微连接被服务器关闭")
    }
    if stanza.contains("<iq") {
      let iq_id = xml_attr(stanza, "id")
      if iq_id != "" && xml_attr(stanza, "type") == "get" {
        try {
          conn.send_text(
            "<iq id=\"" +
            xml_escape_attr(iq_id) +
            "\" type=\"result\" xmlns=\"jabber:client\"/>",
          )
        } catch {
          _ => ()
        }
      }
      continue
    }
    match weaver_parse_message(stanza, own) {
      Some(msg) =>
        // 只收 filter_user（配置的 user_id，留空则为登录账号本人）发出的消息，
        // 与参考实现一致：不回所有人的消息。
        if weaver_sender_allowed(
          msg.sender_id,
          client.filter_user,
          client.config.account_id,
        ) {
          tg.spawn_bg(() => handler(msg), no_wait=true, allow_failure=true)
        }
      None => ()
    }
  }
}

async fn WeaverClient::listen_once(
  self : WeaverClient,
  handler : async (PlatformMessage) -> Unit,
) -> Unit raise {
  self.ensure_login()
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(
    @http.CaseInsensitiveString("Sec-WebSocket-Protocol"),
    "xmpp",
  )
  let conn = @websocket.Conn::connect(self.config.ws_url, headers=headers)
  conn.send_text(
    "<open to=\"weaver\" version=\"1.0\" xmlns=\"urn:ietf:params:xml:ns:xmpp-framing\"/>",
  )
  weaver_sasl(self, conn)
  weaver_bind_and_session(self, conn)
  self.conn = Some(conn)
  self.authenticated = true
  self.status = ClientStatus::Online
  @async.with_task_group(tg => {
    tg.spawn_bg(() => weaver_heartbeat_loop(self), allow_failure=true)
    weaver_recv_loop(self, conn, handler, tg)
  })
}

/// Run the Weaver OA connection forever with exponential backoff. Cancel the
/// surrounding task group to stop it.
pub async fn WeaverClient::listen(
  self : WeaverClient,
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
    self.authenticated = false
    self.conn = None
    // 断线后旧令牌可能已失效；强制下一次重连重新登录（审计 P2-5）。
    self.access_token = ""
    self.msg_token = ""
    match result {
      Ok(_) => backoff = 5
      // 把真实原因带到状态里：设置 → 集成 / `/integrations` 能看到具体失败点，
      // 而不是只有一句“连接中断，重试中”。
      Err(e) => self.status = ClientStatus::Failed("连接中断: \{e}")
    }
    @async.sleep(backoff * 1000)
    if backoff < 300 {
      backoff = backoff * 2
    }
  }
}
