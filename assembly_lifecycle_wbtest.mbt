///|
fn partial_rpc() -> Session raise {
  let (c, _) = pair()
  ignore(c.request_response(@wire.payload(b"q")))
  assert_eq(c.receive(Fragment(Next(1, @wire.payload(b"abc"), false))), [])
  assert_eq(c.buffered_bytes(), 3)
  c
}

///|
test "pure completion cannot silently discard a partial response" {
  let c = partial_rpc()
  assert_true(
    c.receive(Complete(1))
    is [Send(Failure(1, 0x204, _)), Deliver(Failed(1, 0x204, _))],
  )
  assert_eq((c.active_count(), c.buffered_bytes()), (0, 0))
}

///|
test "stream error during response assembly preserves the original cause" {
  let c = partial_rpc()
  assert_true(
    c.receive(Failure(1, 0x203, b"abort"))
    is [Deliver(Failed(1, 0x203, b"abort"))],
  )
  assert_eq((c.active_count(), c.buffered_bytes()), (0, 0))
}

///|
test "metadata after data fails only the assembling stream" {
  let c = partial_rpc()
  ignore(c.request_response(@wire.payload(b"other")))
  assert_true(
    c.receive(Next(1, @wire.payload(b"", metadata=b"err"), true))
    is [Send(Failure(1, 0x204, _)), Deliver(Failed(1, 0x204, _))],
  )
  assert_eq(c.buffered_bytes(), 0)
  assert_true(c.receive(Complete(3)) is [Deliver(Completed(3))])
}

///|
test "local failure of a channel releases unconsumed inbound bytes" {
  let (c, _) = channel_pair()
  ignore(
    c.receive(Fragment(Next(1, @wire.payload(b"x", metadata=b"y"), false))),
  )
  assert_eq(c.buffered_bytes(), 2)
  ignore(c.fail(1, b"bad"))
  assert_eq((c.buffered_bytes(), c.active_count()), (0, 0))
}

///|
test "oversized unfragmented request is rejected without allocating a reply" {
  let s = server(limits=limits(max_message=3))
  ignore(s.receive(Setup(@wire.setup_params())))
  let p = @wire.payload(b"ab", metadata=b"cd")
  assert_true(s.receive(RequestResponse(1, p)) is [Send(Failure(1, 0x204, _))])
  assert_eq(s.active_count(), 0)
  assert_true(
    s.receive(RequestResponse(3, @wire.payload(b"abc")))
    is [Deliver(Requested(3, _))],
  )
}

///|
test "per-message limit still applies when aggregate budget has room" {
  let s = server(limits=limits(max_message=3, max_reassembly=64))
  ignore(s.receive(Setup(@wire.setup_params())))
  ignore(s.receive(Fragment(RequestStream(1, 1, @wire.payload(b"ab")))))
  assert_true(
    s.receive(Next(1, @wire.payload(b"cd"), false))
    is [Send(Failure(1, 0x204, _))],
  )
  assert_eq(s.buffered_bytes(), 0)
}

///|
test "rejected aggregate reservation does not evict an older opener" {
  let s = server(limits=limits(max_reassembly=3))
  ignore(s.receive(Setup(@wire.setup_params())))
  let p = @wire.payload(b"ab")
  ignore(s.receive(Fragment(RequestResponse(1, p))))
  assert_true(
    s.receive(Fragment(RequestResponse(3, p))) is [Send(Failure(3, 0x204, _))],
  )
  assert_true(
    s.receive(Next(1, @wire.payload(b"c"), false)) ==
    [Deliver(Requested(1, @wire.payload(b"abc")))],
  )
  assert_eq(s.buffered_bytes(), 0)
}

///|
test "empty partials consume slots even though their byte cost is zero" {
  let s = server(limits=limits(max_streams=1))
  ignore(s.receive(Setup(@wire.setup_params())))
  let p = @wire.payload(b"")
  ignore(s.receive(Fragment(RequestResponse(1, p))))
  assert_true(
    s.receive(Fragment(RequestResponse(3, p))) is [Send(Failure(3, 0x204, _))],
  )
  ignore(s.receive(Cancel(1)))
  ignore(s.receive(Fragment(RequestResponse(5, p))))
  assert_true(s.receive(Next(5, p, false)) is [Deliver(Requested(5, _))])
}

///|
test "finishing a partial can race another opener filling the reply table" {
  let s = server(limits=limits(max_streams=1))
  ignore(s.receive(Setup(@wire.setup_params())))
  let p = @wire.payload(b"a")
  ignore(s.receive(Fragment(RequestResponse(1, p))))
  ignore(s.receive(RequestResponse(3, p)))
  assert_true(s.receive(Next(1, p, false)) is [Send(Failure(1, 0x202, _))])
  assert_eq((s.buffered_bytes(), s.active_count()), (0, 1))
}

