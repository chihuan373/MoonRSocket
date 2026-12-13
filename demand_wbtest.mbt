///|
test "demand is additive, no implicit buffering; terminal-only frame costs nothing" {
  let (c, s) = pair()
  let p = @wire.payload(b"x")
  let (id, open) = c.request_stream(p, 2)
  assert_true(transfer(s, open) is [Deliver(Subscribed(1, 2, _))])
  for _ in 0..<2 {
    assert_true(transfer(c, s.try_next(id, p)) is [Deliver(Next(1, _))])
  }
  assert_true(
    try {
      ignore(s.try_next(id, p))
      false
    } catch {
      WouldBlock => true
      _ => false
    },
  )
  for n in [1, 2] {
    assert_true(transfer(s, c.request_n(id, n)) == [Deliver(Granted(id, n))])
  }
  for _ in 0..<3 {
    ignore(transfer(c, s.try_next(id, p)))
  }
  assert_true(transfer(c, s.complete(id)) is [Deliver(Completed(1))])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}

///|
test "final payload and a peer exceeding demand" {
  let (c, s) = pair()
  let p = @wire.payload(b"x")
  ignore(transfer(s, c.request_stream(p, 1).1))
  assert_true(
    transfer(c, s.try_next(1, p, last=true))
    is [Deliver(Next(1, _)), Deliver(Completed(1))],
  )
  ignore(c.request_stream(p, 1))
  ignore(c.receive(Next(3, p, false)))
  assert_true(
    c.receive(Next(3, p, false))
    is [Send(Failure(3, 0x204, _)), Deliver(Failed(3, _, _))],
  )
  assert_eq(c.active_count(), 0)
}

///|
test "reject invalid grants, preserve counter and detect overflow" {
  let (c, s) = pair()
  let p = @wire.payload(b"")
  assert_true((Some(c.request_stream(p, 0)) catch { _ => None }) is None)
  ignore(transfer(s, c.request_stream(p, 2147483647).1))
  ignore(transfer(s, c.request_n(1, 2147483647)))
  assert_true(s.streams.get(1) is Some(Many(4294967294L)))
  assert_true((Some(c.request_n(1, 0)) catch { _ => None }) is None)
  c.streams[1] = Many(9223372036854775807L)
  assert_true((Some(c.request_n(1, 1)) catch { _ => None }) is None)
  assert_true(c.streams.get(1) is Some(Many(9223372036854775807L)))
  s.streams[1] = Many(9223372036854775807L)
  assert_true(s.receive(RequestN(1, 1)) is [Send(Failure(1, 0x204, _)), ..])
}
