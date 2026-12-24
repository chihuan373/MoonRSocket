///|
async fn with_peers(run : async (Connection, Connection) -> Unit) -> Unit {
  @async.with_timeout(6000, () => {
    let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
    defer listener.close()
    let c = connect(listener.local_addr())
    defer c.shutdown()
    let s = accept(listener)
    defer s.shutdown()
    assert_true(s.poll() is Ready(_))
    run(c, s)
  })
}

///|
async test "closed adapter rejects both reads and writes without a second shutdown" {
  with_peers((c, s) => {
    c.shutdown()
    c.shutdown()
    assert_true((Ok(c.poll()) catch { e => Err(e) }) is Err(ClosedConnection))
    assert_true(
      (Ok(c.dispatch([])) catch { e => Err(e) }) is Err(ClosedConnection),
    )
    assert_false(c.detach())
    assert_true(s.poll() is Closed(0, _))
  })
}

///|
async test "shutdown on invalid setup leaves no connected client behind" {
  @async.with_timeout(6000, () => {
    let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
    defer listener.close()
    assert_true(
      (Ok(connect(listener.local_addr(), params=@wire.setup_params(token=b""))) catch {
        e => Err(e)
      })
      is Err(@rs.InvalidPayload),
    )
    let s = accept(listener)
    defer s.shutdown()
    assert_true(s.poll() is Closed(0, _))
  })
}

///|
async test "oversized framed write closes a nonresumable adapter before sending any bytes" {
  with_peers((c, s) => {
    let huge = Bytes::make(c.session.limits.max_pending, b'x')
    assert_true(
      (Ok(c.dispatch([Send(MetadataPush(huge))])) catch { e => Err(e) })
      is Err(PendingLimit),
    )
    assert_true(c.session.is_closed())
    assert_true(s.poll() is Closed(0, _))
  })
}

///|
async test "malformed length poisons only the current connection" {
  with_peers((c, s) => {
    c.socket.write(b"\x00\x00\x05")
    assert_true(
      (Ok(s.poll()) catch { e => Err(e) }) is Err(@wire.Invalid("length", 0)),
    )
    assert_true(s.session.is_closed())
    assert_true((Ok(s.poll()) catch { e => Err(e) }) is Err(ClosedConnection))
  })
}

///|
async test "clean EOF after a partial next prefix preserves the first complete event" {
  with_peers((c, s) => {
    let good = @wire.wrap(@wire.encode_frame(MetadataPush(b"msg")))
    c.socket.write(good + b"\x00\x00")
    c.shutdown()
    assert_true(s.poll() is MetadataPushed(b"msg"))
    assert_true(
      (Ok(s.poll()) catch { e => Err(e) })
      is Err(@wire.Truncated("tcp_length", 2)),
    )
    assert_true(s.session.is_closed())
  })
}

///|
async test "protocol rejection is sent before the socket closes" {
  with_peers((c, s) => {
    c.socket.write(@wire.wrap(b"\x00\x00\x00\x01\x20\x00\x00\x00\x00\x00"))
    assert_true(s.poll() is Closed(0x101, _))
    assert_true(c.poll() is Closed(0x101, _))
    assert_true(c.session.is_closed() && s.session.is_closed())
  })
}

///|
async test "ordered multi-event response drains before trailing socket EOF" {
  with_peers((c, s) => {
    let p = @wire.payload(b"ok", metadata=b"")
    c.dispatch(c.session.request_response(p).1)
    assert_true(s.poll() == Requested(1, p))
    s.dispatch(s.session.try_next(1, p))
    s.shutdown()
    assert_true(c.poll() == Next(1, p))
    assert_true(c.poll() is Completed(1))
    assert_true(c.poll() is Closed(0, _))
  })
}

///|
async test "simultaneous TCP initiation routes even and odd requests independently" {
  with_peers((c, s) => {
    let a = @wire.payload(b"first")
    let b = @wire.payload(b"second")
    c.dispatch(c.session.request_response(a).1)
    s.dispatch(s.session.request_response(b).1)
    assert_true(c.poll() == Requested(2, b))
    assert_true(s.poll() == Requested(1, a))
    s.dispatch(s.session.try_next(1, a))
    c.dispatch(c.session.try_next(2, b))
    assert_true(s.poll() == Next(2, b))
    assert_true(c.poll() == Next(1, a))
    assert_true(c.poll() is Completed(1))
    assert_true(s.poll() is Completed(2))
    assert_eq((c.session.active_count(), s.session.active_count()), (0, 0))
  })
}

///|
async test "channel half-close survives an independent control frame on TCP" {
  with_peers((c, s) => {
    let p = @wire.payload(b"value")
    c.dispatch(c.session.request_channel(p, 1).1)
    assert_true(s.poll() is ChannelOpened(1, 1, _, false))
    assert_true(c.poll() is Granted(1, 1))
    s.dispatch(s.session.complete_send(1))
    s.dispatch(s.session.metadata_push(b"ack"))
    assert_true(c.poll() is Completed(1))
    assert_true(c.poll() is MetadataPushed(b"ack"))
    c.dispatch(c.session.try_next(1, p, last=true))
    assert_true(s.poll() == Next(1, p))
    assert_true(s.poll() is Completed(1))
    assert_eq((c.session.active_count(), s.session.active_count()), (0, 0))
  })
}

///|
async test "TCP drain finishes an outstanding reply before delivering Closed" {
  with_peers((c, s) => {
    c.dispatch(c.session.request_response(@wire.payload(b"q")).1)
    assert_true(s.poll() is Requested(1, _))
    s.dispatch(s.session.drain())
    s.dispatch(s.session.complete(1))
    assert_true(c.poll() is Completed(1))
    assert_true(c.poll() is Closed(0x102, _))
    assert_true(s.poll() is Closed(0x102, _))
  })
}

///|
async test "timer expiry during poll delivers one terminal event without blocking" {
  with_peers((c, s) => {
    c.now += 90001L
    assert_true(c.poll() is Closed(0x101, _))
    assert_true((Ok(c.poll()) catch { e => Err(e) }) is Err(ClosedConnection))
    assert_true(s.poll() is Closed(0x101, _))
  })
}

///|
async test "negotiating LEASE controls requests on both sides over TCP" {
  @async.with_timeout(6000, () => {
    let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
    defer listener.close()
    let c = connect(
      listener.local_addr(),
      params=@wire.setup_params(lease=true),
    )
    defer c.shutdown()
    let s = accept(listener)
    defer s.shutdown()
    assert_true(s.poll() is Ready(_))
    assert_true(s.poll() is Leased(60000, 128, None))
    assert_true(c.poll() is Leased(60000, 128, None))
    s.dispatch(s.session.lease(60000, 1, metadata=b"last"))
    assert_true(c.poll() is Leased(60000, 1, Some(b"last")))
    let p = @wire.payload(b"one")
    c.dispatch(c.session.fire_and_forget(p).1)
    assert_true(s.poll() == Notification(1, p))
    assert_true(
      (Ok(c.session.request_response(p)) catch { e => Err(e) })
      is Err(@rs.NoLease),
    )
  })
}
