///|
test "seed 373 churn 10000 streams through independent endpoints" {
  let (c, s) = pair()
  let mut seed = 373L
  let p = @wire.payload(b"x")
  for i in 0..<10000 {
    seed = seed * 48271L % 2147483647L
    let (a, b) = if seed % 2L == 0L { (c, s) } else { (s, c) }
    let (id, req) = a.request_stream(p, 1)
    ignore(transfer(b, req))
    match seed % 5L {
      0L => ignore(transfer(b, a.cancel(id)))
      1L => ignore(transfer(a, b.fail(id, b"failed")))
      2L => ignore(transfer(a, b.complete(id)))
      3L => {
        ignore(transfer(a, b.try_next(id, p)))
        ignore(transfer(b, a.request_n(id, 1)))
        ignore(transfer(a, b.try_next(id, p, last=true)))
      }
      _ => {
        ignore(a.receive(Fragment(Next(id, p, false))))
        ignore(transfer(b, a.cancel(id)))
        assert_true(a.receive(Next(id, p, true)).is_empty())
      }
    }
    guard c.active_count() +
      s.active_count() +
      c.buffered_bytes() +
      s.buffered_bytes() ==
      0 else {
      fail("seed 373 leaked at \{i}")
    }
  }
}

///|
test "invalid fields and error scopes never allocate application streams" {
  for
    b in [
      b"\x00\x00\x00\x01\x20\x00\x80\x00\x00\x01", b"\x00\x00\x00\x01\x18\x00\x00\x00\x00\x00",
      b"\x00\x00\x00\x01\x1d\x00\x00\x00\x00\x01\x00\x00\x03x", b"\x00\x00\x00\x01\x28\x00",
      b"\x00\x00\x00\x00\x2c\x00\x00\x00\x02\x01", b"\x00\x00\x00\x00\xfc\x00\x00\x00\x00\x00",
      b"\x00\x00\x00\x00\x31", b"\x00\x00\x00\x00\x08\x00\xff\x00\x00\x00\x00\x00\x00\x01",
    ] {
    let (_, s) = pair()
    assert_true(
      s.receive_bytes(b)
      is [Send(Failure(0, 0x101, _)), Deliver(Closed(_, _)), CloseTransport],
    )
    assert_eq(s.active_count(), 0)
  }
}

///|
test "peer can wrap after exhaustion while skipping a live id" {
  let (c, s) = pair()
  let p = @wire.payload(b"first")
  ignore(transfer(s, c.request_response(p).1))
  assert_true(
    s.receive(FireAndForget(2147483647, p)) is [Deliver(Notification(_, _))],
  )
  assert_true(s.receive(RequestResponse(3, p)) is [Deliver(Requested(3, _))])
  assert_eq(s.active_count(), 2)
}

///|
test "fragmented responses cancelled by producer drop the partial payload" {
  let (c, s) = pair()
  let p = @wire.payload(b"small")
  ignore(transfer(s, c.request_stream(p, 1).1))
  ignore(c.receive(Fragment(Next(1, p, false))))
  assert_true(c.receive(Cancel(1)) is [Deliver(Cancelled(1))])
  assert_eq((c.active_count(), c.buffered_bytes()), (0, 0))
  assert_true(c.receive(Next(1, p, true)).is_empty())
}
