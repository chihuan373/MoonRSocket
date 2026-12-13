///|
/// Immutable application bytes. None and Some(b"") are distinct on the wire.
#derive(Eq, Debug)
pub(all) struct Payload {
  data : Bytes
  metadata : Bytes?
}

///|
pub fn payload(data : Bytes, metadata? : Bytes) -> Payload {
  { data, metadata, }
}

///|
/// The integer in a stream frame is the stream ID.
#derive(Eq, Debug)
pub(all) enum Frame {
  RequestResponse(Int32, Payload)
  Next(Int32, Payload, Bool)
  Complete(Int32)
}

///|
#derive(Eq, Debug)
pub(all) suberror FrameError {
  Invalid(String, Int32)
  Truncated(String, Int32)
  Unsupported(Int32, Int32)
  TooLarge(Int32, Int32)
}

///|
fn check_size(n : Int32, limit : Int32) -> Unit raise FrameError {
  if n < 6 {
    raise Invalid("length", 0)
  }
  if n > limit {
    raise TooLarge(n, limit)
  }
}

///|
fn require(
  data : Bytes,
  pos : Int32,
  n : Int32,
  field : String,
) -> Unit raise FrameError {
  if n > data.length() - pos {
    raise Truncated(field, pos)
  }
}

///|
fn read24(b : Bytes, i : Int32) -> Int32 {
  (b[i].to_int() << 16) | (b[i + 1].to_int() << 8) | b[i + 2].to_int()
}

///|
fn read32(b : Bytes, i : Int32) -> Int32 {
  (b[i].to_int() << 24) | read24(b, i + 1)
}

///|
fn put24(out : @buffer.Buffer, n : Int32) -> Unit {
  out.write_byte((n >> 16).to_byte())
  out.write_byte((n >> 8).to_byte())
  out.write_byte(n.to_byte())
}

///|
fn head(
  out : @buffer.Buffer,
  id : Int32,
  tag : Int32,
  flags : Int32,
) -> Unit raise FrameError {
  if id <= 0 {
    raise Invalid("stream_id", 0)
  }
  out.write_int_be(id)
  out.write_byte(((tag << 2) | (flags >> 8)).to_byte())
  out.write_byte(flags.to_byte())
}

///|
fn metadata_flag(p : Payload) -> Int32 {
  if p.metadata is Some(_) {
    0x100
  } else {
    0
  }
}

///|
fn write_content(out : @buffer.Buffer, p : Payload) -> Unit raise FrameError {
  if p.metadata is Some(m) {
    if m.length() > 0xffffff {
      raise TooLarge(m.length(), 0xffffff)
    }
    put24(out, m.length())
    out.write_bytesview(m)
  }
  out.write_bytesview(p.data)
}

///|
/// Encode a frame without a transport length prefix.
pub fn encode_frame(frame : Frame) -> Bytes raise FrameError {
  let out = @buffer.Buffer()
  match frame {
    RequestResponse(id, p) => {
      head(out, id, 4, metadata_flag(p))
      write_content(out, p)
    }
    Next(id, p, last) => {
      head(out, id, 10, metadata_flag(p) | (if last { 0x60 } else { 0x20 }))
      write_content(out, p)
    }
    Complete(id) => head(out, id, 10, 0x40)
  }
  check_size(out.length(), 0xffffff)
  out.to_bytes()
}

///|
fn content(b : Bytes, pos : Int32, flags : Int32) -> Payload raise FrameError {
  if (flags & 0x100) != 0 {
    require(b, pos, 3, "metadata_length")
    let n = read24(b, pos)
    let start = pos + 3
    require(b, start, n, "metadata")
    let stop = start + n
    payload(b[stop:].to_owned(), metadata=b[start:stop].to_owned())
  } else {
    payload(b[pos:].to_owned())
  }
}

///|
/// Decode exactly one unprefixed frame. Offsets are zero-based.
pub fn decode_frame(b : Bytes) -> Frame raise FrameError {
  check_size(b.length(), 0xffffff)
  let id = read32(b, 0)
  if id <= 0 {
    raise Invalid("stream_id", 0)
  }
  let tag = b[4].to_int() >> 2
  let flags = ((b[4].to_int() & 3) << 8) | b[5].to_int()
  if (flags & 0x80) != 0 {
    raise Unsupported(tag, 5)
  }
  match tag {
    4 => RequestResponse(id, content(b, 6, flags))
    10 => {
      let last = (flags & 0x40) != 0
      if (flags & 0x20) != 0 {
        Next(id, content(b, 6, flags), last)
      } else if last && b.length() == 6 && (flags & 0x100) == 0 {
        Complete(id)
      } else {
        raise Invalid("payload_flags", 5)
      }
    }
    _ => raise Unsupported(tag, 4)
  }
}
