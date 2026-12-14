// Minimal protobuf codec for the Feishu long-connection `pbbp2.Frame`
// message (see larksuite/oapi-sdk-golang ws/pbbp2.proto). Only the fields the
// gateway actually uses are modelled; unknown fields are skipped.

pub struct PbHeader {
  key : String
  value : String
}

pub fn PbHeader::make(key : String, value : String) -> PbHeader {
  { key, value }
}

pub struct PbFrame {
  mut seq_id : UInt64
  mut log_id : UInt64
  mut service : Int
  mut frame_type : Int // 0 = control, 1 = data
  headers : Array[PbHeader]
  mut payload_encoding : String
  mut payload_type : String
  mut payload : Bytes
  mut log_id_new : String
}

pub fn PbFrame::make(
  seq_id : UInt64,
  log_id : UInt64,
  service : Int,
  frame_type : Int,
) -> PbFrame {
  {
    seq_id,
    log_id,
    service,
    frame_type,
    headers: [],
    payload_encoding: "",
    payload_type: "",
    payload: b"",
    log_id_new: "",
  }
}

pub fn PbFrame::header(self : PbFrame, key : String) -> String {
  for h in self.headers {
    if h.key == key {
      return h.value
    }
  }
  ""
}

pub fn PbFrame::set_header(self : PbFrame, key : String, value : String) -> Unit {
  for i = 0; i < self.headers.length(); i = i + 1 {
    if self.headers[i].key == key {
      self.headers[i] = PbHeader::make(key, value)
      return
    }
  }
  self.headers.push(PbHeader::make(key, value))
}

// ---------------------------------------------------------------------------
// wire helpers
// ---------------------------------------------------------------------------

fn pb_write_varint(out : Array[Byte], v : UInt64) -> Unit {
  let mut x = v
  let mask : UInt64 = 0x7F
  while x > 0x7F {
    let low = (x & mask).to_uint()
    out.push((low | 0x80U).to_byte())
    x = x >> 7
  }
  out.push(x.to_byte())
}

/// Convert an Array[Byte] into Bytes.
fn arr_to_bytes(arr : Array[Byte]) -> Bytes {
  Bytes::from_array(arr[:])
}

fn pb_write_key(out : Array[Byte], field : Int, wire : Int) -> Unit {
  pb_write_varint(out, (field.to_uint64() << 3) | wire.to_uint64())
}

fn pb_write_bytes_field(out : Array[Byte], field : Int, data : Bytes) -> Unit {
  pb_write_key(out, field, 2)
  pb_write_varint(out, data.length().to_uint64())
  for b in data {
    out.push(b)
  }
}

fn pb_write_string_field(out : Array[Byte], field : Int, s : String) -> Unit {
  pb_write_bytes_field(out, field, @utf8.encode(s))
}

fn pb_write_varint_field(out : Array[Byte], field : Int, v : UInt64) -> Unit {
  pb_write_key(out, field, 0)
  pb_write_varint(out, v)
}

/// Decode one varint, advancing `pos`. Malformed/short input stops at the
/// available bytes and never shifts beyond 64 bits.
fn pb_read_varint(data : Bytes, pos : Ref[Int]) -> UInt64 {
  let mut result : UInt64 = 0
  let mut shift : Int = 0
  while pos.val < data.length() && shift < 64 {
    let b = data[pos.val].to_int()
    pos.val += 1
    result = result | ((b.to_uint64() & 0x7F) << shift)
    if (b & 0x80) == 0 {
      break
    }
    shift = shift + 7
  }
  result
}

fn pb_skip(data : Bytes, pos : Ref[Int], wire : Int) -> Unit {
  if wire == 0 {
    ignore(pb_read_varint(data, pos))
  } else if wire == 1 {
    if pos.val + 8 > data.length() {
      pos.val = data.length()
    } else {
      pos.val += 8
    }
  } else if wire == 2 {
    let len = pb_read_varint(data, pos).to_int()
    if len < 0 || len > data.length() - pos.val {
      pos.val = data.length()
    } else {
      pos.val += len
    }
  } else if wire == 5 {
    if pos.val + 4 > data.length() {
      pos.val = data.length()
    } else {
      pos.val += 4
    }
  } else {
    pos.val = data.length()
  }
}

