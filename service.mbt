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
      info.set("version", @json.Json::string("0.1.0"))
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
async fn handle_http_conn(cfg : Config, conn : @socket.Tcp) -> Unit {
  js_write_file("D:\\mooncoder\\temp\\dbg.txt", "conn opened")
  println("[dbg] conn opened")
  // read until end of headers
  let head = match conn.peek_until(b"\r\n\r\n".exact_view(), include_delimiter=true) {
    Some(v) => v.to_owned().to_string()
    None => return
  }
  println("[dbg] head len=\{head.length()}")
  js_write_file("D:\\mooncoder\\temp\\dbg.txt", "head: " + head)
  let _ = conn.read_exactly(head.length())
  // content-length
  let mut content_length = 0
  for line in head.split("\r\n") {
    let lower = line.to_owned().to_string().to_lower()
    if lower.has_prefix("content-length:") {
      let v = lower.substring(start=15).trim().to_owned()
      content_length = try @string.parse_int(v) catch {
        _ => 0
      }
    }
  }
  println("[dbg] clen=\{content_length}")
  let body = if content_length > 0 {
    let buf : FixedArray[Byte] = FixedArray::make(content_length, b'\x00')
    let _ = conn.read_into(buf.mut_view())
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
  let _ = handle_http_conn(cfg, server.accept())
  @async.with_task_group(fn(tg) {
    tg.spawn_loop(
      fn() {
        let conn = server.accept()
        handle_http_conn(cfg, conn)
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
