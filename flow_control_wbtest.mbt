///|
test "invalid channel opening demand cannot consume a stream id" {
  let (c, _) = pair()
  let p = @wire.payload(b"")
  assert_true(
    (Ok(c.request_channel(p, 0)) catch { e => Err(e) }) is Err(BadDemand),
  )
  assert_eq(c.request_channel(p, 1).0, 1)
}

///|
test "peer supplied nonpositive opening grants fail before application delivery" {
  let p = @wire.payload(b"")
  for
    f in [@wire.Frame::RequestStream(1, 0, p), RequestChannel(1, -1, p, false)] {
    let (_, s) = pair()
    assert_true(s.receive(f) is [Send(Failure(0, 0x101, _)), ..])
    assert_eq(s.active_count(), 0)
  }
}

///|
test "requester cannot send a unary response to itself" {
  let (c, _) = pair()
  let p = @wire.payload(b"")
  ignore(c.request_response(p))
  assert_true((Ok(c.try_next(1, p)) catch { e => Err(e) }) is Err(BadState))
  assert_true(c.receive(Complete(1)) is [Deliver(Completed(1))])
}

///|
test "a unary responder must end with the first item" {
  let (_, s) = pair()
  let p = @wire.payload(b"")
  ignore(s.receive(RequestResponse(1, p)))
  assert_true(
    (Ok(s.try_next(1, p, last=false)) catch { e => Err(e) }) is Err(BadState),
  )
  assert_true(s.try_next(1, p) is [Send(Next(1, _, true))])
}

///|
test "unary grant cannot transform the request into a subscription" {
  let (c, s) = pair()
  ignore(transfer(s, c.request_response(@wire.payload(b"")).1))
  assert_true(
    (Ok(c.request_n(1, 1)) catch { e => Err(e) }) is Err(UnknownStream(1)),
  )
  assert_true(s.receive(RequestN(1, 20)).is_empty())
  assert_true(s.complete(1) is [Send(Complete(1))])
}

///|
test "responder cannot cancel or add receive credit to a one way subscription" {
  let (_, s) = pair()
  ignore(s.receive(RequestStream(1, 1, @wire.payload(b""))))
  assert_true((Ok(s.request_n(1, 1)) catch { e => Err(e) }) is Err(BadState))
  assert_true((Ok(s.cancel(1)) catch { e => Err(e) }) is Err(BadState))
  assert_true(
    s.try_next(1, @wire.payload(b"item")) is [Send(Next(1, _, false))],
  )
}

///|
test "spurious requester payload cannot consume responder credit" {
  let (_, s) = pair()
  let p = @wire.payload(b"")
  ignore(s.receive(RequestStream(1, 1, p)))
  assert_eq(s.receive(Next(1, p, true)), [])
  assert_true(s.try_next(1, p, last=true) is [Send(Next(1, _, true))])
}

///|
test "a late grant cannot recreate an already cancelled stream" {
  let (c, s) = pair()
  ignore(transfer(s, c.request_stream(@wire.payload(b""), 1).1))
  let grant = c.request_n(1, 2)
  ignore(transfer(s, c.cancel(1)))
  assert_eq(transfer(s, grant), [])
  assert_true(
    (Ok(s.complete(1)) catch { e => Err(e) }) is Err(UnknownStream(1)),
  )
}

///|
test "one-way notifications bypass a full reply table without evicting live work" {
  let lim = limits(max_streams=1)
  let c = client(limits=lim)
  let s = server(limits=lim)
  ignore(transfer(s, c.start(0L)))
  let p = @wire.payload(b"q")
  ignore(transfer(s, c.request_response(p).1))
  assert_true(
    transfer(s, c.fire_and_forget(p).1) is [Deliver(Notification(3, _))],
  )
  assert_true(transfer(c, s.complete(1)) is [Deliver(Completed(1))])
}

///|
test "oversized application error leaves reply and credit available" {
  let s = server(limits=limits(max_frame=80))
  ignore(s.receive(Setup(@wire.setup_params())))
  let p = @wire.payload(b"q")
  ignore(s.receive(RequestStream(1, 1, p)))
  assert_true(
    (Ok(s.fail(1, Bytes::make(71, b'x'))) catch { e => Err(e) })
    is Err(InvalidPayload),
  )
  assert_true(s.try_next(1, p, last=true) is [Send(Next(1, _, true))])
}

