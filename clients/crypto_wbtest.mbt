// White-box tests for the crypto and protobuf primitives.

test "sha1 known vectors" {
  inspect(
    hex_encode(sha1(b"abc")),
    content="a9993e364706816aba3e25717850c26c9cd0d89d",
  )
  inspect(hex_encode(sha1(b"")), content="da39a3ee5e6b4b0d3255bfef95601890afd80709")
  inspect(
    hex_encode(sha1(b"The quick brown fox jumps over the lazy dog")),
    content="2fd4e1c67a2d28fced849ee1bb76e7391b93eb12",
  )
}

test "hmac-sha1 known vector" {
  inspect(
    hex_encode(
      hmac_sha1(b"key", b"The quick brown fox jumps over the lazy dog"),
    ),
    content="de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9",
  )
  // RFC 2202 case 2
  inspect(hex_encode(hmac_sha1(b"Jefe", b"what do ya want for nothing?")),
    content="effcdf6ae5eb2fa2d27416d5f184df9c259a7c79")
}

test "pbkdf2-hmac-sha1 known vectors" {
  inspect(
    hex_encode(pbkdf2_sha1(b"password", b"salt", 1, 20)),
    content="0c60c80f961f0e71f3a9b524af6012062fe037a6",
  )
  inspect(
    hex_encode(pbkdf2_sha1(b"password", b"salt", 2, 20)),
    content="ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957",
  )
}

test "pbbp2 frame roundtrip" {
  let frame = PbFrame::make(123UL, 456UL, 7, 1)
  frame.set_header("type", "event")
  frame.set_header("sum", "1")
  frame.payload = b"{\"hello\":1}"
  frame.payload_encoding = "json"
  let encoded = pb_encode_frame(frame)
  let decoded = pb_decode_frame(encoded)
  inspect(decoded.seq_id.to_string(), content="123")
  inspect(decoded.log_id.to_string(), content="456")
  inspect(decoded.service, content="7")
  inspect(decoded.frame_type, content="1")
  inspect(decoded.header("type"), content="event")
  inspect(decoded.header("sum"), content="1")
  inspect(decoded.payload_encoding, content="json")
  inspect(
    @utf8.decode_lossy(decoded.payload),
    content="{\"hello\":1}",
  )
}

test "pbbp2 decodes large varints" {
  let frame = PbFrame::make(0xFFFFFFFFFFFFFFFFUL, 1UL, 0, 1)
  let decoded = pb_decode_frame(pb_encode_frame(frame))
  inspect(decoded.seq_id.to_string(), content="18446744073709551615")
}

test "rsa parse rejects junk" {
  let rejected = try {
    ignore(rsa_encrypt("not-a-key", "x"))
    false
  } catch {
    _ => true
  }
  inspect(rejected, content="true")
}
