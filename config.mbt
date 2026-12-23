// Configuration and message model

pub struct Config {
  api_key : String
  base_url : String
  model : String
}

pub fn Config::make(api_key : String, base_url : String, model : String) -> Config {
  { api_key, base_url, model }
}

pub(all) enum Msg {
  System(String)
  User(String)
  /// 多模态用户消息：文本 + 图片附件（mime, base64），OpenAI vision 格式直发
  UserMultimodal(String, Array[(String, String)])
  Assistant(String)
  /// assistant turn that issued tool calls: content + the raw calls
  AssistantTools(String, Array[ToolCall])
  /// tool_call_id, tool name, content
  ToolResult(String, String, String)
}

/// JSON encoding of the chat messages array.
pub fn encode_messages(messages : Array[Msg]) -> String {
  let buf = StringBuilder()
  buf.write_string("[")
  for i, m in messages {
    if i > 0 {
      buf.write_string(",")
    }
    match m {
      Msg::System(s) =>
        buf.write_string("{\"role\":\"system\",\"content\":" + json_escape(s) + "}")
      Msg::User(s) =>
        buf.write_string("{\"role\":\"user\",\"content\":" + json_escape(s) + "}")
      Msg::UserMultimodal(s, images) => {
        // OpenAI vision 格式：content 为数组（text + image_url parts）
        buf.write_string("{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":")
        buf.write_string(json_escape(s))
        buf.write_string("}")
        for img in images {
          let (mime, b64) = img
          buf.write_string(
            ",{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:" +
            mime + ";base64," + b64 + "\"}}",
          )
        }
        buf.write_string("]}")
      }
      Msg::Assistant(s) =>
        if s == "" {
          // placeholder for an assistant turn that only issued tool calls
          buf.write_string("{\"role\":\"assistant\",\"content\":null}")
        } else {
          buf.write_string("{\"role\":\"assistant\",\"content\":" + json_escape(s) + "}")
        }
      Msg::AssistantTools(content, calls) => {
        buf.write_string("{\"role\":\"assistant\",\"content\":")
        buf.write_string(json_escape(content))
        buf.write_string(",\"tool_calls\":[")
        for i2, tc in calls {
          if i2 > 0 {
            buf.write_string(",")
          }
          buf.write_string(
            "{\"id\":" + json_escape(tc.id) +
            ",\"type\":\"function\",\"function\":{\"name\":" +
            json_escape(tc.name) + ",\"arguments\":" +
            json_escape(sanitize_tool_arguments(tc.arguments)) + "}}",
          )
        }
        buf.write_string("]}")
      }
      Msg::ToolResult(id, name, content) =>
        buf.write_string(
          "{\"role\":\"tool\",\"tool_call_id\":" + json_escape(id) +
          ",\"name\":" + json_escape(name) +
          ",\"content\":" + json_escape(content) + "}",
        )
    }
  }
  buf.write_string("]")
  buf.to_string()
}

/// Minimal JSON string escaping.
pub fn json_escape(s : String) -> String {
  let buf = StringBuilder()
  buf.write_string("\"")
  for ch in s {
    let code : Int = ch.to_int()
    if code == 34 {
      buf.write_string("\\\"")
    } else if code == 92 {
      buf.write_string("\\\\")
    } else if code == 10 {
      buf.write_string("\\n")
    } else if code == 13 {
      buf.write_string("\\r")
    } else if code == 9 {
      buf.write_string("\\t")
    } else if code < 32 {
      buf.write_string("\\u")
      let hex = code.to_string(radix=16)
      for _j in 0..<(4 - hex.length()) {
        buf.write_string("0")
      }
      buf.write_string(hex)
    } else {
      buf.write_char(ch)
    }
  }
  buf.write_string("\"")
  buf.to_string()
}