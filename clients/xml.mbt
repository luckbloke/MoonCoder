// Tiny XML helpers for the XMPP-over-WebSocket stanzas used by Weaver OA.
// A full XML parser is unnecessary: stanzas are flat, attributes are quoted
// and we only need `from`/`to`/`id` plus the `<body>` text.

/// Decode XML entities in text content.
pub fn xml_unescape(s : String) -> String {
  let chars = s.to_array()
  let sb = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '&' {
      let mut j = i + 1
      while j < chars.length() && j < i + 12 && chars[j] != ';' {
        j = j + 1
      }
      if j < chars.length() && chars[j] == ';' {
        let ent = String::from_array(chars[i + 1:j])
        if ent == "amp" {
          sb.write_char('&')
          i = j + 1
          continue
        } else if ent == "lt" {
          sb.write_char('<')
          i = j + 1
          continue
        } else if ent == "gt" {
          sb.write_char('>')
          i = j + 1
          continue
        } else if ent == "quot" {
          sb.write_char('"')
          i = j + 1
          continue
        } else if ent == "apos" {
          sb.write_char('\'')
          i = j + 1
          continue
        } else if ent.has_prefix("#") {
          let (radix, digits) = if ent.has_prefix("#x") || ent.has_prefix("#X") {
            (16, ent[2:].to_owned())
          } else {
            (10, ent[1:].to_owned())
          }
          let code = @string.parse_int(digits, radix=radix) catch {
            _ => -1
          }
          if code >= 0 {
            sb.write_char(code.unsafe_to_char())
            i = j + 1
            continue
          }
        }
      }
    }
    sb.write_char(chars[i])
    i = i + 1
  }
  sb.to_string()
}

/// Escape text for use inside an XML element body.
pub fn xml_escape_text(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch == '&' {
      sb.write_string("&amp;")
    } else if ch == '<' {
      sb.write_string("&lt;")
    } else if ch == '>' {
      sb.write_string("&gt;")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

/// Escape text for XML attribute values (adds quote/apostrophe escaping).
pub fn xml_escape_attr(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch == '&' {
      sb.write_string("&amp;")
    } else if ch == '<' {
      sb.write_string("&lt;")
    } else if ch == '>' {
      sb.write_string("&gt;")
    } else if ch == '"' {
      sb.write_string("&quot;")
    } else if ch == '\'' {
      sb.write_string("&apos;")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

/// Read one attribute value by name (attributes are always space-prefixed).
pub fn xml_attr(xml : String, name : String) -> String {
  let needle = " " + name + "=\""
  guard xml.find(needle) is Some(i) else { return "" }
  let start = i + needle.length()
  let rest = xml[start:]
  guard rest.find("\"") is Some(end) else { return "" }
  xml_unescape(rest[:end].to_owned())
}

/// Extract the text content of the first `<tag>...</tag>` occurrence.
pub fn xml_element_text(xml : String, tag : String) -> String {
  let open_needle = "<" + tag
  guard xml.find(open_needle) is Some(i) else { return "" }
  let after = xml[i:]
  guard after.find(">") is Some(gt) else { return "" }
  let content = after[gt + 1:]
  let close = "</" + tag + ">"
  guard content.find(close) is Some(e) else { return "" }
  xml_unescape(content[:e].to_owned())
}

/// Does the stanza contain the given element tag?
pub fn xml_has_tag(xml : String, tag : String) -> Bool {
  xml.find("<" + tag) is Some(_)
}
