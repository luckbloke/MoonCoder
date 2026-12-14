// HTTP/MCP service: expose the agent's capability APIs over JSON-RPC 2.0
// (MCP-compatible tools surface) plus a plain /chat endpoint.
//
//   mooncoder --serve [port]
//
// JSON-RPC methods:
//   initialize  → protocol capabilities
//   tools/list  → builtin tools (name/description/inputSchema)
//   tools/call  → {name, arguments} → tool result text
//   chat        → {prompt} → full agent run (native async HTTP, tool loop)

const SERVICE_VERSION : String = "2024-11-05"

fn json_field(v : @json.Json, key : String) -> @json.Json? {
  match v {
    @json.Object(map) => map.get(key)
    _ => None
  }
}

fn json_str_field(v : @json.Json, key : String) -> String {
  match json_field(v, key) {
    Some(@json.String(s)) => s
    _ => ""
  }
}

fn json_rpc_result(id : @json.Json, result : @json.Json) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":\{id.stringify()},\"result\":\{result.stringify()}}"
}

fn json_rpc_error(id : @json.Json, code : Int, message : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":\{id.stringify()},\"error\":{\"code\":\{code},\"message\":\{json_escape(message)}}}"
}

// ---------------------------------------------------------------------------
// 服务鉴权（审计 P1-2）
//
// 本地 JSON-RPC 服务里的 tools/call 能执行命令、写文件。若不做鉴权，本机任意
// 进程都能驱动 agent 工具。这里要求除 GET /health 以外的请求携带 token：
//   Authorization: Bearer <token>   或   X-MoonCoder-Token: <token>
// token 来源优先级：MOONCODER_SERVICE_TOKEN 环境变量 → 随机生成（打印并写入
// 工作目录 .service_token，便于同机客户端读取）。
// ---------------------------------------------------------------------------

const SERVICE_TOKEN_FILE : String = ".service_token"

fn random_hex_chars(len : Int) -> String {
  let digits = "0123456789abcdef"
  let sb = StringBuilder()
  for _ in 0..<len {
    let i = @random.uint32(limit=16).reinterpret_as_int()
    sb.write_string(digits[i:i + 1].to_owned())
  }
  sb.to_string()
}

/// 取（必要时生成）本次运行的服务 token。
pub fn service_token_init() -> String {
  match env_get("MOONCODER_SERVICE_TOKEN") {
    Some(t) if t != "" => return t.to_lower()
    _ => ()
  }
  let t = random_hex_chars(32)
  js_write_file(SERVICE_TOKEN_FILE, t)
  println("service token: \{t}（已写入 \{SERVICE_TOKEN_FILE}；可用 MOONCODER_SERVICE_TOKEN 覆盖）")
  t
}

/// 头部鉴权：Authorization: Bearer <t> / X-MoonCoder-Token: <t>。
fn request_authorized(head : String, token : String) -> Bool {
  if token == "" {
    return false
  }
  let want = token.to_lower()
  for line in head.split("\r\n") {
    let lower = line.to_owned().to_string().to_lower()
    if lower.has_prefix("authorization:") {
      let mut v = lower[14:].to_owned().trim().to_owned()
      if v.has_prefix("bearer ") {
        v = v[7:].to_owned().trim().to_owned()
      }
      if v == want {
        return true
      }
    } else if lower.has_prefix("x-mooncoder-token:") {
      if lower[19:].to_owned().trim().to_owned() == want {
        return true
      }
    }
  }
  false
}

/// tools/list result payload.
fn tools_list_result() -> @json.Json {
  let arr : Array[@json.Json] = []
  for t in builtin_tools() {
    // parameters_schema is already a JSON object literal — splice it in
    let schema = try @json.parse(t.parameters_schema) catch {
      _ => @json.Json::empty_object()
    }
    let tool_map : Map[String, @json.Json] = Map([])
    tool_map.set("name", @json.Json::string(t.name))
    tool_map.set("description", @json.Json::string(t.description))
    tool_map.set("inputSchema", schema)
    arr.push(@json.Json::object(tool_map))
  }
  let outer : Map[String, @json.Json] = Map([])
  outer.set("tools", @json.Json::array(arr))
  @json.Json::object(outer)
}

/// tools/call handler: params {name, arguments(object)} → tool text.
fn tools_call(params : @json.Json) -> Result[@json.Json, String] {
  let name = json_str_field(params, "name")
  if name == "" {
    return Err("缺少 name 参数")
  }
  let arguments = match json_field(params, "arguments") {
    Some(obj) =>
      match obj {
        @json.Object(_) => obj.stringify()
        @json.String(s) => s
        _ => "{}"
      }
    None => "{}"
  }
  let result = execute_tool(ToolCall::make("mcp", name, arguments))
  let content_entry : Map[String, @json.Json] = Map([])
  content_entry.set("type", @json.Json::string("text"))
  content_entry.set("text", @json.Json::string(result))
  let content = @json.Json::array([@json.Json::object(content_entry)])
  let outer : Map[String, @json.Json] = Map([])
  outer.set("content", content)
  outer.set("isError", @json.Json::boolean(result.has_prefix("ERROR")))
  Ok(@json.Json::object(outer))
}

