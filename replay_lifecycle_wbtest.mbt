///|
fn resumable_pair() -> (Session, Session) raise {
  let c = client(
    params=@wire.setup_params(token=b"test", interval_ms=20, lifetime_ms=100),
  )
  let s = server()
  ignore(transfer(s, c.start(0L)))
  (c, s)
}

///|
fn restore_pair(
  c : Session,
  s : Session,
) -> (Array[Action], Array[Action]) raise {
  assert_true(c.suspend(1L) && s.suspend(1L))
  let response = s.restore(c.begin_resume(2L), 2L)
  guard response[0] is Send(ok) else { fail("missing RESUME_OK") }
  let replay = c.restore(ok, 2L)
  assert_true(c.is_open() && s.is_open())
  (replay, response[1:].to_owned())
}

///|
test "tokenless session never records or exposes a replay buffer" {
  let (c, _) = pair()
  c.record_sent(c.request_response(@wire.payload(b"q")).1)
  assert_false(c.suspend(1L))
  assert_eq(c.positions(), (0L, 0L, 0L))
  assert_true(c.replay_from(0L) is None)
}

///|
test "non-request control traffic and delivery actions have no implied position" {
  let (c, _) = resumable_pair()
  c.record_sent([
    Send(Keepalive(false, 0L, b"hello")),
    Send(Lease(1, 1, None)),
    Send(MetadataPush(b"x")),
    Deliver(Completed(1)),
    Send(Extension(0, 1, true, @wire.payload(b""))),
  ])
  assert_eq(c.positions(), (0L, 0L, 0L))
  assert_true(c.replay_from(0L) == Some([]))
}

///|
test "exact replay suffix starts with the first unacknowledged frame" {
  let (c, _) = resumable_pair()
  let a = c.request_stream(@wire.payload(b"x"), 2).1
  let b = c.request_n(1, 2)
  let d = c.cancel(1)
  for item in [a, b, d] {
    c.record_sent(item)
  }
  assert_eq(c.positions(), (27L, 0L, 0L))
  assert_true(c.replay_from(11L) == Some([b[0], d[0]]))
  assert_true(c.replay_from(21L) == Some(d))
  assert_true(c.replay_from(22L) is None)
}

///|
test "recording illegal frames cannot insert a journal entry" {
  let (c, _) = resumable_pair()
  assert_true(
    (Ok(c.record_sent([Send(RequestN(1, 0))])) catch { e => Err(e) })
    is Err(InvalidPayload),
  )
  assert_eq(c.positions(), (0L, 0L, 0L))
  assert_true(c.replay_from(0L) == Some([]))
}

///|
test "outgoing position exhaustion cannot wrap the journal" {
  let (c, _) = resumable_pair()
  c.journal.sent = 9223372036854775802L
  c.journal.first = c.journal.sent
  assert_true(
    (Ok(c.record_sent([Send(Cancel(1))])) catch { e => Err(e) })
    is Err(IdExhausted),
  )
  assert_eq(c.positions().0, 9223372036854775802L)
  assert_true(c.journal.entries.is_empty())
}

///|
test "receive position overflow terminates before delivery" {
  let (_, s) = resumable_pair()
  s.journal.received = 9223372036854775802L
  assert_true(
    s.receive_bytes(@wire.encode_frame(RequestResponse(1, @wire.payload(b"x"))))
    is [Send(Failure(0, 0x101, _)), Deliver(Closed(0x101, _)), CloseTransport],
  )
  assert_eq(s.active_count(), 0)
  assert_eq(s.positions().1, 9223372036854775802L)
}

///|
test "heartbeat advertises cumulative wire bytes without TCP prefixes" {
  let (c, s) = resumable_pair()
  let a = c.request_response(@wire.payload(b"xy", metadata=b"m")).1
  c.record_sent(a)
  ignore(transfer(s, a))
  assert_true(
    s.receive(Keepalive(true, 0L, b"abc"))
    is [Send(Keepalive(false, 12L, b"abc"))],
  )
  assert_eq(c.positions().0, s.positions().1)
}

