///|
test "protocol handling the unexpected: implicit unary complete and ignored controls" {
  let (c, s) = pair()
  let p = @wire.payload(b"x")
  ignore(transfer(s, c.request_response(p).1))
  assert_true(
    c.receive(Next(1, p, false)) is [Deliver(Next(1, _)), Deliver(Completed(1))],
  )
  assert_true(c.receive(Failure(0, 1, b"late")).is_empty())
  assert_true(s.receive(Failure(0, 2, b"bad")).is_empty())
  assert_true(c.receive_bytes(b"\x00\x00\x00\x01\x30\x00").is_empty())
  assert_true(c.receive_bytes(b"\x00\x00\x00\x00\x04\x00").is_empty())
  assert_true(c.is_open() && s.is_open())
  let rejected = client()
  ignore(rejected.start(0L))
  assert_true(
    rejected.receive(Failure(0, 2, b"unsupported"))
    is [Deliver(Closed(2, _)), CloseTransport],
  )
}

///|
test "do not deliver a fragment; tolerate reserved or overridden flags" {
  let (c, _) = pair()
  let p = @wire.payload(b"x")
  ignore(c.request_stream(p, 2))
  assert_true(
    c.receive_bytes(b"\x00\x00\x00\x01\x28\xe0x")
    is [Deliver(Next(1, _)), Deliver(Completed(1))],
  )
  assert_true(@wire.decode_frame(b"\x00\x00\x00\x01\x24\x80") is Cancel(1))
  ignore(c.request_stream(p, 2))
  assert_true(c.receive_bytes(b"\x00\x00\x00\x03\x28\xa0x").is_empty())
  assert_eq(c.buffered_bytes(), 1)
  assert_true(
    c.receive_bytes(b"\x00\x00\x00\x03\x28\x60y")
    is [Deliver(Next(3, item)), Deliver(Completed(3))] &&
    item.data == b"xy",
  )
  assert_eq(c.active_count(), 0)
}

///|
test "zero demand on the wire and invalid setup lengths" {
  for
    b in [
      b"\x00\x00\x00\x01\x20\x00\x00\x00\x00\x00", b"\x00\x00\x00\x01\x18\x00\x80\x00\x00\x00",
      b"\x00\x00\x00\x00\x04\x00\x00\x01\x00\x00",
    ] {
    assert_true((Some(@wire.decode_frame(b)) catch { _ => None }) is None)
  }
}

///|
test "every truncated prefix of setup before the last MIME byte is rejected" {
  let body = @wire.encode_frame(Setup(@wire.setup_params()))
  for i in 0..<body.length() {
    assert_true(
      (Some(@wire.decode_frame(body[:i].to_owned())) catch { _ => None })
      is None,
    )
  }
}

///|
test "unrecognized EXT uses IGNORE and validates extended type" {
  let (c, _) = pair()
  let p = @wire.payload(b"x", metadata=b"")
  for id in [0, 1] {
    let f = @wire.Frame::Extension(id, 42, true, p)
    let b = @wire.encode_frame(f)
    assert_true(@wire.decode_frame(b) == f)
    assert_true(c.receive_bytes(b).is_empty())
  }
  assert_true(
    (Some(@wire.encode_frame(Extension(1, 0, false, p))) catch { _ => None })
    is None,
  )
  assert_true(
    c.receive(Extension(0, 1, false, p)) is [Send(Failure(0, 0x101, _)), ..],
  )
}

///|
test "connection close drains outstanding requests, error scopes are disjoint" {
  let (c, s) = pair()
  let p = @wire.payload(b"x")
  ignore(transfer(s, c.request_response(p).1))
  assert_true(transfer(c, s.drain()).is_empty())
  assert_true((Some(c.request_response(p)) catch { _ => None }) is None)
  assert_true(
    s.complete(1)
    is [Send(Complete(1)), Deliver(Closed(0x102, _)), CloseTransport],
  )
  assert_true(
    c.receive(Complete(1))
    is [Deliver(Completed(1)), Deliver(Closed(0x102, _)), CloseTransport],
  )
  for
    f in [
      @wire.Frame::Failure(0, 0x201, b""),
      Failure(1, 0x101, b""),
      Failure(1, 0, b""),
    ] {
    assert_true((Some(@wire.encode_frame(f)) catch { _ => None }) is None)
  }
}