/// chat handler: params {prompt} → agent loop over native async HTTP.
async fn chat_handler(cfg : Config, params : @json.Json) -> Result[@json.Json, String] {
  let prompt = json_str_field(params, "prompt")
  if prompt == "" {
    return Err("缺少 prompt 参数")
  }
  match run_once_async(cfg, prompt) {
    Ok(reply) => {
      let outer : Map[String, @json.Json] = Map([])
      outer.set("reply", @json.Json::string(reply))
      Ok(@json.Json::object(outer))
    }
    Err(e) => Err(e)
  }
}

/// Handle one JSON-RPC request body; async because `chat` runs the agent.
async fn handle_json_rpc(cfg : Config, body : String) -> String {
  let parsed = parse_json_or(body)
  let id : @json.Json = match json_field(parsed, "id") {
    Some(v) => v
    None => @json.null
  }
  let rpc_method = json_str_field(parsed, "method")
  let params : @json.Json = match json_field(parsed, "params") {
    Some(p) => p
    None => @json.null
  }
  match rpc_method {
    "initialize" => {
      let result : Map[String, @json.Json] = Map([])
      result.set("protocolVersion", @json.Json::string(SERVICE_VERSION))
      let caps : Map[String, @json.Json] = Map([])
      caps.set("tools", @json.Json::object(Map([])))
      result.set("capabilities", @json.Json::object(caps))
      let info : Map[String, @json.Json] = Map([])
      info.set("name", @json.Json::string("mooncoder"))
      info.set("version", @json.Json::string(app_version))
      result.set("serverInfo", @json.Json::object(info))
      json_rpc_result(id, @json.Json::object(result))
    }
    "tools/list" => json_rpc_result(id, tools_list_result())
    "tools/call" =>
      match tools_call(params) {
        Ok(result) => json_rpc_result(id, result)
        Err(msg) => json_rpc_error(id, -32602, msg)
      }
    "chat" =>
      match chat_handler(cfg, params) {
        Ok(result) => json_rpc_result(id, result)
        Err(msg) => json_rpc_error(id, -32000, msg)
      }
    "" => json_rpc_error(id, -32600, "缺少 method")
    other => json_rpc_error(id, -32601, "未知 method: " + other)
  }
}

