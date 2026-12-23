///|
fn transfer(peer : Session, actions : Array[Action]) -> Array[Action] raise {
  guard actions is [Send(frame)] else { fail("expected one outbound frame") }
  peer.receive_bytes(@wire.encode_frame(frame))
}

///|
test "two RPCs finish in reverse order and release both slots" {
  let (c, s) = pair()
  let (a, first) = c.request_response(@wire.payload(b"first"))
  let (b, second) = c.request_response(@wire.payload(b"second"))
  assert_eq((a, b), (1, 3))
  assert_true(transfer(s, first) is [Deliver(Requested(1, _))])
  assert_true(transfer(s, second) is [Deliver(Requested(3, _))])
  assert_eq(s.active_count(), 2)
  let p = @wire.payload(b"second reply")
  assert_true(
    transfer(c, s.try_next(b, p)) ==
    [Deliver(Next(3, p)), Deliver(Completed(3))],
  )
  assert_true(transfer(c, s.complete(a)) is [Deliver(Completed(1))])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
  assert_true((Some(s.complete(a)) catch { _ => None }) is None)
}

///|
test "one application failure leaves the other RPC intact" {
  let (c, s) = pair()
  ignore(transfer(s, c.request_response(@wire.payload(b"a")).1))
  ignore(transfer(s, c.request_response(@wire.payload(b"b")).1))
  assert_true(
    transfer(c, s.fail(1, b"bad")) is [Deliver(Failed(1, 0x201, b"bad"))],
  )
  assert_true(c.receive(Failure(1, 0x201, b"late")).is_empty())
  assert_true(
    transfer(c, s.try_next(3, @wire.payload(b"ok")))
    is [Deliver(Next(3, _)), Deliver(Completed(3))],
  )
  assert_true(c.is_open() && s.is_open())
}

///|
test "invalid peer ids close the connection and exhausted IDs never wrap" {
  let (c, s) = pair()
  c.next_id = 2147483647L
  let p = @wire.payload(b"x")
  assert_eq(c.request_response(p).0, 2147483647)
  assert_true((Some(c.request_response(p)) catch { _ => None }) is None)
  assert_true(
    s.receive(RequestResponse(2, p)) is [Send(Failure(0, 0x101, _)), ..],
  )
  assert_true(s.is_closed())
}

///|
test "simultaneous initiators use separate sequences and independent demand" {
  let (c, s) = pair()
  let p = @wire.payload(b"both")
  let (odd, a) = c.request_response(p)
  let (even, b) = s.request_stream(p, 1)
  assert_eq((odd, even), (1, 2))
  assert_true(transfer(c, b) is [Deliver(Subscribed(2, 1, _))])
  assert_true(transfer(s, a) is [Deliver(Requested(1, _))])
  assert_true(transfer(s, c.try_next(2, p)) is [Deliver(Next(2, _))])
  assert_true(transfer(c, s.request_n(2, 3)) is [Deliver(Granted(2, 3))])
  assert_true(
    transfer(c, s.try_next(1, p))
    is [Deliver(Next(1, _)), Deliver(Completed(1))],
  )
  assert_true(transfer(c, s.cancel(2)) is [Deliver(Cancelled(2))])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
  assert_eq(s.request_response(p).0, 4)
  assert_true(
    c.receive(RequestResponse(3, p)) is [Send(Failure(0, 0x101, _)), ..],
  )
}

///|
test "one-way notifications carry metadata, consume ids and never occupy a reply slot" {
  let (c, s) = pair()
  let p = @wire.payload(b"data", metadata=b"m")
  for (sender, receiver, first) in [(c, s, 1), (s, c, 2)] {
    let (id, actions) = sender.fire_and_forget(p)
    assert_eq(id, first)
    assert_true(transfer(receiver, actions) == [Deliver(Notification(id, p))])
    assert_true((Some(receiver.complete(id)) catch { _ => None }) is None)
    assert_true(sender.receive(Complete(id)).is_empty())
    assert_eq((sender.active_count(), receiver.active_count()), (0, 0))
    assert_eq(sender.fire_and_forget(p).0, first + 2)
  }
}
