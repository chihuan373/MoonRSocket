///|
fn channel_pair() -> (Session, Session) raise {
  let (c, s) = pair()
  let p = @wire.payload(b"open", metadata=b"topic")
  let (id, opening) = c.request_channel(p, 2)
  assert_eq(id, 1)
  assert_true((Some(c.try_next(id, p)) catch { _ => None }) is None)
  guard transfer(s, opening)
    is [Send(grant), Deliver(ChannelOpened(1, 2, q, false))] &&
    q == p else {
    fail("channel opening")
  }
  assert_true(c.receive(grant) is [Deliver(Granted(1, 1))])
  (c, s)
}

///|
test "independent channel demand on the same id" {
  let (c, s) = channel_pair()
  let p = @wire.payload(b"x")
  assert_true(transfer(s, c.try_next(1, p)) is [Deliver(Next(1, _))])
  assert_true((Some(c.try_next(1, p)) catch { _ => None }) is None)
  for _ in 0..<2 {
    ignore(transfer(c, s.try_next(1, p)))
  }
  assert_true((Some(s.try_next(1, p)) catch { _ => None }) is None)
  assert_true(transfer(c, s.request_n(1, 2)) is [Deliver(Granted(1, 2))])
  ignore(transfer(s, c.try_next(1, p)))
  assert_true((Some(s.try_next(1, p)) catch { _ => None }) is None)
  assert_true(transfer(s, c.cancel(1)) is [Deliver(Cancelled(1))])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}
