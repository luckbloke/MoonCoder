// MCP stdio service: JSON-RPC 2.0 over stdin/stdout (the standard MCP stdio
// transport). Tools run synchronously via the curl transport.
//
//   mooncoder --mcp

fn mcp_json_rpc(cfg : Config, body : String) -> String {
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

/// Run the MCP stdio service: one JSON-RPC request per stdin line,
/// one JSON-RPC response per stdout line. Exits on EOF.
pub fn mcp_stdio_main(cfg : Config) -> Unit {
  let mut empty_reads = 0
  while true {
    print_str("> ")
    let line = read_line_trim()
    if line == "" {
      empty_reads += 1
      if empty_reads >= 2 {
        return
      }
      continue
    }
    empty_reads = 0
    if line == "/exit" {
      return
    }
    println(mcp_json_rpc(cfg, line))
  }
}
