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

///|
test "each direction can close first with or without data" {
  for reverse in [false, true] {
    let (c, s) = channel_pair()
    let (a, b) = if reverse { (s, c) } else { (c, s) }
    assert_true(transfer(b, a.complete_send(1)) is [Deliver(Completed(1))])
    assert_true(b.receive(Complete(1)).is_empty())
    assert_true((Some(a.complete_send(1)) catch { _ => None }) is None)
    assert_eq((a.active_count(), b.active_count()), (1, 1))
    assert_true(
      transfer(a, b.try_next(1, @wire.payload(b"late"), last=true))
      is [Deliver(Next(1, _)), Deliver(Completed(1))],
    )
    assert_eq((a.active_count(), b.active_count()), (0, 0))
  }
}

///|
test "initial COMPLETE and cancellation racing an application error" {
  let (c, s) = pair()
  let (_, a) = s.request_channel(@wire.payload(b"start"), 1, complete=true)
  guard transfer(c, a) is [Send(grant), Deliver(ChannelOpened(2, 1, _, true))] &&
    grant is RequestN(2, 1) else {
    fail("initial channel grant")
  }
  assert_true(s.receive(grant).is_empty())
  assert_true(
    (Some(s.try_next(2, @wire.payload(b"late"))) catch { _ => None }) is None,
  )
  assert_true(transfer(s, c.complete_send(2)) is [Deliver(Completed(2))])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
  let (x, y) = channel_pair()
  ignore(transfer(y, x.complete_send(1)))
  let err = y.fail(1, b"abort")
  assert_true(transfer(y, x.cancel(1)).is_empty())
  assert_true(transfer(x, err).is_empty())
  assert_eq((x.active_count(), y.active_count()), (0, 0))
}