/// Minimal HTTP/1.1 handling on one accepted Tcp connection.
async fn handle_http_conn(
  cfg : Config,
  conn : @socket.Tcp,
  token : String,
) -> Unit {
  // read until end of headers（手动读入并限长，避免 peek_until 无上限缓冲）
  let head_acc : Array[Byte] = []
  let mut header_end = -1
  while header_end < 0 {
    let buf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
    let n = try conn.read_into(buf.mut_view()) catch {
      _ => return
    }
    if n <= 0 {
      return
    }
    for i in 0..<n {
      head_acc.push(buf[i])
    }
    if head_acc.length() > 64 * 1024 {
      let payload = @utf8.encode("{\"error\":\"请求头过大\"}")
      let _ = conn.write(
        @utf8.encode(
          "HTTP/1.1 431 Request Header Fields Too Large\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n",
        ).exact_view(),
      )
      let _ = conn.write(payload.exact_view())
      return
    }
    let len = head_acc.length()
    let mut j = 0
    while j + 3 < len {
      if head_acc[j] == b'\x0d' &&
        head_acc[j + 1] == b'\x0a' &&
        head_acc[j + 2] == b'\x0d' &&
        head_acc[j + 3] == b'\x0a' {
        header_end = j + 4
        j = len
      } else {
        j = j + 1
      }
    }
  }
  let head_bytes : FixedArray[Byte] = FixedArray::make(header_end, b'\x00')
  for i = 0; i < header_end; i = i + 1 {
    head_bytes[i] = head_acc[i]
  }
  let head = bytes_to_string(bytes_from_prefix(head_bytes, header_end))
  // 头部上限：恶意超长头直接拒绝，避免无界缓冲（审计 P1-8）。
  if head.length() > 64 * 1024 {
    let payload = @utf8.encode("{\"error\":\"请求头过大\"}")
    let _ = conn.write(
      @utf8.encode(
        "HTTP/1.1 431 Request Header Fields Too Large\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n",
      ).exact_view(),
    )
    let _ = conn.write(payload.exact_view())
    return
  }
  // content-length
  let mut content_length = 0
  for line in head.split("\r\n") {
    let lower = line.to_owned().to_string().to_lower()
    if lower.has_prefix("content-length:") {
      let v =lower[15:].to_owned().trim().to_owned()
      content_length = try @string.parse_int(v) catch {
        _ => 0
      }
    }
  }
  // 负值 / 超大值都拒绝，避免 FixedArray::make 异常或内存耗尽。
  if content_length < 0 {
    let payload = @utf8.encode("{\"error\":\"Content-Length 非法\"}")
    let _ = conn.write(
      @utf8.encode(
        "HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n",
      ).exact_view(),
    )
    let _ = conn.write(payload.exact_view())
    return
  }
  // 请求体上限：避免单连接按 Content-Length 申请超大数据导致内存耗尽。
  let max_body_bytes : Int = 8 * 1024 * 1024
  if content_length > max_body_bytes {
    let payload = @utf8.encode("{\"error\":\"请求体过大（上限 8MB）\"}")
    let _ = conn.write(
      @utf8.encode(
        "HTTP/1.1 413 Payload Too Large\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n",
      ).exact_view(),
    )
    let _ = conn.write(payload.exact_view())
    return
  }
  // 头部读取可能顺带读入 body 前缀，必须保留，不能丢。
  let body_prefix : Array[Byte] = []
  for i = header_end; i < head_acc.length(); i = i + 1 {
    body_prefix.push(head_acc[i])
  }
  let body = if content_length > 0 {
    let buf : FixedArray[Byte] = FixedArray::make(content_length, b'\x00')
    let pre = if body_prefix.length() < content_length {
      body_prefix.length()
    } else {
      content_length
    }
    for i = 0; i < pre; i = i + 1 {
      buf[i] = body_prefix[i]
    }
    let need = content_length - pre
    if need > 0 {
      // read_exactly 会在短读/对端提前关闭时抛错；不能把未读满的缓冲区当正文。
      let raw = try conn.read_exactly(need) catch {
        _ => {
          let payload = @utf8.encode("{\"error\":\"请求体读取不完整\"}")
          let _ = conn.write(
            @utf8.encode(
              "HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n",
            ).exact_view(),
          )
          let _ = conn.write(payload.exact_view())
          return
        }
      }
      for i = 0; i < need; i = i + 1 {
        buf[pre + i] = raw[i]
      }
    }
    bytes_to_string(bytes_from_prefix(buf, content_length))
  } else {
    ""
  }
  let mut path = "/"
  let mut first_line = true
  for line in head.split("\r\n") {
    if first_line {
      first_line = false
      let mut part = 0
      for piece in line.split(" ") {
        if part == 1 {
          path = piece.to_owned()
        }
        part += 1
      }
    }
  }
  if path != "/health" && !request_authorized(head, token) {
    let payload = @utf8.encode("{\"error\":\"未授权：缺少或错误的 service token（见启动输出 / .service_token）\"}")
    let _ = conn.write(
      @utf8.encode(
        "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n",
      ).exact_view(),
    )
    let _ = conn.write(payload.exact_view())
    return
  }
  let response_body = if path == "/health" {
    "{\"status\":\"ok\",\"name\":\"mooncoder\"}"
  } else if body == "" {
    "{\"error\":\"POST JSON-RPC 2.0 请求体（initialize / tools/list / tools/call / chat），或 GET /health\"}"
  } else {
    handle_json_rpc(cfg, body)
  }
  let payload = @utf8.encode(response_body)
  let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n"
  let resp_bytes = @utf8.encode(resp)
  let _ = conn.write(resp_bytes.exact_view())
  if payload.length() > 0 {
    let _ = conn.write(payload.exact_view())
  }
}

/// Run the HTTP/MCP service until the process exits.
/// Manual accept loop (TcpServer::run_forever does not dispatch on Windows).
pub async fn serve(cfg : Config, port : UInt16) -> Unit raise {
  let addr = @socket.Addr::resolve("127.0.0.1", port~)
  let server = @socket.TcpServer::TcpServer(addr, reuse_addr=true)
  println("mooncoder service 监听 http://127.0.0.1:\{port} （JSON-RPC: initialize / tools/list / tools/call / chat；GET /health）")
  // Prime the event loop: the first inbound connection's read event can be
  // missed by the IOCP watcher; a self-connection forces the initial wake.
  let prime = @socket.Tcp::connect(addr)
  let _ = prime.write(b"GET /health HTTP/1.1\r\n\r\n".exact_view())
  let _ = prime.read_all()
  prime.close()
  let token = service_token_init()
  let _ = handle_http_conn(cfg, server.accept(), token)
  @async.with_task_group(async fn(tg) {
    tg.spawn_loop(
      async fn() {
        let conn = server.accept()
        handle_http_conn(cfg, conn, token)
      },
      allow_failure=true,
      retry=@async.RetryMethod::Immediate,
    )
    let mut i = 0
    while i < 1000000 {
      @async.sleep(1000)
      i += 1
    }
  })
}
