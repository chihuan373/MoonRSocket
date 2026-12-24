///|
#derive(Eq, Debug)
pub(all) struct SetupParams {
  token : Bytes?
  lease : Bool
  major : Int32
  minor : Int32
  interval_ms : Int32
  lifetime_ms : Int32
  metadata_mime : Bytes
  data_mime : Bytes
  initial : Payload
}

///|
pub fn setup_params(
  token? : Bytes,
  lease~ : Bool = false,
  interval_ms~ : Int32 = 20000,
  lifetime_ms~ : Int32 = 90000,
) -> SetupParams {
  {
    token,
    lease,
    major: 1,
    minor: 0,
    interval_ms,
    lifetime_ms,
    metadata_mime: b"application/octet-stream",
    data_mime: b"application/octet-stream",
    initial: payload(b""),
  }
}

///|
fn check_setup(s : SetupParams) -> Unit raise FrameError {
  if s.major < 0 || s.minor < 0 || s.major > 65535 || s.minor > 65535 {
    raise Invalid("version", 6)
  }
  if s.interval_ms <= 0 || s.lifetime_ms <= 0 {
    raise Invalid("timing", 10)
  }
  for mime in [s.metadata_mime, s.data_mime] {
    if mime.length() > 255 ||
      mime.length() == 0 ||
      mime.iter().any(fn(b) { b.to_int() == 0 || b.to_int() > 127 }) {
      raise Invalid("mime", 18)
    }
  }
}

///|
fn put_setup(out : @buffer.Buffer, s : SetupParams) -> Unit raise FrameError {
  check_setup(s)
  out.write_int_be((s.major << 16) | s.minor)
  out.write_int_be(s.interval_ms)
  out.write_int_be(s.lifetime_ms)
  if s.token is Some(t) {
    put_token(out, t)
  }
  for mime in [s.metadata_mime, s.data_mime] {
    out.write_byte(mime.length().to_byte())
    out.write_bytesview(mime)
  }
  write_content(out, s.initial)
}

///|
fn read_setup(b : Bytes, flags : Int32) -> SetupParams raise FrameError {
  require(b, 6, 13, "setup")
  let token = if (flags & 0x80) != 0 { Some(read_token(b, 18)) } else { None }
  let pos = match token {
    Some(t) => 20 + t.length()
    None => 18
  }
  require(b, pos, 1, "metadata_mime")
  let mid = pos + 1 + b[pos].to_int()
  require(b, mid, 1, "data_mime")
  let end = mid + 1 + b[mid].to_int()
  require(b, mid + 1, end - mid - 1, "data_mime")
  let s : SetupParams = {
    token,
    lease: (flags & 0x40) != 0,
    major: (b[6].to_int() << 8) | b[7].to_int(),
    minor: (b[8].to_int() << 8) | b[9].to_int(),
    interval_ms: read32(b, 10),
    lifetime_ms: read32(b, 14),
    metadata_mime: b[pos + 1:mid].to_owned(),
    data_mime: b[mid + 1:end].to_owned(),
    initial: content(b, end, flags),
  }
  check_setup(s)
  s
}
