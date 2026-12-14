// Minimal SCRAM-SHA-1 client used for Weaver OA's XMPP SASL handshake.
// Implements RFC 5802 with channel binding "n,," and no SASLprep (the
// credentials handed out by Weaver are ASCII tokens).

pub struct ScramClient {
  username : String
  password : String
  client_nonce : String
  client_first_bare : String
}

/// Escape a SCRAM username per RFC 5802 ("=" → "=3D", "," → "=2C").
fn scram_escape_username(name : String) -> String {
  let sb = StringBuilder()
  for ch in name {
    if ch == '=' {
      sb.write_string("=3D")
    } else if ch == ',' {
      sb.write_string("=2C")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

pub fn ScramClient::new(
  username : String,
  password : String,
  client_nonce : String,
) -> ScramClient {
  let bare = "n=" + scram_escape_username(username) + ",r=" + client_nonce
  { username, password, client_nonce, client_first_bare: bare }
}

/// The full client-first message (`n,,` GS2 header + bare).
pub fn ScramClient::client_first(self : ScramClient) -> String {
  "n,," + self.client_first_bare
}

/// Generate a random printable client nonce (hex).
pub fn scram_nonce() -> String {
  hex_encode(secure_random_bytes(16))
}

fn scram_field(message : String, key : String) -> String {
  for part in message.split(",") {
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

fn xor_bytes(a : Bytes, b : Bytes) -> Bytes {
  let n = if a.length() < b.length() { a.length() } else { b.length() }
  let out = FixedArray::make(n, b'\x00')
  for i = 0; i < n; i = i + 1 {
    out[i] = (a[i].to_int() ^ b[i].to_int()).to_byte()
  }
  out.unsafe_reinterpret_as_bytes()
}

/// Compute the client-final message from the server-first challenge.
pub fn ScramClient::client_final(
  self : ScramClient,
  server_first : String,
) -> String raise {
  let server_nonce = scram_field(server_first, "r")
  let salt_b64 = scram_field(server_first, "s")
  let iterations = @string.parse_int(scram_field(server_first, "i")) catch {
    _ => raise Failure::Failure("SCRAM: 服务器响应缺少迭代次数")
  }
  if salt_b64 == "" || server_nonce == "" {
    raise Failure::Failure("SCRAM: 服务器响应缺少 salt/nonce")
  }
  if iterations <= 0 || iterations > 1_000_000 {
    raise Failure::Failure("SCRAM: 服务器迭代次数超出允许范围")
  }
  if !server_nonce.has_prefix(self.client_nonce) {
    raise Failure::Failure("SCRAM: 服务器 nonce 与客户端 nonce 不匹配")
  }
  let salt = @base64.decode(salt_b64)
  let salted = pbkdf2_sha1(
    @utf8.encode(self.password),
    salt,
    iterations,
    20,
  )
  let client_key = hmac_sha1(salted, b"Client Key")
  let stored_key = sha1(client_key)
  let without_proof = "c=biws,r=" + server_nonce
  let auth_message = self.client_first_bare +
    "," +
    server_first +
    "," +
    without_proof
  let client_signature = hmac_sha1(stored_key, @utf8.encode(auth_message))
  let proof = xor_bytes(client_key, client_signature)
  without_proof + ",p=" + @base64.encode(proof)
}