///|
test "a TCP-sized fragment batch is counted after splitting" {
  let c = client(
    params=@wire.setup_params(token=b"test"),
    limits=limits(max_frame=80),
  )
  let s = server()
  ignore(transfer(s, c.start(0L)))
  let a = c.request_response(@wire.payload(Bytes::make(100, b'x'))).1
  c.record_sent(a)
  assert_eq(c.positions().0, 112L)
  for x in a {
    ignore(transfer(s, [x]))
  }
  assert_eq(s.positions().1, 112L)
  assert_true(c.replay_from(80L) == Some([a[1]]))
}

///|
test "replay starts at the oldest retained boundary after byte eviction" {
  let (c, _) = resumable_pair()
  let first = c.fire_and_forget(@wire.payload(b"q")).1
  let large = c.fire_and_forget(@wire.payload(Bytes::make(1048570, b'x'))).1
  c.record_sent(first)
  c.record_sent(large)
  assert_eq(c.positions(), (1048583L, 0L, 7L))
  assert_true(c.replay_from(7L) == Some(large))
  assert_true(c.suspend(1L))
  assert_true(c.begin_resume(2L) is Resume(b"test", 0L, 7L))
}

///|
test "detached session ignores input from the old transport and freezes journal" {
  let (c, _) = resumable_pair()
  let a = c.request_response(@wire.payload(b"q")).1
  assert_true(c.suspend(1L))
  c.record_sent(a)
  assert_eq(c.receive(Complete(1)), [])
  assert_eq(c.receive_bytes(b"bad"), [])
  assert_eq(c.active_count(), 1)
  assert_eq(c.positions(), (0L, 0L, 0L))
}

///|
test "suspend cannot move clock backwards or renew an existing suspension" {
  let (c, _) = resumable_pair()
  ignore(c.tick(5L))
  assert_false(c.suspend(4L))
  assert_true(c.is_open())
  assert_true(c.suspend(6L))
  assert_false(c.suspend(90L))
  assert_true(c.tick(106L) is [Deliver(Closed(4, _)), CloseTransport])
}

///|
test "server cannot initiate a resume even with a valid token" {
  let (_, s) = resumable_pair()
  assert_true(s.suspend(1L))
  assert_true((Ok(s.begin_resume(2L)) catch { e => Err(e) }) is Err(BadState))
  assert_true(s.restore(Resume(b"test", 0L, 0L), 3L) is [Send(ResumeOk(0L))])
}

///|
test "expired client cannot start handshake without an intervening tick" {
  let (c, _) = resumable_pair()
  assert_true(c.suspend(5L))
  assert_true((Ok(c.begin_resume(105L)) catch { e => Err(e) }) is Err(BadState))
  assert_true(c.is_closed())
}

///|
test "server expiration releases unfinished fragment before returning rejection" {
  let (_, s) = resumable_pair()
  ignore(s.receive(Fragment(RequestResponse(1, @wire.payload(b"a")))))
  assert_true(s.suspend(5L))
  assert_true(
    s.restore(Resume(b"test", 0L, 0L), 105L)
    is [Send(Failure(0, 4, _)), Deliver(Closed(4, _)), CloseTransport],
  )
  assert_eq(s.buffered_bytes(), 0)
}

///|
test "late RESUME_OK cannot extend the suspended lifetime" {
  let (c, _) = resumable_pair()
  assert_true(c.suspend(5L))
  ignore(c.begin_resume(104L))
  assert_true(
    c.restore(ResumeOk(0L), 105L) is [Deliver(Closed(4, _)), CloseTransport],
  )
}

///|
test "restore requires suspended transport state" {
  let (c, _) = resumable_pair()
  assert_true(
    c.restore(ResumeOk(0L), 1L)
    is [Send(Failure(0, 0x101, _)), Deliver(Closed(0x101, _)), CloseTransport],
  )
}

///|
test "unrequested RESUME_OK cannot skip the client handshake" {
  let (c, _) = resumable_pair()
  assert_true(c.suspend(1L))
  assert_true(c.restore(ResumeOk(0L), 2L) is [Send(Failure(0, 0x101, _)), ..])
  assert_true(c.is_closed())
}

///|
test "repeated resume initiation cannot reset the in-flight handshake" {
  let (c, _) = resumable_pair()
  assert_true(c.suspend(1L))
  ignore(c.begin_resume(2L))
  assert_true((Ok(c.begin_resume(3L)) catch { e => Err(e) }) is Err(BadState))
  assert_eq(c.restore(ResumeOk(0L), 4L), [])
  assert_true(c.is_open())
}