fn pb_take(data : Bytes, pos : Ref[Int]) -> Bytes {
  let len = pb_read_varint(data, pos).to_int()
  let start = pos.val
  if len < 0 || start + len > data.length() {
    pos.val = data.length()
    b""
  } else {
    pos.val = start + len
    data[start:start + len].to_owned()
  }
}

fn pb_decode_header(data : Bytes) -> PbHeader {
  let mut key = ""
  let mut value = ""
  let pos = Ref(0)
  while pos.val < data.length() {
    let tag = pb_read_varint(data, pos)
    let field = (tag >> 3).to_int()
    let wire = (tag & 0x7).to_int()
    if field == 1 && wire == 2 {
      key = @utf8.decode_lossy(pb_take(data, pos))
    } else if field == 2 && wire == 2 {
      value = @utf8.decode_lossy(pb_take(data, pos))
    } else {
      pb_skip(data, pos, wire)
    }
  }
  PbHeader::make(key, value)
}

/// Encode a frame to protobuf bytes.
pub fn pb_encode_frame(frame : PbFrame) -> Bytes {
  let out : Array[Byte] = []
  if frame.seq_id != 0 {
    pb_write_varint_field(out, 1, frame.seq_id)
  }
  if frame.log_id != 0 {
    pb_write_varint_field(out, 2, frame.log_id)
  }
  if frame.service != 0 {
    pb_write_varint_field(out, 3, frame.service.to_uint64())
  }
  if frame.frame_type != 0 {
    pb_write_varint_field(out, 4, frame.frame_type.to_uint64())
  }
  for h in frame.headers {
    let hb : Array[Byte] = []
    pb_write_string_field(hb, 1, h.key)
    pb_write_string_field(hb, 2, h.value)
    pb_write_bytes_field(out, 5, arr_to_bytes(hb))
  }
  if frame.payload_encoding != "" {
    pb_write_string_field(out, 6, frame.payload_encoding)
  }
  if frame.payload_type != "" {
    pb_write_string_field(out, 7, frame.payload_type)
  }
  if frame.payload.length() > 0 {
    pb_write_bytes_field(out, 8, frame.payload)
  }
  if frame.log_id_new != "" {
    pb_write_string_field(out, 9, frame.log_id_new)
  }
  arr_to_bytes(out)
}

/// Decode a frame from protobuf bytes.
pub fn pb_decode_frame(data : Bytes) -> PbFrame {
  let frame = PbFrame::make(0UL, 0UL, 0, 0)
  let pos = Ref(0)
  while pos.val < data.length() {
    let tag = pb_read_varint(data, pos)
    let field = (tag >> 3).to_int()
    let wire = (tag & 0x7).to_int()
    if field == 1 && wire == 0 {
      frame.seq_id = pb_read_varint(data, pos)
    } else if field == 2 && wire == 0 {
      frame.log_id = pb_read_varint(data, pos)
    } else if field == 3 && wire == 0 {
      frame.service = pb_read_varint(data, pos).to_int()
    } else if field == 4 && wire == 0 {
      frame.frame_type = pb_read_varint(data, pos).to_int()
    } else if field == 5 && wire == 2 {
      frame.headers.push(pb_decode_header(pb_take(data, pos)))
    } else if field == 6 && wire == 2 {
      frame.payload_encoding = @utf8.decode_lossy(pb_take(data, pos))
    } else if field == 7 && wire == 2 {
      frame.payload_type = @utf8.decode_lossy(pb_take(data, pos))
    } else if field == 8 && wire == 2 {
      frame.payload = pb_take(data, pos)
    } else if field == 9 && wire == 2 {
      frame.log_id_new = @utf8.decode_lossy(pb_take(data, pos))
    } else {
      pb_skip(data, pos, wire)
    }
  }
  frame
}
