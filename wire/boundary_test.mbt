///|
fn bad_body(b : Bytes, expected : @wire.FrameError) -> Unit raise {
  guard (Ok(@wire.decode_frame(b)) catch { e => Err(e) }) is Err(err) else {
    fail("decoded malformed body")
  }
  assert_true(err == expected)
}

///|
fn bad_output(f : @wire.Frame, expected : @wire.FrameError) -> Unit raise {
  guard (Ok(@wire.encode_frame(f)) catch { e => Err(e) }) is Err(err) else {
    fail("encoded invalid frame")
  }
  assert_true(err == expected)
}

///|
fn exact_packet(f : @wire.Frame, body : Bytes) -> Unit raise {
  assert_eq(@wire.encode_frame(f), body)
  assert_true(@wire.decode_frame(body) == f)
}

///|
test "reserved high stream bit is never a negative application id" {
  bad_body(b"\x80\x00\x00\x01\x24\x00", Invalid("stream_id", 0))
  bad_output(Cancel(-1), Invalid("stream_id", 0))
}

///|
test "unknown frame type keeps the original tag for extension dispatch" {
  bad_body(b"\x00\x00\x00\x03\x7f\x00", Unsupported(31, 4))
}

///|
test "highest legal stream and demand preserve all 31 bits" {
  exact_packet(
    RequestN(2147483647, 2147483647),
    b"\x7f\xff\xff\xff\x20\x00\x7f\xff\xff\xff",
  )
}

///|
test "business requests never borrow stream zero" {
  bad_output(RequestResponse(0, @wire.payload(b"")), Invalid("stream_id", 0))
  bad_body(b"\x00\x00\x00\x00\x14\x00", Invalid("stream_id", 0))
}

///|
test "reserved flags are discarded while canonicalizing a stream opener" {
  let f = @wire.decode_frame(b"\x00\x00\x00\x01\x18\x7f\x00\x00\x00\x01x")
  assert_eq(@wire.encode_frame(f), b"\x00\x00\x00\x01\x18\x00\x00\x00\x00\x01x")
}

///|
test "invalid grants are rejected before emitting any interaction header" {
  let p = @wire.payload(b"")
  for n in [0, -1] {
    bad_output(RequestStream(1, n, p), Invalid("initial_request_n", 6))
    bad_output(RequestChannel(1, n, p, false), Invalid("initial_request_n", 6))
    bad_output(RequestN(1, n), Invalid("request_n", 6))
  }
}

///|
test "fixed-width controls reject smuggled trailing data" {
  bad_body(b"\x00\x00\x00\x01\x24\x00x", Invalid("cancel_length", 6))
  bad_body(
    b"\x00\x00\x00\x01\x20\x00\x00\x00\x00\x01x",
    Invalid("request_n_length", 10),
  )
}

///|
test "completion without NEXT cannot carry metadata or data" {
  bad_body(b"\x00\x00\x00\x01\x29\x40\x00\x00\x00", Invalid("payload_flags", 5))
  bad_body(b"\x00\x00\x00\x01\x28\x40x", Invalid("payload_flags", 5))
}

///|
test "empty NEXT plus COMPLETE is distinct from bare completion" {
  exact_packet(Next(5, @wire.payload(b""), true), b"\x00\x00\x00\x05\x28\x60")
  exact_packet(Complete(5), b"\x00\x00\x00\x05\x28\x40")
}

///|
test "metadata truncation reports the start of the field after the channel demand" {
  bad_body(
    b"\x00\x00\x00\x03\x1d\x00\x00\x00\x00\x01\x00\x00",
    Truncated("metadata_length", 10),
  )
  bad_body(
    b"\x00\x00\x00\x03\x1d\x00\x00\x00\x00\x01\x00\x00\x04abc",
    Truncated("metadata", 13),
  )
}

///|
test "frame budget includes the metadata header even for empty metadata" {
  let data = Bytes::make(0xffffff - 8, b'x')
  bad_output(
    Next(1, @wire.payload(data, metadata=b""), false),
    TooLarge(data.length(), 0xffffff - 9),
  )
}

///|
test "unrepresentable metadata length cannot wrap to empty" {
  let m = Bytes::make(0x1000000, b'm')
  bad_output(
    FireAndForget(1, @wire.payload(b"", metadata=m)),
    TooLarge(0x1000000, 0xffffff),
  )
}

///|
test "application error range includes high unsigned values but excludes reserved codes" {
  exact_packet(
    Failure(1, -2, b"e"),
    b"\x00\x00\x00\x01\x2c\x00\xff\xff\xff\xfee",
  )
  exact_packet(
    Failure(1, 0x301, b""),
    b"\x00\x00\x00\x01\x2c\x00\x00\x00\x03\x01",
  )
  for code in [0x300, -1] {
    bad_output(Failure(1, code, b""), Invalid("error_scope", 6))
  }
}

///|
test "truncated ERROR must not reinterpret a partial code as application data" {
  bad_body(b"\x00\x00\x00\x01\x2c\x00\x00\x00\x02", Truncated("error_code", 6))
}

///|
test "extension keeps its four byte type before metadata length and data" {
  exact_packet(
    Extension(0, 0x1020304, true, @wire.payload(b"d", metadata=b"m")),
    b"\x00\x00\x00\x00\xff\x00\x01\x02\x03\x04\x00\x00\x01md",
  )
}

///|
test "truncated extension type is distinct from an invalid signed value" {
  bad_body(b"\x00\x00\x00\x01\xfc\x00\x01", Truncated("extension_type", 6))
  bad_body(
    b"\x00\x00\x00\x01\xfc\x00\x80\x00\x00\x00",
    Invalid("extension_type", 6),
  )
}