///|
test "duplicate opener must not replace an incomplete message" {
  let (_, s) = pair()
  ignore(s.receive(Fragment(RequestResponse(1, @wire.payload(b"a")))))
  assert_eq(s.receive(RequestStream(1, 1, @wire.payload(b"b"))), [])
  assert_true(
    s.receive(Next(1, @wire.payload(b"c"), false)) ==
    [Deliver(Requested(1, @wire.payload(b"ac")))],
  )
}

///|
test "fragmented notification delivers once with no reply slot" {
  let (_, s) = pair()
  ignore(
    s.receive(Fragment(FireAndForget(1, @wire.payload(b"", metadata=b"m")))),
  )
  let last = @wire.Frame::Next(1, @wire.payload(b"data"), false)
  assert_true(
    s.receive(last) ==
    [Deliver(Notification(1, @wire.payload(b"data", metadata=b"m")))],
  )
  assert_eq(s.receive(last), [])
  assert_eq((s.active_count(), s.buffered_bytes()), (0, 0))
}

///|
test "oversized outbound logical message cannot spend an id" {
  let c = client(limits=limits(max_message=5))
  ignore(c.start(0L))
  assert_true(
    (Ok(c.fire_and_forget(@wire.payload(b"abc", metadata=b"def"))) catch {
      e => Err(e)
    })
    is Err(InvalidPayload),
  )
  assert_eq(c.request_response(@wire.payload(b"abcde")).0, 1)
}

///|
test "pending budget includes every fragment prefix" {
  let p = @wire.payload(Bytes::make(81, b'x'))
  let c = client(limits=limits(max_frame=80, max_pending=98))
  ignore(c.start(0L))
  assert_true(
    (Ok(c.request_response(p)) catch { e => Err(e) }) is Err(WouldBlock),
  )
  assert_eq(c.active_count(), 0)
  let d = client(limits=limits(max_frame=80, max_pending=99))
  ignore(d.start(0L))
  assert_true(
    d.request_response(p).1 is [Send(Fragment(_)), Send(Next(1, _, false))],
  )
}

///|
test "rejected fragmented channel opener never grants input" {
  let (_, s) = pair()
  ignore(s.receive(Fragment(RequestChannel(1, 1, @wire.payload(b"a"), false))))
  assert_true(s.receive(Complete(1)) is [Send(Failure(1, 0x204, _))])
  assert_eq(s.active_count(), 0)
}

///|
test "closing the send half during partial input still allows the final incoming chunk" {
  let (c, _) = channel_pair()
  ignore(c.receive(Fragment(Next(1, @wire.payload(b"q"), false))))
  ignore(c.complete_send(1))
  assert_true(
    c.receive(Next(1, @wire.payload(b"x"), true)) ==
    [Deliver(Next(1, @wire.payload(b"qx"))), Deliver(Completed(1))],
  )
  assert_eq((c.active_count(), c.buffered_bytes()), (0, 0))
}

///|
test "a late fragment after remote half-close cannot keep a draining session open" {
  let (c, s) = channel_pair()
  ignore(transfer(s, c.complete_send(1)))
  assert_eq(s.receive(Fragment(Next(1, @wire.payload(b"late"), false))), [])
  assert_eq(s.buffered_bytes(), 0)
  ignore(s.drain())
  assert_true(
    s.complete_send(1)
    is [Send(Complete(1)), Deliver(Closed(0x102, _)), CloseTransport],
  )
}

///|
test "wrong-direction fragments cannot reserve memory on a request-stream responder" {
  let (_, s) = pair()
  let p = @wire.payload(b"x")
  ignore(s.receive(RequestStream(1, 1, p)))
  assert_eq(s.receive(Fragment(Next(1, p, false))), [])
  ignore(s.complete(1))
  assert_eq((s.active_count(), s.buffered_bytes()), (0, 0))
}

///|
test "cancellation releases the last incomplete request during drain" {
  let (_, s) = pair()
  ignore(s.receive(Fragment(RequestResponse(1, @wire.payload(b"q")))))
  ignore(s.drain())
  assert_true(
    s.receive(Cancel(1)) is [Deliver(Closed(0x102, _)), CloseTransport],
  )
  assert_eq(s.buffered_bytes(), 0)
}

///|
test "channel reassembly discards a cancelled prefix before a late final frame" {
  let (c, s) = channel_pair()
  ignore(s.receive(Fragment(Next(1, @wire.payload(b"a"), false))))
  assert_true(transfer(s, c.cancel(1)) is [Deliver(Cancelled(1))])
  assert_eq(s.receive(Next(1, @wire.payload(b"b"), true)), [])
  assert_eq((s.active_count(), s.buffered_bytes()), (0, 0))
}