///|
test "responder input overrun terminates both channel halves only" {
  let (c, s) = channel_pair()
  let p = @wire.payload(b"")
  ignore(transfer(s, c.request_response(p).1))
  ignore(transfer(s, c.try_next(1, p)))
  assert_true(
    s.receive(Next(1, p, true))
    is [Send(Failure(1, 0x204, _)), Deliver(Failed(1, 0x204, _))],
  )
  assert_true(s.complete(3) is [Send(Complete(3))])
  assert_eq(s.active_count(), 0)
}

///|
test "crossed terminal items close a channel once on each endpoint" {
  let (c, s) = channel_pair()
  let a = c.try_next(1, @wire.payload(b"x"), last=true)
  let b = s.try_next(1, @wire.payload(b"y"), last=true)
  for (peer, actions) in [(c, b), (s, a)] {
    assert_true(
      transfer(peer, actions) is [Deliver(Next(1, _)), Deliver(Completed(1))],
    )
    assert_eq(peer.active_count(), 0)
    assert_eq(transfer(peer, actions), [])
  }
}

///|
test "no new grant or item is possible on a completed receive side" {
  let (c, s) = channel_pair()
  ignore(transfer(s, c.complete_send(1)))
  assert_true((Ok(s.request_n(1, 1)) catch { e => Err(e) }) is Err(BadState))
  assert_eq(s.receive(Next(1, @wire.payload(b"late"), false)), [])
  assert_true(s.complete_send(1) is [Send(Complete(1))])
}

///|
test "granting the other direction after half-close remains legal" {
  let (c, s) = channel_pair()
  ignore(transfer(s, c.complete_send(1)))
  assert_true(transfer(s, c.request_n(1, 4)) is [Deliver(Granted(1, 4))])
  for _ in 0..<6 {
    ignore(transfer(c, s.try_next(1, @wire.payload(b"x"))))
  }
  assert_true(
    (Ok(s.try_next(1, @wire.payload(b"x"))) catch { e => Err(e) })
    is Err(WouldBlock),
  )
  assert_true(transfer(c, s.complete_send(1)) is [Deliver(Completed(1))])
}

///|
test "local grant overflow leaves existing channel credit intact" {
  let (c, _) = channel_pair()
  guard c.streams.get(1) is Some(Channel(d)) else { fail("missing channel") }
  d.rx = 9223372036854775806L
  ignore(c.request_n(1, 1))
  assert_true((Ok(c.request_n(1, 1)) catch { e => Err(e) }) is Err(BadDemand))
  assert_eq(d.rx, 9223372036854775807L)
  assert_eq(d.tx, 1L)
}

///|
test "invalid inbound grant releases partial channel bytes with the stream" {
  let (_, s) = channel_pair()
  ignore(s.receive(Fragment(Next(1, @wire.payload(b"abc"), false))))
  guard s.streams.get(1) is Some(Channel(d)) else { fail("missing channel") }
  d.tx = 9223372036854775807L
  assert_true(
    s.receive(RequestN(1, 1))
    is [Send(Failure(1, 0x204, _)), Deliver(Failed(1, 0x204, _))],
  )
  assert_eq((s.active_count(), s.buffered_bytes()), (0, 0))
}

///|
test "failed local final write leaves both directions open for retry" {
  let s = server(limits=limits(max_pending=32))
  ignore(s.receive(Setup(@wire.setup_params())))
  let p = @wire.payload(b"ok")
  ignore(s.receive(RequestChannel(1, 1, p, false)))
  assert_true(
    (Ok(s.try_next(1, @wire.payload(Bytes::make(24, b'x')), last=true)) catch {
      e => Err(e)
    })
    is Err(WouldBlock),
  )
  assert_true(s.try_next(1, p, last=true) is [Send(Next(1, _, true))])
  assert_true(
    s.receive(Next(1, p, true)) is [Deliver(Next(1, _)), Deliver(Completed(1))],
  )
}

///|
test "requester can fail a channel while the responder is still sending" {
  let (c, s) = channel_pair()
  let late = s.try_next(1, @wire.payload(b"late"))
  assert_true(
    transfer(s, c.fail(1, b"stop")) is [Deliver(Failed(1, 0x201, b"stop"))],
  )
  assert_eq(transfer(c, late), [])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}

///|
test "stream cancellation interrupts a pending channel drain" {
  let (c, s) = channel_pair()
  ignore(s.drain())
  assert_true(
    transfer(s, c.cancel(1))
    is [Deliver(Cancelled(1)), Deliver(Closed(0x102, _)), CloseTransport],
  )
}

///|
test "error after half-close still cancels the other direction" {
  let (c, s) = channel_pair()
  ignore(transfer(c, s.complete_send(1)))
  assert_true(
    transfer(s, c.fail(1, b"abort")) is [Deliver(Failed(1, 0x201, b"abort"))],
  )
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}
