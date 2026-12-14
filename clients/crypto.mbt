// Crypto primitives needed by the integration clients.
//
// The core library only exposes SHA-1 internally for TLS, so the small set of
// helpers used by Feishu / Weaver OA (SHA-1, HMAC-SHA-1, PBKDF2-HMAC-SHA-1)
// live here. RSA PKCS#1 v1.5 encryption is implemented on top of `bigint`.

/// FixedArray[Byte] helper: assemble a big-endian 32-bit word.
fn put_u32_be(out : FixedArray[Byte], off : Int, x : UInt32) -> Unit {
  out[off] = (x >> 24).to_byte()
  out[off + 1] = (x >> 16).to_byte()
  out[off + 2] = (x >> 8).to_byte()
  out[off + 3] = x.to_byte()
}

/// Left rotate a 32-bit word.
fn rotl32(x : UInt32, n : Int) -> UInt32 {
  (x << n) | (x >> (32 - n))
}

/// SHA-1 digest (20 bytes).
pub fn sha1(data : Bytes) -> Bytes {
  let mut h0 : UInt32 = 0x67452301
  let mut h1 : UInt32 = 0xEFCDAB89
  let mut h2 : UInt32 = 0x98BADCFE
  let mut h3 : UInt32 = 0x10325476
  let mut h4 : UInt32 = 0xC3D2E1F0
  let len = data.length()
  let padded = ((len + 9 + 63) / 64) * 64
  let buf = FixedArray::make(padded, b'\x00')
  for i = 0; i < len; i = i + 1 {
    buf[i] = data[i]
  }
  buf[len] = b'\x80'
  let bit_len = len.to_int64() * 8L
  for i = 0; i < 8; i = i + 1 {
    buf[padded - 1 - i] = ((bit_len >> (i * 8)) & 0xFFL).to_byte()
  }
  let w = FixedArray::make(80, 0U)
  let mut off = 0
  while off < padded {
    for i = 0; i < 16; i = i + 1 {
      w[i] = (buf[off + i * 4].to_uint() << 24) |
        (buf[off + i * 4 + 1].to_uint() << 16) |
        (buf[off + i * 4 + 2].to_uint() << 8) |
        buf[off + i * 4 + 3].to_uint()
    }
    for i = 16; i < 80; i = i + 1 {
      w[i] = rotl32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)
    }
    let mut a = h0
    let mut b = h1
    let mut c = h2
    let mut d = h3
    let mut e = h4
    for i = 0; i < 80; i = i + 1 {
      let (f, k) = if i < 20 {
        ((b & c) | ((b ^ 0xFFFFFFFFU) & d), 0x5A827999U)
      } else if i < 40 {
        (b ^ c ^ d, 0x6ED9EBA1U)
      } else if i < 60 {
        ((b & c) | (b & d) | (c & d), 0x8F1BBCDCU)
      } else {
        (b ^ c ^ d, 0xCA62C1D6U)
      }
      let tmp = rotl32(a, 5) + f + e + k + w[i]
      e = d
      d = c
      c = rotl32(b, 30)
      b = a
      a = tmp
    }
    h0 = h0 + a
    h1 = h1 + b
    h2 = h2 + c
    h3 = h3 + d
    h4 = h4 + e
    off = off + 64
  }
  let out = FixedArray::make(20, b'\x00')
  put_u32_be(out, 0, h0)
  put_u32_be(out, 4, h1)
  put_u32_be(out, 8, h2)
  put_u32_be(out, 12, h3)
  put_u32_be(out, 16, h4)
  out.unsafe_reinterpret_as_bytes()
}

/// HMAC-SHA-1.
pub fn hmac_sha1(key : Bytes, msg : Bytes) -> Bytes {
  let block = 64
  let key_block = FixedArray::make(block, b'\x00')
  if key.length() > block {
    let kh = sha1(key)
    for i = 0; i < kh.length(); i = i + 1 {
      key_block[i] = kh[i]
    }
  } else {
    for i = 0; i < key.length(); i = i + 1 {
      key_block[i] = key[i]
    }
  }
  let inner = FixedArray::make(block + msg.length(), b'\x00')
  let outer = FixedArray::make(block + 20, b'\x00')
  for i = 0; i < block; i = i + 1 {
    inner[i] = (key_block[i].to_int() ^ 0x36).to_byte()
    outer[i] = (key_block[i].to_int() ^ 0x5C).to_byte()
  }
  for i = 0; i < msg.length(); i = i + 1 {
    inner[block + i] = msg[i]
  }
  let inner_hash = sha1(inner.unsafe_reinterpret_as_bytes())
  for i = 0; i < 20; i = i + 1 {
    outer[block + i] = inner_hash[i]
  }
  sha1(outer.unsafe_reinterpret_as_bytes())
}

