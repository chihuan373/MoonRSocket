///|
test "invalid connection budgets are rejected before any session is created" {
  for cap in [5, 0x1000000] {
    assert_true(
      (Ok(limits(max_frame=cap)) catch { e => Err(e) }) is Err(BadConfig),
    )
  }
  assert_true(
    (Ok(limits(max_streams=0)) catch { e => Err(e) }) is Err(BadConfig),
  )
  assert_true(
    (Ok(limits(max_message=0)) catch { e => Err(e) }) is Err(BadConfig),
  )
  assert_true(
    (Ok(limits(max_reassembly=0)) catch { e => Err(e) }) is Err(BadConfig),
  )
  assert_true(
    (Ok(limits(max_pending=16)) catch { e => Err(e) }) is Err(BadConfig),
  )
  assert_eq(limits(max_pending=17).max_pending, 17)
}

///|
test "negative start time leaves the original handshake available" {
  let c = client()
  assert_true((Ok(c.start(-1L)) catch { e => Err(e) }) is Err(BadClock))
  assert_true(c.start(0L) is [Send(Setup(_))])
}

///|
test "starting twice cannot reset the live id sequence" {
  let (c, _) = pair()
  ignore(c.request_response(@wire.payload(b"a")))
  assert_true((Ok(c.start(20L)) catch { e => Err(e) }) is Err(BadState))
  assert_eq(c.request_response(@wire.payload(b"b")).0, 3)
  assert_eq(c.active_count(), 2)
}

///|
test "server cannot initiate SETUP but accepts it after a rejected local start" {
  let s = server()
  assert_true((Ok(s.start(0L)) catch { e => Err(e) }) is Err(BadState))
  assert_true(s.receive(Setup(@wire.setup_params())) is [Deliver(Ready(_))])
}

///|
test "no business frame can be emitted before handshake" {
  let c = client()
  assert_true(
    (Ok(c.request_response(@wire.payload(b"q"))) catch { e => Err(e) })
    is Err(BadState),
  )
  assert_true((Ok(c.request_n(1, 2)) catch { e => Err(e) }) is Err(BadState))
  assert_true((Ok(c.drain()) catch { e => Err(e) }) is Err(BadState))
  ignore(c.start(1L))
  assert_eq(c.request_stream(@wire.payload(b""), 1).0, 1)
}

///|
test "SETUP is not fragmented when the local frame cap is too small" {
  let c = client(limits=limits(max_frame=32))
  assert_true((Ok(c.start(0L)) catch { e => Err(e) }) is Err(InvalidPayload))
  assert_false(c.is_open())
  assert_eq(c.positions(), (0L, 0L, 0L))
}

///|
test "SETUP write budget accounts for the three byte envelope" {
  let n = @wire.encode_frame(Setup(@wire.setup_params())).length()
  let blocked = client(limits=limits(max_pending=n + 2))
  assert_true((Ok(blocked.start(0L)) catch { e => Err(e) }) is Err(WouldBlock))
  assert_false(blocked.is_open())
  let exact = client(limits=limits(max_pending=n + 3))
  assert_true(exact.start(0L) is [Send(Setup(_))])
}

///|
test "invalid typed SETUP is rejected before Ready" {
  let s = server()
  assert_true(
    s.receive(Setup(@wire.setup_params(token=b"")))
    is [Send(Failure(0, 1, _)), Deliver(Closed(1, _)), CloseTransport],
  )
  assert_true(s.receive(Setup(@wire.setup_params())).is_empty())
}

///|
test "client cannot accept another endpoint as connection initiator" {
  let c = client()
  assert_true(
    c.receive(Setup(@wire.setup_params())) is [Send(Failure(0, 1, _)), ..],
  )
  assert_true(c.is_closed())
}

///|
test "IGNORE cannot bypass the first frame requirement" {
  let s = server()
  assert_true(
    s.receive_bytes(b"\x00\x00\x00\x01\x7e\x00") is [Send(Failure(0, 1, _)), ..],
  )
  assert_true(s.is_closed())
}

///|
test "an unknown ignorable frame preserves an outstanding rpc" {
  let (c, _) = pair()
  ignore(c.request_response(@wire.payload(b"q")))
  assert_eq(c.receive_bytes(b"\x00\x00\x00\x01\x7e\x00"), [])
  assert_true(c.receive(Complete(1)) is [Deliver(Completed(1))])
}

///|
test "mandatory unknown type ends every stream exactly once" {
  let (c, _) = pair()
  ignore(c.request_stream(@wire.payload(b"a"), 1))
  ignore(c.request_response(@wire.payload(b"b")))
  let b = b"\x00\x00\x00\x01\x7c\x00"
  assert_true(
    c.receive_bytes(b)
    is [Send(Failure(0, 0x101, _)), Deliver(Closed(0x101, _)), CloseTransport],
  )
  assert_eq(c.active_count(), 0)
  assert_eq(c.receive_bytes(b), [])
}

///|
test "peer initiated request implicitly confirms setup without an acknowledgement" {
  let (c, _) = pair()
  ignore(c.receive(RequestResponse(2, @wire.payload(b"r"))))
  assert_true(c.receive(Failure(0, 3, b"late")).is_empty())
  assert_true(c.complete(2) is [Send(Complete(2))])
}

