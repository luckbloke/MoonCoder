// Sync Winsock HTTP/MCP service (--serve). core/async's IOCP accept does not
// dispatch on Windows (upstream limitation), so --serve uses raw winsock FFI.
// In service mode the main thread has nothing else to do — blocking is fine.
// JSON-RPC routing matches mcp_stdio.mbt; chat runs via the sync curl transport.

#borrow(data)
extern "C" fn wsa_startup(version : UInt16, data : FixedArray[Byte]) -> Int = "WSAStartup"

extern "C" fn c_ws_socket(af : Int, kind : Int, proto : Int) -> Int64 = "socket"

#borrow(addr)
extern "C" fn c_bind(s : Int64, addr : FixedArray[Byte], len : Int) -> Int = "bind"

extern "C" fn c_listen(s : Int64, backlog : Int) -> Int = "listen"

#borrow(addr, len)
extern "C" fn c_accept(s : Int64, addr : FixedArray[Byte], len : FixedArray[Byte]) -> Int64 = "accept"

#borrow(buf)
extern "C" fn c_recv(s : Int64, buf : FixedArray[Byte], len : Int, flags : Int) -> Int = "recv"

#borrow(buf)
extern "C" fn c_send(s : Int64, buf : FixedArray[Byte], len : Int, flags : Int) -> Int = "send"

extern "C" fn c_closesocket(s : Int64) -> Int = "closesocket"

/// Sync JSON-RPC routing (mirrors mcp_stdio.mbt's dispatcher).
fn handle_json_rpc_sync(cfg : Config, body : String) -> String {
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
    "chat" => {
      let prompt = json_str_field(params, "prompt")
      if prompt == "" {
        json_rpc_error(id, -32602, "缺少 prompt 参数")
      } else {
        match run_once_sync(cfg, prompt) {
          Ok(reply) => {
            let outer : Map[String, @json.Json] = Map([])
            outer.set("reply", @json.Json::string(reply))
            json_rpc_result(id, @json.Json::object(outer))
          }
          Err(e) => json_rpc_error(id, -32000, e)
        }
      }
    }
    "" => json_rpc_error(id, -32600, "缺少 method")
    other => json_rpc_error(id, -32601, "未知 method: " + other)
  }
}

/// Send the whole buffer over the socket, retrying partial sends.
fn ws_send_all(s : Int64, data : Bytes) -> Unit {
  let buf = data.to_fixedarray()
  let mut off = 0
  while off < buf.length() {
    let rem = buf.length() - off
    let chunk : FixedArray[Byte] = FixedArray::make(rem, b'\x00')
    for i = 0; i < rem; i = i + 1 {
      chunk[i] = buf[off + i]
    }
    let n = c_send(s, chunk, rem, 0)
    if n <= 0 {
      break
    }
    off += n
  }
}

///|
const WS_MAX_HEADER_BYTES : Int = 64 * 1024
const WS_MAX_BODY_BYTES : Int = 8 * 1024 * 1024