///|
test "invalid client acknowledgement in the middle of a frame clears pending calls" {
  let (c, _) = resumable_pair()
  c.record_sent(c.request_response(@wire.payload(b"q")).1)
  assert_true(c.suspend(1L))
  ignore(c.begin_resume(2L))
  assert_true(c.restore(ResumeOk(1L), 3L) is [Send(Failure(0, 0x101, _)), ..])
  assert_eq(c.active_count(), 0)
  assert_true(c.replay_from(0L) is None)
}

///|
test "lost response replays from server without opening a second request" {
  let (c, s) = resumable_pair()
  let req = c.request_response(@wire.payload(b"q")).1
  c.record_sent(req)
  ignore(transfer(s, req))
  let reply = s.try_next(1, @wire.payload(b"ans"))
  s.record_sent(reply)
  let (a, b) = restore_pair(c, s)
  assert_eq(a, [])
  assert_true(b == reply)
  assert_true(transfer(c, b) is [Deliver(Next(1, _)), Deliver(Completed(1))])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}

///|
test "both peers replay concurrent requests with independent positions" {
  let (c, s) = resumable_pair()
  let a = c.request_response(@wire.payload(b"odd")).1
  let b = s.request_stream(@wire.payload(b"even"), 2).1
  c.record_sent(a)
  s.record_sent(b)
  let (x, y) = restore_pair(c, s)
  assert_true(transfer(c, y) is [Deliver(Subscribed(2, 2, _))])
  assert_true(transfer(s, x) is [Deliver(Requested(1, _))])
  assert_eq(c.positions(), (9L, 14L, 0L))
  assert_eq(s.positions(), (14L, 9L, 0L))
}

///|
test "replayed cancellation retires a stream still live at the responder" {
  let (c, s) = resumable_pair()
  let req = c.request_stream(@wire.payload(b""), 1).1
  c.record_sent(req)
  ignore(transfer(s, req))
  c.record_sent(c.cancel(1))
  let (a, b) = restore_pair(c, s)
  assert_eq(b, [])
  assert_true(transfer(s, a) is [Deliver(Cancelled(1))])
  assert_eq(s.active_count(), 0)
}

///|
test "missing grant is replayed exactly once across two transport replacements" {
  let (c, s) = resumable_pair()
  let req = c.request_stream(@wire.payload(b""), 1).1
  c.record_sent(req)
  ignore(transfer(s, req))
  c.record_sent(c.request_n(1, 4))
  let (a, _) = restore_pair(c, s)
  assert_true(transfer(s, a) is [Deliver(Granted(1, 4))])
  assert_true(c.suspend(3L) && s.suspend(3L))
  guard s.restore(c.begin_resume(4L), 4L) is [Send(ok)] else { fail("ack") }
  assert_eq(c.restore(ok, 4L), [])
  assert_true(s.streams.get(1) is Some(Many(5L)))
}

///|
test "resumption resets the heartbeat deadline to the new transport" {
  let (c, _) = resumable_pair()
  assert_true(c.suspend(5L))
  ignore(c.begin_resume(95L))
  ignore(c.restore(ResumeOk(0L), 100L))
  assert_eq(c.tick(119L), [])
  assert_true(c.tick(120L) is [Send(Keepalive(true, 0L, _))])
}

///|
test "handshake cannot move the clock backwards after RESUME was emitted" {
  let (c, _) = resumable_pair()
  assert_true(c.suspend(5L))
  ignore(c.begin_resume(20L))
  assert_true(
    c.restore(ResumeOk(0L), 19L) is [Deliver(Closed(4, _)), CloseTransport],
  )
  assert_true(c.is_closed())
}

///|
test "ticking a detached session still enforces monotonic timestamps" {
  let (c, _) = resumable_pair()
  assert_true(c.suspend(1L))
  ignore(c.tick(80L))
  assert_true((Ok(c.tick(79L)) catch { e => Err(e) }) is Err(BadClock))
  assert_true(c.tick(101L) is [Deliver(Closed(4, _)), CloseTransport])
}