///|
test "connection metadata alone cannot confirm setup" {
  let (c, _) = pair()
  assert_true(c.receive(MetadataPush(b"v")) is [Deliver(MetadataPushed(_))])
  assert_true(
    c.receive(Failure(0, 1, b"bad")) is [Deliver(Closed(1, _)), CloseTransport],
  )
}

///|
test "server heartbeat deadline starts when setup arrives" {
  let s = server()
  ignore(s.tick(90000L))
  ignore(s.receive(Setup(@wire.setup_params(lifetime_ms=12))))
  assert_eq(s.next_wakeup_ms(), 12)
  assert_eq(s.tick(90011L), [])
  assert_eq(s.next_wakeup_ms(), 1)
  assert_true(s.tick(90012L) is [Send(Failure(0, 0x101, _)), ..])
}

///|
test "wakeup picks the shorter deadline and caps long idle reads" {
  let c = client(
    params=@wire.setup_params(interval_ms=120000, lifetime_ms=80000),
  )
  assert_eq(c.next_wakeup_ms(), 60000)
  ignore(c.start(0L))
  assert_eq(c.next_wakeup_ms(), 60000)
  assert_eq(c.tick(70000L), [])
  assert_eq(c.next_wakeup_ms(), 10000)
}

///|
test "missed ping intervals collapse to a single request without timer drift on repeated ticks" {
  let (c, _) = pair()
  assert_true(c.tick(22L) is [Send(Keepalive(true, _, _))])
  assert_eq(c.tick(22L), [])
  ignore(c.receive(Keepalive(false, 0L, b"")))
  assert_eq(c.next_wakeup_ms(), 10)
  assert_true(c.tick(32L) is [Send(Keepalive(true, _, _))])
}

///|
test "timeout wins when ping and expiry fall on the same tick" {
  let c = client(params=@wire.setup_params(interval_ms=10, lifetime_ms=10))
  ignore(c.start(7L))
  assert_true(
    c.tick(17L)
    is [Send(Failure(0, 0x101, _)), Deliver(Closed(0x101, _)), CloseTransport],
  )
}

///|
test "graceful close on an idle endpoint flushes its control before close" {
  let (c, s) = pair()
  assert_true(
    c.drain()
    is [Send(Failure(0, 0x102, _)), Deliver(Closed(0x102, _)), CloseTransport],
  )
  assert_true(
    s.receive(Failure(0, 0x102, b"done"))
    is [Deliver(Closed(0x102, b"done")), CloseTransport],
  )
}

///|
test "drain rejects new work while a previous stream can still complete" {
  let (c, s) = pair()
  let p = @wire.payload(b"q")
  ignore(transfer(s, c.request_response(p).1))
  ignore(s.drain())
  assert_true((Ok(s.drain()) catch { e => Err(e) }) is Err(BadState))
  assert_true(s.receive(RequestStream(3, 1, p)) is [Send(Failure(3, 0x202, _))])
  assert_true(
    s.try_next(1, p)
    is [Send(Next(1, _, true)), Deliver(Closed(0x102, _)), CloseTransport],
  )
}

///|
test "crossing graceful closes wait for the final local cancellation" {
  let (c, s) = pair()
  ignore(transfer(s, c.request_stream(@wire.payload(b""), 1).1))
  let ca = c.drain()
  let sa = s.drain()
  assert_eq(transfer(c, sa), [])
  assert_eq(transfer(s, ca), [])
  assert_true(
    c.cancel(1) is [Send(Cancel(1)), Deliver(Closed(0x102, _)), CloseTransport],
  )
  assert_true(
    s.receive(Cancel(1))
    is [Deliver(Cancelled(1)), Deliver(Closed(0x102, _)), CloseTransport],
  )
}

///|
test "fatal connection error preempts drain and releases partial input" {
  let (_, s) = pair()
  ignore(s.receive(Fragment(RequestResponse(1, @wire.payload(b"x")))))
  ignore(s.drain())
  assert_true(
    s.receive(Failure(0, 0x101, b"stop"))
    is [Deliver(Closed(0x101, b"stop")), CloseTransport],
  )
  assert_eq(s.buffered_bytes(), 0)
}

///|
test "local drain exits after the final outstanding application failure" {
  let (_, s) = pair()
  ignore(s.receive(RequestResponse(1, @wire.payload(b"x"))))
  ignore(s.drain())
  assert_true(
    s.fail(1, b"no")
    is [Send(Failure(1, 0x201, _)), Deliver(Closed(0x102, _)), CloseTransport],
  )
}

///|
test "largest server id can finish after new streams are exhausted" {
  let (_, s) = pair()
  s.next_id = 2147483646L
  let p = @wire.payload(b"n")
  assert_eq(s.request_response(p).0, 2147483646)
  assert_true(
    (Ok(s.fire_and_forget(p)) catch { e => Err(e) }) is Err(IdExhausted),
  )
  assert_true(s.receive(Complete(2147483646)) is [Deliver(Completed(_))])
}

///|
test "wrapping peer skips a still occupied maximum id on the next cycle" {
  let (_, s) = pair()
  let p = @wire.payload(b"n")
  ignore(s.receive(RequestResponse(2147483647, p)))
  ignore(s.receive(FireAndForget(1, p)))
  ignore(s.receive(FireAndForget(2147483645, p)))
  assert_true(s.receive(RequestResponse(1, p)) is [Deliver(Requested(1, _))])
  assert_eq(s.active_count(), 2)
}