/// Handle one connection: read headers + body, route, respond.
fn ws_handle_conn(cfg : Config, conn : Int64, token : String) -> Unit {
  let acc : Array[Byte] = []
  // read headers
  let mut header_end = -1
  while header_end < 0 {
    let buf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
    let n = c_recv(conn, buf, 4096, 0)
    if n <= 0 {
      let _ = c_closesocket(conn)
      return
    }
    for i in 0..<n {
      acc.push(buf[i])
    }
    if acc.length() > WS_MAX_HEADER_BYTES {
      let _ = c_closesocket(conn)
      return
    }
    // search for \r\n\r\n
    let len = acc.length()
    let mut j = 0
    while j + 3 < len {
      if acc[j] == b'\x0d' &&
        acc[j + 1] == b'\x0a' &&
        acc[j + 2] == b'\x0d' &&
        acc[j + 3] == b'\x0a' {
        header_end = j + 4
        j = len
      } else {
        j += 1
      }
    }
  }
  let head_bytes = bytes_from_array_prefix(acc, header_end)
  let head = bytes_to_string(head_bytes)
  // content-length
  let mut content_length = 0
  for line in head.split("\r\n") {
    let lower = line.to_owned().to_string().to_lower()
    if lower.has_prefix("content-length:") {
      content_length = try @string.parse_int(lower[15:].to_owned().trim().to_owned()) catch {
        _ => 0
      }
    }
  }
  if content_length < 0 || content_length > WS_MAX_BODY_BYTES {
    let _ = c_closesocket(conn)
    return
  }
  // read body
  while acc.length() < header_end + content_length {
    let buf : FixedArray[Byte] = FixedArray::make(4096, b'\x00')
    let n = c_recv(conn, buf, 4096, 0)
    if n <= 0 {
      let _ = c_closesocket(conn)
      return
    }
    for i in 0..<n {
      acc.push(buf[i])
    }
  }
  let body_bytes : FixedArray[Byte] = FixedArray::make(content_length, b'\x00')
  for i in 0..<content_length {
    body_bytes[i] = acc[header_end + i]
  }
  let body = bytes_to_string(bytes_from_prefix(body_bytes, content_length))
  // path
  let head_lines = head.split("\r\n")
  let mut path = "/"
  let mut first = true
  for line in head_lines {
    if first {
      first = false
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
    let resp = "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n"
    ws_send_all(conn, @utf8.encode(resp))
    ws_send_all(conn, payload)
    let _ = c_closesocket(conn)
    return
  }
  let response_body = if path == "/health" {
    "{\"status\":\"ok\",\"name\":\"mooncoder\"}"
  } else if body == "" {
    "{\"error\":\"POST JSON-RPC 2.0（initialize / tools/list / tools/call / chat），或 GET /health\"}"
  } else {
    handle_json_rpc_sync(cfg, body)
  }
  let payload = @utf8.encode(response_body)
  let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \{payload.length()}\r\nConnection: close\r\n\r\n"
  ws_send_all(conn, @utf8.encode(resp))
  ws_send_all(conn, payload)
  let _ = c_closesocket(conn)
}

/// Blocking sync winsock HTTP/MCP service. Never returns under normal use.
pub fn serve_sync(cfg : Config, port : Int) -> Unit {
  let wsa_data : FixedArray[Byte] = FixedArray::make(400, b'\x00')
  let version : UInt16 = 514
  let _ = wsa_startup(version, wsa_data)
  let sock = c_ws_socket(2, 1, 0) // AF_INET, SOCK_STREAM, IPPROTO_TCP
  if sock == -1L {
    println("service: socket 创建失败")
    return
  }
  // sockaddr_in: family=2, port(big-endian), addr=127.0.0.1, zero pad
  let addr : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  addr[0] = b'\x02' // AF_INET = 0x0002 (little-endian)
  addr[1] = b'\x00'
  addr[2] = ((port >> 8) & 0xFF).to_byte()
  addr[3] = (port & 0xFF).to_byte()
  addr[4] = b'\x7f'
  addr[5] = b'\x00'
  addr[6] = b'\x00'
  addr[7] = b'\x01'
  if c_bind(sock, addr, 16) != 0 {
    println("service: bind 失败（端口被占用？）")
    let _ = c_closesocket(sock)
    return
  }
  let _ = c_listen(sock, 16)
  let token = service_token_init()
  println("mooncoder service 监听 http://127.0.0.1:\{port} （JSON-RPC: initialize / tools/list / tools/call / chat；GET /health 免鉴权）")
  while true {
    let addr_out : FixedArray[Byte] = FixedArray::make(16, b'\x00')
    let len_out : FixedArray[Byte] = FixedArray::make(4, b'\x10')
    let conn = c_accept(sock, addr_out, len_out)
    if conn != -1L {
      ws_handle_conn(cfg, conn, token)
    }
  }
}

/// Convert an Array[Byte] prefix into Bytes.
fn bytes_from_array_prefix(arr : Array[Byte], n : Int) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(n, b'\x00')
  let mut i = 0
  for b in arr {
    if i >= n {
      break
    }
    out[i] = b
    i += 1
  }
  Bytes::from_array(out)
}
