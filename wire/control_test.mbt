///|
test "setup version halves cannot alias each other by truncation" {
  let base = @wire.setup_params()
  for s in [{ ..base, major: 65536, }, { ..base, minor: -1, }] {
    bad_output(Setup(s), Invalid("version", 6))
  }
}

///|
test "ASCII MIME length uses an unsigned octet" {
  let base = @wire.setup_params()
  let s = { ..base, metadata_mime: Bytes::make(255, b'm'), data_mime: b"x", }
  let b = @wire.encode_frame(Setup(s))
  assert_eq(b[18].to_int(), 255)
  assert_true(@wire.decode_frame(b) == Setup(s))
  bad_output(
    Setup({ ..s, data_mime: Bytes::make(256, b'x'), }),
    Invalid("mime", 18),
  )
}

///|
test "empty and non-ASCII MIME names fail validation on input" {
  let prefix = b"\x00\x00\x00\x00\x04\x00\x00\x01\x00\x00\x00\x00\x00\x01\x00\x00\x00\x02"
  for tail in [b"\x00\x01x", b"\x01x\x01\xff"] {
    bad_body(prefix + tail, Invalid("mime", 18))
  }
}

///|
test "SETUP optional fields coexist without shifting either MIME or initial payload" {
  let s = {
    ..@wire.setup_params(
      token=b"\x00t",
      lease=true,
      interval_ms=1,
      lifetime_ms=2,
    ),
    data_mime: b"d",
    metadata_mime: b"m",
    initial: @wire.payload(b"ab", metadata=b"c"),
  }
  exact_packet(
    Setup(s),
    b"\x00\x00\x00\x00\x05\xc0\x00\x01\x00\x00\x00\x00\x00\x01\x00\x00\x00\x02\x00\x02\x00t\x01m\x01d\x00\x00\x01cab",
  )
}

///|
test "SETUP must distinguish missing token length from a short token" {
  let h = b"\x00\x00\x00\x00\x04\x80\x00\x01\x00\x00\x00\x00\x00\x01\x00\x00\x00\x02"
  bad_body(h + b"\x01", Truncated("token length", 18))
  bad_body(h + b"\x00\x03ab", Truncated("token", 20))
}

///|
test "resume token at unsigned 16 bit limit preserves following positions" {
  let t = Bytes::make(65535, b'\xff')
  let f = @wire.Frame::Resume(t, 123L, 45L)
  let body = @wire.encode_frame(f)
  assert_eq(body[10:12].to_owned(), b"\xff\xff")
  assert_true(@wire.decode_frame(body) == f)
  bad_output(Resume(t + b"x", 0L, 0L), Invalid("token", 10))
}

///|
test "empty negotiated token differs from disabled resumption" {
  bad_output(Setup(@wire.setup_params(token=b"")), Invalid("token", 18))
  bad_body(
    b"\x00\x00\x00\x00\x34\x00\x00\x01\x00\x00\x00\x00",
    Invalid("token", 10),
  )
}

///|
test "RESUME rejects an unsupported version before reading the token" {
  bad_body(
    b"\x00\x00\x00\x00\x34\x00\x00\x01\x00\x01\x00\x01",
    Unsupported(13, 6),
  )
}

///|
test "resume positions use all 63 bits and cannot be signed" {
  exact_packet(
    ResumeOk(9223372036854775807L),
    b"\x00\x00\x00\x00\x38\x00\x7f\xff\xff\xff\xff\xff\xff\xff",
  )
  bad_body(
    b"\x00\x00\x00\x00\x38\x00\x80\x00\x00\x00\x00\x00\x00\x00",
    Invalid("position", 6),
  )
  bad_output(Resume(b"x", 0L, -1L), Invalid("position", 21))
}

///|
test "fixed resume tails cannot absorb extra bytes as data" {
  bad_body(@wire.encode_frame(ResumeOk(0L)) + b"x", Invalid("resume_ok", 6))
  bad_body(
    @wire.encode_frame(Resume(b"xx", 0L, 0L)) + b"x",
    Invalid("resume_length", 14),
  )
}

///|
test "heartbeat position rejects the reserved sign bit in both directions" {
  bad_body(
    b"\x00\x00\x00\x00\x0c\x80\x80\x00\x00\x00\x00\x00\x00\x00",
    Invalid("position", 6),
  )
  bad_output(Keepalive(false, -1L, b""), Invalid("position", 6))
}

///|
test "heartbeat echoes binary data after a full-width position" {
  exact_packet(
    Keepalive(false, 4294967296L, b"\xff\x00"),
    b"\x00\x00\x00\x00\x0c\x00\x00\x00\x00\x01\x00\x00\x00\x00\xff\x00",
  )
}

///|
test "lease metadata is the entire suffix even if it resembles a length" {
  exact_packet(
    Lease(5, 6, Some(b"\x00\x00\x01ab")),
    b"\x00\x00\x00\x00\x09\x00\x00\x00\x00\x05\x00\x00\x00\x06\x00\x00\x01ab",
  )
  bad_body(@wire.encode_frame(Lease(5, 6, None)) + b"x", Invalid("lease", 6))
}

///|
test "lease pause and signed overflow are distinct" {
  exact_packet(
    Lease(0, 0, Some(b"")),
    b"\x00\x00\x00\x00\x09\x00" + Bytes::make(8, b'\x00'),
  )
  bad_output(Lease(-1, 1, None), Invalid("lease", 6))
  bad_output(Lease(1, -1, None), Invalid("lease", 6))
}
