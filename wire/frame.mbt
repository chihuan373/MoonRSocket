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
  Resume(Bytes, Int64, Int64)
  ResumeOk(Int64)
  Lease(Int32, Int32, Bytes?)
  Setup(SetupParams)
  Keepalive(Bool, Int64, Bytes)
  MetadataPush(Bytes)
  Failure(Int32, Int32, Bytes)
  Cancel(Int32)
  RequestStream(Int32, Int32, Payload)
  RequestChannel(Int32, Int32, Payload, Bool)
  RequestN(Int32, Int32)
  FireAndForget(Int32, Payload)
  RequestResponse(Int32, Payload)
  Next(Int32, Payload, Bool)
  Complete(Int32)
  Fragment(Frame)
  Extension(Int32, Int32, Bool, Payload)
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
fn connection_only(tag : Int32) -> Bool {
  tag == 1 || tag == 2 || tag == 3 || tag == 12 || tag == 13 || tag == 14
}

///|
fn head(
  out : @buffer.Buffer,
  id : Int32,
  tag : Int32,
  flags : Int32,
) -> Unit raise FrameError {
  if id < 0 || (tag != 11 && tag != 63 && (id == 0) != connection_only(tag)) {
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
  if p.data.length() > 0xffffff - out.length() {
    raise TooLarge(p.data.length(), 0xffffff - out.length())
  }
  out.write_bytesview(p.data)
}

///|
/// Encode a frame without a transport length prefix.
pub fn encode_frame(frame : Frame) -> Bytes raise FrameError {
  let out = @buffer.Buffer()
  match frame {
    Lease(ttl, n, m) => {
      if ttl < 0 || n < 0 {
        raise Invalid("lease", 6)
      }
      head(out, 0, 2, if m is Some(_) { 0x100 } else { 0 })
      out.write_int_be(ttl)
      out.write_int_be(n)
      if m is Some(b) {
        out.write_bytesview(b)
      }
    }
    Resume(t, r, a) => {
      head(out, 0, 13, 0)
      out.write_int_be(0x10000)
      put_token(out, t)
      put_position(out, r)
      put_position(out, a)
    }
    ResumeOk(r) => {
      head(out, 0, 14, 0)
      put_position(out, r)
    }
    Setup(s) => {
      head(
        out,
        0,
        1,
        metadata_flag(s.initial) |
        (if s.token is Some(_) { 0x80 } else { 0 }) |
        (if s.lease { 0x40 } else { 0 }),
      )
      put_setup(out, s)
    }
    Keepalive(reply, pos, data) => {
      if pos < 0L {
        raise Invalid("position", 6)
      }
      head(out, 0, 3, if reply { 0x80 } else { 0 })
      out.write_int64_be(pos)
      out.write_bytesview(data)
    }
    MetadataPush(metadata) => {
      // METADATA_PUSH carries only metadata, with no 24-bit metadata length.
      check_size(6 + metadata.length(), 0xffffff)
      head(out, 0, 12, 0x100)
      out.write_bytesview(metadata)
    }
    Extension(id, t, skip, p) => {
      if t <= 0 {
        raise Invalid("extension_type", 6)
      }
      head(out, id, 63, metadata_flag(p) | (if skip { 0x200 } else { 0 }))
      out.write_int_be(t)
      write_content(out, p)
    }
    Failure(id, code, data) => {
      check_error(id, code)
      if !data.is_empty() && data[data.length() - 1] == 0 {
        raise Invalid("error_terminator", 10 + data.length() - 1)
      }
      head(out, id, 11, 0)
      out.write_int_be(code)
      out.write_bytesview(data)
    }
    Cancel(id) => head(out, id, 9, 0)
    RequestStream(id, n, p) => {
      if n <= 0 {
        raise Invalid("initial_request_n", 6)
      }
      head(out, id, 6, metadata_flag(p))
      out.write_int_be(n)
      write_content(out, p)
    }
    RequestChannel(id, n, p, last) => {
      if n <= 0 {
        raise Invalid("initial_request_n", 6)
      }
      head(out, id, 7, metadata_flag(p) | (if last { 0x40 } else { 0 }))
      out.write_int_be(n)
      write_content(out, p)
    }
    RequestN(id, n) => {
      if n <= 0 {
        raise Invalid("request_n", 6)
      }
      head(out, id, 8, 0)
      out.write_int_be(n)
    }
    FireAndForget(id, p) => {
      head(out, id, 5, metadata_flag(p))
      write_content(out, p)
    }
    RequestResponse(id, p) => {
      head(out, id, 4, metadata_flag(p))
      write_content(out, p)
    }
    Next(id, p, last) => {
      head(out, id, 10, metadata_flag(p) | (if last { 0x60 } else { 0x20 }))
      write_content(out, p)
    }
    Fragment(first) => {
      guard parts(first) is Some((_, _, false)) else {
        raise Invalid("fragment", 5)
      }
      let bytes = encode_frame(first)
      out.write_bytesview(bytes[:5])
      out.write_byte((bytes[5].to_int() | 0x80).to_byte())
      out.write_bytesview(bytes[6:])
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
  let tag = b[4].to_int() >> 2
  let flags = ((b[4].to_int() & 3) << 8) | b[5].to_int()
  // Accept late CANCEL/PAYLOAD on ID 0 so the session can ignore them.
  if id < 0 ||
    (
      id == 0 &&
      !connection_only(tag) &&
      tag != 9 &&
      tag != 10 &&
      tag != 11 &&
      tag != 63
    ) ||
    (id != 0 && connection_only(tag)) {
    raise Invalid("stream_id", 0)
  }
  // Flags not defined by the frame type are ignored. COMPLETE overrides FOLLOWS.
  let f : Frame = match tag {
    2 => {
      require(b, 6, 8, "lease")
      let ttl = read32(b, 6)
      let n = read32(b, 10)
      if ttl < 0 || n < 0 || ((flags & 0x100) == 0 && b.length() != 14) {
        raise Invalid("lease", 6)
      }
      Lease(
        ttl,
        n,
        if (flags & 0x100) != 0 {
          Some(b[14:].to_owned())
        } else {
          None
        },
      )
    }
    13 => {
      require(b, 6, 6, "resume")
      if read32(b, 6) != 0x10000 {
        raise Unsupported(13, 6)
      }
      let t = read_token(b, 10)
      let i = 12 + t.length()
      if b.length() != i + 16 {
        raise Invalid("resume_length", i)
      }
      Resume(t, position(b, i), position(b, i + 8))
    }
    14 => {
      if b.length() != 14 {
        raise Invalid("resume_ok", 6)
      }
      ResumeOk(position(b, 6))
    }
    1 => Setup(read_setup(b, flags))
    3 => {
      require(b, 6, 8, "position")
      let mut position = 0L
      for i in 6..<14 {
        position = (position << 8) | b[i].to_int().to_int64()
      }
      if position < 0L {
        raise Invalid("position", 6)
      }
      Keepalive((flags & 0x80) != 0, position, b[14:].to_owned())
    }
    12 => {
      if (flags & 0x100) == 0 {
        raise Invalid("metadata_flag", 4)
      }
      MetadataPush(b[6:].to_owned())
    }
    63 => {
      require(b, 6, 4, "extension_type")
      let t = read32(b, 6)
      if t <= 0 {
        raise Invalid("extension_type", 6)
      }
      Extension(id, t, (flags & 0x200) != 0, content(b, 10, flags))
    }
    11 => {
      require(b, 6, 4, "error_code")
      check_error(id, read32(b, 6))
      Failure(id, read32(b, 6), b[10:].to_owned())
    }
    9 => {
      if b.length() != 6 {
        raise Invalid("cancel_length", 6)
      }
      Cancel(id)
    }
    6 | 7 | 8 => {
      require(b, 6, 4, "request_n")
      let n = read32(b, 6)
      if n <= 0 {
        raise Invalid("request_n", 6)
      }
      if tag == 6 {
        RequestStream(id, n, content(b, 10, flags))
      } else if tag == 7 {
        RequestChannel(id, n, content(b, 10, flags), (flags & 0x40) != 0)
      } else if b.length() != 10 {
        raise Invalid("request_n_length", 10)
      } else {
        RequestN(id, n)
      }
    }
    5 => FireAndForget(id, content(b, 6, flags))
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
  if (flags & 0x80) != 0 && parts(f) is Some((_, _, false)) {
    Fragment(f)
  } else {
    f
  }
}

///|
fn check_error(id : Int32, code : Int32) -> Unit raise FrameError {
  let connection = (code >= 1 && code <= 4) || code == 0x101 || code == 0x102
  let stream = (code >= 0x201 && code <= 0x204) || code > 0x300 || code < -1
  if (id == 0 && !connection) || (id != 0 && !stream) {
    raise Invalid("error_scope", 6)
  }
}
