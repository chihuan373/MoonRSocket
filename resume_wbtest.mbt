///|
test "resume frames, setup token and position boundaries" {
  let params = @wire.setup_params(token=b"test-only")
  let fs : Array[@wire.Frame] = [
    Setup(params),
    Resume(b"test-only", 4294967297L, 0L),
    ResumeOk(5L),
  ]
  for f in fs {
    let b = @wire.encode_frame(f)
    assert_true(@wire.decode_frame(b) == f)
    for i in 0..<b.length() {
      assert_true(
        (Some(@wire.decode_frame(b[:i].to_owned())) catch { _ => None }) is None,
      )
    }
  }
  let c = client(params~)
  let s = server()
  ignore(transfer(s, c.start(0L)))
  let a = c.request_response(@wire.payload(b"x")).1
  c.record_sent(a)
  c.record_sent(c.metadata_push(b"skip"))
  ignore(transfer(s, a))
  assert_eq(c.positions(), (7L, 0L, 0L))
  assert_eq(s.positions(), (0L, 7L, 0L))
  assert_true(c.replay_from(1L) is None)
  assert_true(c.replay_from(0L) == Some(a))
  assert_true(c.replay_from(7L) == Some([]))
  assert_true(
    server().receive(Resume(b"x", 0L, 0L)) is [Send(Failure(0, 4, _)), ..],
  )
}

///|
test "replay is bounded by bytes and frame count" {
  let c = client(params=@wire.setup_params(token=b"id"))
  ignore(c.start(0L))
  for _ in 0..<4097 {
    c.record_sent([Send(Cancel(1))])
  }
  assert_eq(c.positions(), (24582L, 0L, 6L))
  let data = Bytes::from_array(Array::make(524288, b'x'))
  for _ in 0..<2 {
    c.record_sent(c.fire_and_forget(@wire.payload(data)).1)
  }
  assert_eq(c.journal.entries.length(), 1)
  assert_true(c.replay_from(0L) is None)
  ignore(c.close())
  assert_true(c.journal.entries.is_empty())
}

///|
test "reject expired, mismatched or out of range resume and release state" {
  for
    f in [
      @wire.Frame::Resume(b"wrong", 0L, 0L),
      Resume(b"ok", 1L, 0L),
      Resume(b"ok", 0L, 1L),
    ] {
    let s = server()
    ignore(s.receive(Setup(@wire.setup_params(token=b"ok"))))
    assert_true(s.suspend(5L))
    assert_true(s.restore(f, 6L) is [Send(Failure(0, 4, _)), ..])
    assert_true(s.is_closed())
  }
  let c = client(params=@wire.setup_params(token=b"ok", lifetime_ms=20))
  ignore(c.start(0L))
  ignore(c.request_response(@wire.payload(b"x")))
  assert_true(c.suspend(1L))
  ignore(c.tick(15L))
  assert_true(c.tick(21L) is [Deliver(Closed(4, _)), CloseTransport])
  assert_eq(c.active_count(), 0)
  assert_true((Some(c.begin_resume(22L)) catch { _ => None }) is None)
}
