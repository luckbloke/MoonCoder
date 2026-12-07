// Small utilities.

/// Substring by UTF-16 code units (safe for JS backend).
pub fn substr_by_code(s : String, start : Int, len : Int) -> String {
  js_substr(s, start, len)
}

/// Parse a TCP port number, ignoring invalid input.
pub fn parse_port(s : String) -> UInt16? {
  let t = s.trim().to_owned()
  let mut value = 0
  let mut digits = 0
  for ch in t {
    if ch >= '0' && ch <= '9' {
      value = value * 10 + (ch.to_int() - 48)
      digits += 1
    } else {
      return None
    }
  }
  if digits == 0 || value <= 0 || value > 65535 {
    None
  } else {
    Some(value.to_uint16())
  }
}