/// PBKDF2-HMAC-SHA-1 (used by SCRAM-SHA-1's SaltedPassword step).
pub fn pbkdf2_sha1(
  password : Bytes,
  salt : Bytes,
  iterations : Int,
  dk_len : Int,
) -> Bytes {
  let out : Array[Byte] = []
  let mut block = 1
  while out.length() < dk_len {
    let msg = FixedArray::make(salt.length() + 4, b'\x00')
    for i = 0; i < salt.length(); i = i + 1 {
      msg[i] = salt[i]
    }
    put_u32_be(msg, salt.length(), block.reinterpret_as_uint())
    let mut u = hmac_sha1(password, msg.unsafe_reinterpret_as_bytes())
    let t = FixedArray::make(20, b'\x00')
    for i = 0; i < 20; i = i + 1 {
      t[i] = u[i]
    }
    let mut round = 1
    while round < iterations {
      u = hmac_sha1(password, u)
      for i = 0; i < 20; i = i + 1 {
        t[i] = (t[i].to_int() ^ u[i].to_int()).to_byte()
      }
      round = round + 1
    }
    for i = 0; i < 20; i = i + 1 {
      out.push(t[i])
    }
    block = block + 1
  }
  let result = FixedArray::make(dk_len, b'\x00')
  for i = 0; i < dk_len; i = i + 1 {
    result[i] = out[i]
  }
  result.unsafe_reinterpret_as_bytes()
}

/// Hex encoding (lowercase).
pub fn hex_encode(data : Bytes) -> String {
  let hex = "0123456789abcdef".to_array()
  let sb = StringBuilder()
  for i = 0; i < data.length(); i = i + 1 {
    let v = data[i].to_int()
    sb.write_char(hex[(v >> 4) & 0xF])
    sb.write_char(hex[v & 0xF])
  }
  sb.to_string()
}

// ---------------------------------------------------------------------------
// ASN.1 DER (SubjectPublicKeyInfo) parsing + RSA PKCS#1 v1.5 encryption
// ---------------------------------------------------------------------------

/// Read a DER length at `pos`, advancing it. Rejects truncated/oversized input.
fn der_length(data : Bytes, pos : Ref[Int]) -> Int raise {
  if pos.val < 0 || pos.val >= data.length() {
    raise Failure::Failure("DER 长度越界")
  }
  let first = data[pos.val].to_int()
  pos.val += 1
  if first < 0x80 {
    return first
  }
  let n = first & 0x7F
  if n <= 0 || n > 4 || pos.val + n > data.length() {
    raise Failure::Failure("DER 长度字段非法")
  }
  let mut value = 0
  let mut i = 0
  while i < n {
    value = (value << 8) | data[pos.val].to_int()
    pos.val += 1
    i = i + 1
  }
  if value < 0 {
    raise Failure::Failure("DER 长度字段非法")
  }
  value
}

/// Skip one TLV, returning (tag, value_start, value_len).
fn der_tlv(data : Bytes, pos : Ref[Int]) -> (Int, Int, Int) raise {
  if pos.val < 0 || pos.val >= data.length() {
    raise Failure::Failure("DER TLV 越界")
  }
  let tag = data[pos.val].to_int()
  pos.val += 1
  let len = der_length(data, pos)
  let start = pos.val
  if len < 0 || start + len > data.length() {
    raise Failure::Failure("DER TLV 长度越界")
  }
  pos.val = start + len
  (tag, start, len)
}

