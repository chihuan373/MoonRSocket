///|
fn pair() -> (Session, Session) raise {
  let c = client(params=@wire.setup_params(interval_ms=10, lifetime_ms=30))
  let s = server()
  guard c.start(0L) is [Send(setup)] else { fail("missing setup") }
  assert_true(s.receive_bytes(@wire.encode_frame(setup)) is [Deliver(Ready(_))])
  (c, s)
}

///|
test "setup no ack, controlled heartbeat and timeout" {
  let (c, s) = pair()
  assert_true(c.tick(9L).is_empty())
  guard c.tick(10L) is [Send(ping)] else { fail("heartbeat") }
  ignore(s.tick(10L))
  guard s.receive_bytes(@wire.encode_frame(ping)) is [Send(pong)] else {
    fail("pong")
  }
  assert_true(c.receive(pong).is_empty())
  assert_true(
    c.receive(Keepalive(true, 0L, b"id")) is [Send(Keepalive(false, 0L, b"id"))],
  )
  assert_true((Some(c.tick(9L)) catch { _ => None }) is None)
  assert_true(c.tick(39L) is [Send(Keepalive(true, _, _))])
  assert_true(
    c.tick(40L)
    is [Send(Failure(0, 0x101, _)), Deliver(Closed(_, _)), CloseTransport],
  )
  assert_true(c.close().is_empty() && c.tick(41L).is_empty())
  assert_true(s.tick(40L) is [Send(_), Deliver(_), CloseTransport])
}

///|
test "reject incompatible setup and wrong first frame" {
  let bad = { ..@wire.setup_params(), major: 2, }
  assert_true(
    server().receive_bytes(@wire.encode_frame(Setup(bad)))
    is [Send(Failure(0, 2, _)), ..],
  )
  assert_true(server().receive(Complete(1)) is [Send(Failure(0, 1, _)), ..])
  assert_true(
    server().receive_bytes(b"\x00\x00\x00\x00\x04\x80")
    is [Send(Failure(0, 1, _)), ..],
  )
  assert_true((Some(client(params=bad).start(0L)) catch { _ => None }) is None)
}

///|
test "retain MIME, initial data, heartbeat and error fields" {
  let s = {
    ..@wire.setup_params(),
    metadata_mime: b"text/plain",
    initial: @wire.payload(b"x", metadata=b""),
  }
  let frames : Array[@wire.Frame] = [
    Setup(s),
    Keepalive(true, 4294967299L, b"ping"),
    Failure(0, 1, b"bad"),
  ]
  for frame in frames {
    assert_true(@wire.decode_frame(@wire.encode_frame(frame)) == frame)
  }
  let (client, server) = pair()
  assert_true(server.receive(Setup(s)).is_empty())
  assert_true(server.receive_bytes(b"\x00\x00\x00\x01\xfe\x00").is_empty())
  assert_true(
    client.receive(Failure(0, 0x101, b"x"))
    is [Deliver(Closed(0x101, b"x")), CloseTransport],
  )
  assert_true(
    server.receive_bytes(b"\x00\x00\x00\x00\x0c\x00")
    is [Send(Failure(0, 0x101, _)), ..],
  )
}
