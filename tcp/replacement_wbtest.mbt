///|
async fn with_replacement(
  run : async (@socket.TcpServer, @socket.Tcp, @rs.Session) -> Unit,
) -> Unit {
  @async.with_timeout(6000, () => {
    let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
    defer listener.close()
    let s = @rs.server()
    ignore(s.receive(Setup(@wire.setup_params(token=b"stored"))))
    ignore(s.receive(RequestResponse(1, @wire.payload(b"pending"))))
    assert_true(s.suspend(@async.now()))
    let raw = @socket.Tcp::connect(listener.local_addr())
    defer raw.close()
    run(listener, raw, s)
  })
}

///|
async test "oversized replacement length fails before waiting on the handshake body" {
  with_replacement((listener, raw, s) => {
    raw.write(b"\xff\xff\xff")
    assert_true(
      (Ok(resume_accept(listener, s)) catch { e => Err(e) })
      is Err(RejectedResume),
    )
    assert_true(s.is_closed())
    assert_eq(s.active_count(), 0)
  })
}

///|
async test "a malformed resume body releases the suspended session" {
  with_replacement((listener, raw, s) => {
    raw.write(@wire.wrap(b"\x00\x00\x00\x00\x34\x00"))
    assert_true(
      (Ok(resume_accept(listener, s)) catch { e => Err(e) })
      is Err(@wire.Truncated("resume", 6)),
    )
    assert_true(s.is_closed())
    assert_eq(s.active_count(), 0)
  })
}

///|
async test "a mismatched token sends REJECTED_RESUME to the replacement socket" {
  with_replacement((listener, raw, s) => {
    raw.write(@wire.wrap(@wire.encode_frame(Resume(b"other", 0L, 0L))))
    assert_true(
      (Ok(resume_accept(listener, s)) catch { e => Err(e) })
      is Err(RejectedResume),
    )
    let rejection = raw.read_exactly(13)
    assert_eq(
      rejection[3:].to_owned(),
      b"\x00\x00\x00\x00\x2c\x00\x00\x00\x00\x04",
    )
    assert_true(s.is_closed())
  })
}

///|
async test "resume reader preserves an immediately pipelined request" {
  with_replacement((listener, raw, s) => {
    let hello = @wire.wrap(@wire.encode_frame(Resume(b"stored", 0L, 0L)))
    let p = @wire.payload(b"next")
    raw.write(hello + @wire.wrap(@wire.encode_frame(RequestResponse(3, p))))
    let conn = resume_accept(listener, s)
    defer conn.shutdown()
    let ok = raw.read_exactly(17)
    assert_true(@wire.decode_frame(ok[3:].to_owned()) is ResumeOk(13L))
    assert_true(conn.poll() == Requested(3, p))
    assert_eq(s.active_count(), 2)
  })
}

///|
async test "replacement API never takes over an already open session" {
  with_replacement((listener, raw, s) => {
    ignore(s.restore(Resume(b"stored", 0L, 0L), @async.now()))
    assert_true(
      (Ok(resume_accept(listener, s)) catch { e => Err(e) })
      is Err(RejectedResume),
    )
    assert_true(s.is_open())
    assert_eq(s.active_count(), 1)
    ignore(raw)
  })
}

///|
async test "EOF inside a frame keeps only complete positions for explicit resume" {
  @async.with_timeout(6000, () => {
    let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
    defer listener.close()
    let c = connect(
      listener.local_addr(),
      params=@wire.setup_params(token=b"test"),
    )
    defer c.shutdown()
    let s = accept(listener)
    defer s.shutdown()
    assert_true(s.poll() is Ready(_))
    c.dispatch(c.session.request_response(@wire.payload(b"q")).1)
    assert_true(s.poll() is Requested(1, _))
    s.socket.write(b"\x00\x00\x07\x00\x00\x00\x01\x28\x60")
    s.shutdown()
    assert_true(
      (Ok(c.poll()) catch { e => Err(e) }) is Err(SuspendedConnection),
    )
    assert_true(c.session.is_suspended())
    assert_eq(c.session.positions(), (7L, 0L, 0L))
    assert_eq(c.session.active_count(), 1)
    ignore(c.session.close())
  })
}
