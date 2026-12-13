///|
test "decode java 1.1.5 and re-encode byte for byte" {
  let cases : Array[(Bytes, @wire.Frame)] = [
    (
      b"\x00\x00\x00\x01\x10\x00ping",
      RequestResponse(1, @wire.payload(b"ping")),
    ),
    (
      b"\x00\x00\x00\x03\x11\x00\x00\x00\x00a",
      RequestResponse(3, @wire.payload(b"a", metadata=b"")),
    ),
    (
      b"\x00\x00\x00\x05\x11\x00\x00\x00\x02\x00\xff\x80",
      RequestResponse(5, @wire.payload(b"\x80", metadata=b"\x00\xff")),
    ),
    (b"\x00\x00\x00\x07\x10\x00", RequestResponse(7, @wire.payload(b""))),
    (b"\x00\x00\x00\x01\x28\x60pong", Next(1, @wire.payload(b"pong"), true)),
    (
      b"\x00\x00\x00\x03\x29\x60\x00\x00\x01m",
      Next(3, @wire.payload(b"", metadata=b"m"), true),
    ),
  ]
  for pair in cases {
    assert_true(@wire.decode_frame(pair.0) == pair.1)
    assert_eq(@wire.encode_frame(pair.1), pair.0)
  }
}

///|
test "reject malformed lengths and truncated metadata" {
  for
    b in [
      b"", b"\x00\x00\x00\x01\x11\x00\x01", b"\x00\x00\x00\x01\x11\x00\x00\x00\x04a",
      b"\x00\x00\x00\x01\x28\x00",
    ] {
    assert_true((Some(@wire.decode_frame(b)) catch { _ => None }) is None)
  }
  assert_true(
    (Some(@wire.encode_frame(Complete(0))) catch { _ => None }) is None,
  )
}
