///|
fn leased_pair() -> (Session, Session) raise {
  let c = client(params=@wire.setup_params(lease=true))
  let s = server()
  guard c.start(0L) is [Send(setup), Send(client_grant)] &&
    s.receive(setup) is [Send(server_grant), Deliver(Ready(_))] else {
    fail("missing initial leases")
  }
  ignore(s.receive(client_grant))
  ignore(c.receive(server_grant))
  (c, s)
}

///|
test "unsolicited LEASE cannot turn on enforcement mid-session" {
  let (c, s) = pair()
  assert_eq(c.receive(Lease(10, 0, None)), [])
  assert_true((Ok(s.lease(1, 1)) catch { e => Err(e) }) is Err(BadState))
  assert_true(
    transfer(s, c.request_response(@wire.payload(b"q")).1)
    is [Deliver(Requested(1, _))],
  )
}

///|
test "independent initial leases reflect different endpoint capacity" {
  let c = client(
    params=@wire.setup_params(lease=true),
    limits=limits(max_streams=2),
  )
  let s = server(limits=limits(max_streams=5))
  guard c.start(1L) is [Send(setup), Send(Lease(60000, 2, None))] else {
    fail("client budget")
  }
  assert_true(
    s.receive(setup) is [Send(Lease(60000, 5, None)), Deliver(Ready(_))],
  )
}

///|
test "a replacement with fewer permits discards the unused balance" {
  let (c, s) = leased_pair()
  ignore(transfer(c, s.lease(100, 5)))
  ignore(transfer(c, s.lease(3, 1)))
  let p = @wire.payload(b"q")
  ignore(transfer(s, c.fire_and_forget(p).1))
  assert_true(
    (Ok(c.request_stream(p, 1)) catch { e => Err(e) }) is Err(NoLease),
  )
  assert_eq(s.request_stream(p, 1).0, 2)
}

///|
test "zero TTL immediately pauses traffic even with a nonzero allowance" {
  let (c, s) = leased_pair()
  ignore(transfer(c, s.lease(0, 2)))
  assert_true(
    (Ok(c.request_response(@wire.payload(b"q"))) catch { e => Err(e) })
    is Err(NoLease),
  )
  assert_true(
    s.receive(FireAndForget(1, @wire.payload(b"q")))
    is [Send(Failure(1, 0x202, _))],
  )
}

///|
test "requester measures TTL from receipt instead of connection start" {
  let (c, s) = leased_pair()
  let offer = s.lease(10, 2)
  ignore(c.tick(200L))
  ignore(transfer(c, offer))
  ignore(c.tick(209L))
  ignore(c.fire_and_forget(@wire.payload(b"q")))
  ignore(c.tick(210L))
  assert_true(
    (Ok(c.fire_and_forget(@wire.payload(b"q"))) catch { e => Err(e) })
    is Err(NoLease),
  )
}

///|
test "expiry on the responder rejects a delayed opener without leaking a slot" {
  let (c, s) = leased_pair()
  ignore(transfer(c, s.lease(5, 1)))
  let req = c.request_response(@wire.payload(b"q")).1
  ignore(s.tick(5L))
  let rejection = transfer(s, req)
  assert_true(transfer(c, rejection) is [Deliver(Failed(1, 0x202, _))])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}

///|
test "renewal does not cancel a channel already admitted" {
  let (c, s) = leased_pair()
  let p = @wire.payload(b"q")
  guard transfer(s, c.request_channel(p, 1).1) is [Send(grant), ..] else {
    fail("grant")
  }
  ignore(c.receive(grant))
  ignore(transfer(c, s.lease(10, 0)))
  assert_true(transfer(s, c.try_next(1, p)) is [Deliver(Next(1, _))])
  assert_true(transfer(c, s.try_next(1, p)) is [Deliver(Next(1, _))])
  assert_true((Ok(c.fire_and_forget(p)) catch { e => Err(e) }) is Err(NoLease))
}

///|
test "invalid local renewal cannot revoke the previously accepted lease" {
  let (_, s) = leased_pair()
  ignore(s.lease(30, 1))
  assert_true((Ok(s.lease(-1, 1)) catch { e => Err(e) }) is Err(InvalidPayload))
  assert_true(
    s.receive(RequestResponse(1, @wire.payload(b"q")))
    is [Deliver(Requested(1, _))],
  )
}

///|
test "fragmented opener reserves a permit once and survives expiry between pieces" {
  let (_, s) = leased_pair()
  ignore(s.lease(3, 1))
  let p = @wire.payload(b"q")
  ignore(s.receive(Fragment(RequestStream(1, 3, p))))
  assert_true(s.receive(RequestResponse(3, p)) is [Send(Failure(3, 0x202, _))])
  ignore(s.tick(3L))
  assert_true(s.receive(Next(1, p, false)) is [Deliver(Subscribed(1, 3, _))])
}

///|
test "cancelling an in-flight opener does not refund a consumed permit" {
  let (_, s) = leased_pair()
  ignore(s.lease(10, 1))
  let p = @wire.payload(b"q")
  ignore(s.receive(Fragment(RequestStream(1, 3, p))))
  ignore(s.receive(Cancel(1)))
  assert_eq(s.buffered_bytes(), 0)
  assert_true(
    s.receive(RequestChannel(3, 1, p, false)) is [Send(Failure(3, 0x202, _))],
  )
}

///|
test "duplicate active id consumes no additional request permits" {
  let (_, s) = leased_pair()
  ignore(s.lease(10, 2))
  let req = @wire.Frame::RequestResponse(1, @wire.payload(b"q"))
  ignore(s.receive(req))
  assert_eq(s.receive(req), [])
  assert_true(
    s.receive(FireAndForget(3, @wire.payload(b"x")))
    is [Deliver(Notification(3, _))],
  )
}

///|
test "local admission error leaves the last permit available for a smaller request" {
  let c = client(
    params=@wire.setup_params(lease=true),
    limits=limits(max_message=1),
  )
  ignore(c.start(0L))
  ignore(c.receive(Lease(10, 1, None)))
  assert_true(
    (Ok(c.request_response(@wire.payload(b"xx"))) catch { e => Err(e) })
    is Err(InvalidPayload),
  )
  assert_eq(c.fire_and_forget(@wire.payload(b"x")).0, 1)
  assert_true(
    (Ok(c.fire_and_forget(@wire.payload(b"x"))) catch { e => Err(e) })
    is Err(NoLease),
  )
}

///|
test "lease exhaustion does not block independent connection control traffic" {
  let (c, s) = leased_pair()
  ignore(transfer(c, s.lease(10, 0)))
  assert_true(
    transfer(s, c.metadata_push(b"ok")) is [Deliver(MetadataPushed(b"ok"))],
  )
  assert_true(
    c.receive(Keepalive(true, 0L, b"p")) is [Send(Keepalive(false, _, b"p"))],
  )
  assert_true(
    (Ok(c.request_response(@wire.payload(b"q"))) catch { e => Err(e) })
    is Err(NoLease),
  )
}
