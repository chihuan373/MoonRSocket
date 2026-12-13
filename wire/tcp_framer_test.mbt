///|
test "all binary splits, concatenation and bytewise delivery" {
  let expected = [
    @wire.encode_frame(RequestResponse(1, @wire.payload(b"ping"))),
    @wire.encode_frame(Complete(1)),
  ]
  let bytes = @wire.wrap(expected[0]) + @wire.wrap(expected[1])
  for i in 0..<=bytes.length() {
    let f = @wire.TcpFramer::new()
    let a = f.feed(bytes[:i])
    a.append(f.feed(bytes[i:]))
    f.finish()
    assert_eq(a, expected)
  }
  let f = @wire.TcpFramer::new()
  let got = []
  for i in 0..<bytes.length() {
    got.append(f.feed(bytes[i:i + 1]))
  }
  f.finish()
  assert_eq(got, expected)
}

///|
test "reject bad lengths before body and poison framer" {
  for prefix in [b"\x00\x00\x05", b"\x00\x00\x07", b"\xff\xff\xff"] {
    let f = @wire.TcpFramer::new(max_frame=6)
    assert_true((Some(f.feed(prefix)) catch { _ => None }) is None)
    assert_true((Some(f.feed(b"")) catch { _ => None }) is None)
  }
}

///|
test "report incomplete body even if only the length was received" {
  for fragment in [b"\x00", b"\x00\x00", b"\x00\x00\x06", b"\x00\x00\x06abc"] {
    let f = @wire.TcpFramer::new()
    assert_eq(f.feed(fragment), [])
    assert_true((Some(f.finish()) catch { _ => None }) is None)
  }
}

///|
test "24 bit lengths exceed one byte" {
  let b = Bytes::from_array(Array::make(65539, b'x'))
  let packet = @wire.wrap(b)
  assert_eq(packet[:3].to_owned(), b"\x01\x00\x03")
  assert_eq(@wire.TcpFramer::new().feed(packet), [b])
}
