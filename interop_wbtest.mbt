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

///|
test "connection controls cannot acknowledge SETUP or bypass stream zero" {
  let (c, s) = pair()
  ignore(c.receive(Keepalive(false, 0L, b"")))
  assert_true(
    c.receive(Failure(0, 3, b"denied"))
    is [Deliver(Closed(3, _)), CloseTransport],
  )
  for
    body in [
      b"\x00\x00\x00\x00\x24\x00", b"\x00\x00\x00\x00\x28\x20", b"\x00\x00\x00\x00\x04\x00",
    ] {
    assert_true(s.receive_bytes(body).is_empty())
  }
  assert_true(s.is_open())
  let bad = { ..@wire.setup_params(), data_mime: b"text/plain\x00", }
  assert_true(
    (Some(@wire.encode_frame(Setup(bad))) catch { _ => None }) is None,
  )
  assert_true(
    (Some(@wire.encode_frame(Failure(1, 0x201, b"error\x00"))) catch {
      _ => None
    })
    is None,
  )
}

///|
test "connection close counts towards position and drains a fragmented request" {
  let c = client(params=@wire.setup_params(token=b"t"))
  let s = server()
  ignore(transfer(s, c.start(0L)))
  let first = @wire.Frame::Fragment(RequestResponse(1, @wire.payload(b"a")))
  ignore(s.receive(first))
  let finish = @wire.Frame::Failure(0, 0x102, b"")
  assert_true(s.receive(finish).is_empty())
  assert_eq(s.positions().1, 17L)
  assert_true(
    s.receive(Next(1, @wire.payload(b"b"), false)) is [Deliver(Requested(1, p))] &&
    p.data == b"ab",
  )
  assert_true(
    s.complete(1)
    is [Send(Complete(1)), Deliver(Closed(0x102, _)), CloseTransport],
  )
}

///|
test "resume restarts lease, blocks new traffic and finalizes a rejected client" {
  let c = client(params=@wire.setup_params(token=b"t", lease=true))
  let s = server()
  guard c.start(0L) is [Send(setup), Send(first)] &&
    s.receive(setup) is [Send(reply), ..] else {
    fail("setup")
  }
  ignore(c.receive(reply))
  ignore(s.receive(first))
  assert_true(c.suspend(1L) && s.suspend(1L))
  let req = c.begin_resume(2L)
  assert_true(
    (Some(c.request_response(@wire.payload(b"q"))) catch { _ => None }) is None,
  )
  guard s.restore(req, 2L) is [Send(ok), Send(grant)] &&
    c.restore(ok, 2L) is [Send(back)] else {
    fail("new leases")
  }
  for peer in [s, c] {
    assert_true(
      (Some(peer.request_response(@wire.payload(b"q"))) catch {
        NoLease => None
        e => raise e
      })
      is None,
    )
  }
  ignore(c.receive(grant))
  ignore(s.receive(back))
  ignore(transfer(s, c.request_response(@wire.payload(b"q")).1))
  assert_true(c.suspend(3L))
  ignore(c.begin_resume(4L))
  assert_true(
    c.restore(Failure(0, 4, b""), 5L) is [Deliver(Closed(4, _)), CloseTransport],
  )
  assert_true((Some(c.begin_resume(6L)) catch { _ => None }) is None)
}

///|
test "resumable connections count ignored wire frames and reject a second handshake" {
  let s = server()
  ignore(s.receive(Setup(@wire.setup_params(token=b"t"))))
  assert_true(s.receive_bytes(b"\x00\x00\x00\x00\x24\x00").is_empty())
  assert_true(s.receive_bytes(@wire.encode_frame(ResumeOk(1L))).is_empty())
  assert_eq(s.positions().1, 6L)
  assert_true(s.is_open())
  assert_true(
    s.receive_bytes(@wire.encode_frame(Resume(b"t", 1L, 0L)))
    is [Send(Failure(0, 0x101, _)), Deliver(Closed(0x101, _)), CloseTransport],
  )
  let restored = server()
  ignore(restored.receive(Setup(@wire.setup_params(token=b"t"))))
  assert_true(restored.suspend(1L))
  let handshake = @wire.Frame::Resume(b"t", 0L, 0L)
  assert_true(restored.restore(handshake, 2L) is [Send(ResumeOk(0L))])
  assert_true(restored.receive(handshake) is [Send(Failure(0, 0x101, _)), ..])
}

///|
test "metadata length overrun honors IGNORE without accepting the bad request" {
  let (_, s) = pair()
  assert_true(
    s.receive_bytes(b"\x00\x00\x00\x01\x13\x00\x00\x00\x02a").is_empty(),
  )
  assert_eq(s.active_count(), 0)
  assert_true(
    s.receive_bytes(b"\x00\x00\x00\x01\x11\x00\x00\x00\x02a")
    is [Send(Failure(0, 0x101, _)), Deliver(Closed(0x101, _)), CloseTransport],
  )
}

///|
test "setup and resume on business streams are invalid first frames" {
  for tag in [b"\x00\x00\x00\x01\x04\x00", b"\x00\x00\x00\x01\x34\x00"] {
    assert_true(
      server().receive_bytes(tag)
      is [Send(Failure(0, 1, _)), Deliver(Closed(1, _)), CloseTransport],
    )
  }
  for
    params in [
      @wire.setup_params(interval_ms=0),
      @wire.setup_params(lifetime_ms=0),
    ] {
    assert_true((Some(client(params~).start(0L)) catch { _ => None }) is None)
  }
}
