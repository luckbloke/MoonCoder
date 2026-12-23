// Small shared helpers for the integration clients: JSON access, JSON string
// escaping, URL query parsing and HTTP convenience wrappers.

/// Minimal JSON string escaping (includes the surrounding quotes).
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
      for _j = 0; _j < 4 - hex.length(); _j = _j + 1 {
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

/// Parse JSON, returning `None` on malformed input instead of raising.
pub fn parse_json(text : String) -> @json.Json? {
  try {
    Some(@json.parse(text))
  } catch {
    _ => None
  }
}

/// Object field lookup.
pub fn json_field(v : @json.Json, key : String) -> @json.Json? {
  match v {
    @json.Object(map) => map.get(key)
    _ => None
  }
}

/// Nested object field lookup: `json_path(v, ["a", "b"])`.
pub fn json_path(v : @json.Json, keys : Array[String]) -> @json.Json? {
  let mut cur = v
  for key in keys {
    match json_field(cur, key) {
      Some(next) => cur = next
      None => return None
    }
  }
  Some(cur)
}

pub fn json_str_field(v : @json.Json, key : String) -> String {
  match json_field(v, key) {
    Some(@json.String(s)) => s
    _ => ""
  }
}

pub fn json_opt_str_field(v : @json.Json, key : String) -> String? {
  match json_field(v, key) {
    Some(@json.String(s)) => Some(s)
    _ => None
  }
}

pub fn json_int_field(v : @json.Json, key : String) -> Int? {
  match json_field(v, key) {
    Some(@json.Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

/// Extract one query parameter from a URL without pulling in a URL parser.
pub fn url_query_param(url : String, key : String) -> String {
  guard url.find("?") is Some(qi) else { return "" }
  let query = url[qi + 1:]
  let parts = query.split("&")
  for part in parts {
    match part.find("=") {
      Some(ei) =>
        if part[:ei].to_owned() == key {
          return part[ei + 1:].to_owned()
        }
      None => ()
    }
  }
  ""
}

/// Base URL without a trailing slash.
pub fn trim_trailing_slash(url : String) -> String {
  match url.rev_find("/") {
    Some(i) if i == url.length() - 1 => url[:i].to_owned()
    _ => url
  }
}

/// Percent-encode one URL path segment (UTF-8 bytes, RFC 3986 unreserved kept).
pub fn percent_encode(s : String) -> String {
  let hex = "0123456789ABCDEF".to_array()
  let sb = StringBuilder()
  for b in @utf8.encode(s) {
    let c = b.to_int()
    let safe = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
      (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~'
    if safe {
      sb.write_char(c.unsafe_to_char())
    } else {
      sb.write_char('%')
      sb.write_char(hex[(c >> 4) & 0xF])
      sb.write_char(hex[c & 0xF])
    }
  }
  sb.to_string()
}

/// Standard headers for a JSON request, with an optional bearer token.
pub fn json_headers(token : String) -> Map[@http.CaseInsensitiveString, String] {
  let m : Map[@http.CaseInsensitiveString, String] = Map([])
  m.set(
    @http.CaseInsensitiveString("Content-Type"),
    "application/json; charset=utf-8",
  )
  m.set(@http.CaseInsensitiveString("Accept"), "application/json")
  if token != "" {
    m.set(
      @http.CaseInsensitiveString("Authorization"),
      "Bearer " + token,
    )
  }
  m
}

/// POST a JSON body and return the decoded response body. Raises on transport
/// failure only; HTTP status codes are left to the caller (APIs often return a
/// non-zero `code` inside a 200 response).
pub async fn http_post_json_text(
  url : String,
  headers : Map[@http.CaseInsensitiveString, String],
  body : String,
) -> String raise {
  let (_header, message_body) = @http.post_text(url, body, headers=headers)
  @utf8.decode_lossy(message_body.binary())
}

/// POST a JSON body and parse the response JSON.
pub async fn http_post_json(
  url : String,
  headers : Map[@http.CaseInsensitiveString, String],
  body : String,
) -> @json.Json raise {
  let text = http_post_json_text(url, headers, body)
  @json.parse(text)
}

/// POST a binary body with explicit headers.
pub async fn http_post_binary(
  url : String,
  headers : Map[@http.CaseInsensitiveString, String],
  body : Bytes,
) -> String raise {
  let (_header, message_body) = @http.post_binary(url, body, headers=headers)
  @utf8.decode_lossy(message_body.binary())
}

/// GET returning status code, response headers and text body.
pub async fn http_get_full(
  url : String,
  headers : Map[@http.CaseInsensitiveString, String],
) -> (Int, @http.Headers, String) raise {
  let (header, message_body) = @http.get(url, headers=headers)
  (header.code, header.headers, @utf8.decode_lossy(message_body.binary()))
}

/// POST returning status code, response headers and text body.
pub async fn http_post_full(
  url : String,
  headers : Map[@http.CaseInsensitiveString, String],
  body : String,
) -> (Int, @http.Headers, String) raise {
  let (header, message_body) = @http.post_text(url, body, headers=headers)
  (header.code, header.headers, @utf8.decode_lossy(message_body.binary()))
}

/// Build a UTF-8 byte string from `Bytes` chunks.
pub fn concat_bytes(chunks : Array[Bytes]) -> Bytes {
  let total = chunks.fold(init=0, (acc, chunk) => acc + chunk.length())
  let out = FixedArray::make(total, b'\x00')
  let mut off = 0
  for chunk in chunks {
    for i = 0; i < chunk.length(); i = i + 1 {
      out[off + i] = chunk[i]
    }
    off = off + chunk.length()
  }
  out.unsafe_reinterpret_as_bytes()
}