/// Strip PEM armor / whitespace from a base64 public key body.
fn der_body_of_public_key(text : String) -> String {
  let sb = StringBuilder()
  for c in text {
    if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
      c == '+' || c == '/' || c == '=' {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

/// Parse an RSA public key (base64 DER SubjectPublicKeyInfo, PEM armor allowed)
/// and return (modulus_bytes, exponent).
fn parse_rsa_public_key(public_key : String) -> (Bytes, @bigint.BigInt) raise {
  let body = der_body_of_public_key(public_key)
  let der = @base64.decode(body)
  let pos = Ref(0)
  let (outer_tag, outer_start, _outer_len) = der_tlv(der, pos)
  if outer_tag != 0x30 {
    raise Failure::Failure("RSA 公钥不是 DER SEQUENCE")
  }
  let inner_pos = Ref(outer_start)
  // algorithm identifier sequence
  let (_alg_tag, _alg_start, _alg_len) = der_tlv(der, inner_pos)
  let (bits_tag, bits_start, _bits_len) = der_tlv(der, inner_pos)
  if bits_tag != 0x03 {
    raise Failure::Failure("RSA 公钥缺少 BIT STRING")
  }
  // first byte of BIT STRING = unused bit count (0), then the RSAPublicKey seq
  if bits_start + 1 > der.length() {
    raise Failure::Failure("RSA 公钥 BIT STRING 越界")
  }
  let rsa_pos = Ref(bits_start + 1)
  let (seq_tag, seq_start, _seq_len) = der_tlv(der, rsa_pos)
  if seq_tag != 0x30 {
    raise Failure::Failure("RSA 公钥结构异常")
  }
  let p = Ref(seq_start)
  let (n_tag, n_start, n_len) = der_tlv(der, p)
  let (e_tag, e_start, e_len) = der_tlv(der, p)
  if n_tag != 0x02 || e_tag != 0x02 || n_len <= 0 || e_len <= 0 {
    raise Failure::Failure("RSA 公钥 INTEGER 解析失败")
  }
  // strip a leading zero used as sign padding
  let mut n_off = n_start
  let mut n_size = n_len
  if n_size > 0 && der[n_off].to_int() == 0 {
    n_off += 1
    n_size -= 1
  }
  let modulus = der[n_off:n_off + n_size].to_owned()
  let exponent = @bigint.BigInt::from_octets(
    der[e_start:e_start + e_len],
    signum=1,
  )
  (modulus, exponent)
}

///|
/// 密码学安全随机字节：优先使用平台 CSPRNG（native 为 moonbit_rt_get_random）。
/// 仅在平台不提供时回落伪随机（正常 Windows 环境不会走到）。
fn secure_random_bytes(n : Int) -> Bytes {
  if n <= 0 {
    return b""
  }
  match @env.rand(n) {
    Some(b) =>
      if b.length() == n {
        b
      } else {
        secure_random_fallback(n)
      }
    None => secure_random_fallback(n)
  }
}

///|
fn secure_random_fallback(n : Int) -> Bytes {
  let out = FixedArray::make(n, b'\x00')
  for i = 0; i < n; i = i + 1 {
    out[i] = @random.uint32(limit=256).to_byte()
  }
  out.unsafe_reinterpret_as_bytes()
}

/// RSA PKCS#1 v1.5 encrypt `plaintext` (UTF-8) with a base64 DER public key.
/// Returns a base64 ciphertext string, matching the reference Python client.
pub fn rsa_encrypt(public_key : String, plaintext : String) -> String raise {
  let (modulus, exponent) = parse_rsa_public_key(public_key)
  let k = modulus.length()
  let msg = @utf8.encode(plaintext)
  if msg.length() > k - 11 {
    raise Failure::Failure("RSA 明文过长")
  }
  let em = FixedArray::make(k, b'\x00')
  em[0] = b'\x00'
  em[1] = b'\x02'
  let ps_len = k - msg.length() - 3
  let rnd = secure_random_bytes(ps_len)
  let mut i = 0
  while i < ps_len {
    let mut b = rnd[i].to_int()
    if b == 0 {
      b = 1
    }
    em[2 + i] = b.to_byte()
    i = i + 1
  }
  em[2 + ps_len] = b'\x00'
  for j = 0; j < msg.length(); j = j + 1 {
    em[3 + ps_len + j] = msg[j]
  }
  let m = @bigint.BigInt::from_octets(em.unsafe_reinterpret_as_bytes(), signum=1)
  let n = @bigint.BigInt::from_octets(modulus, signum=1)
  let c = m.pow(exponent, modulus=n)
  @base64.encode(c.to_octets(length=k))
}

/// Byte-level comparison used by tests.
pub fn bytes_equal(a : Bytes, b : Bytes) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i = 0; i < a.length(); i = i + 1 {
    if a[i] != b[i] {
      return false
    }
  }
  true
}
