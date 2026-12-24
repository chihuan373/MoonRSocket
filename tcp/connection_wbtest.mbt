///|
async test "one-byte writes, two-byte reads, one credit and clean EOF" {
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| g => {
      let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
      defer listener.close()
      let peer = g.spawn(() => {
        let s = connection(
          listener.accept(),
          @rs.server(),
          read_size=2,
          write_size=1,
        )
        defer s.shutdown()
        assert_true(s.poll() is Ready(_))
        guard s.poll() is Subscribed(id, 1, p) else { fail("subscription") }
        s.dispatch(s.session.try_next(id, p))
        assert_true(s.poll() is Closed(0, _))
        assert_eq(s.session.active_count(), 0)
        assert_true(s.session.is_closed())
      })
      let c = connection(
        @socket.Tcp::connect(listener.local_addr()),
        @rs.client(),
        read_size=1,
        write_size=2,
      )
      defer c.shutdown()
      c.dispatch(c.session.start(c.now))
      let msg = @wire.payload(b"test", metadata=b"m")
      c.dispatch(c.session.request_stream(msg, 1).1)
      assert_true(c.poll() == Next(1, msg))
      c.shutdown()
      assert_eq(c.session.active_count(), 0)
      peer.wait()
    }
  })
}

///|
async test "disconnect after a partial frame clears pending RPC" {
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| g => {
      let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
      defer listener.close()
      let peer = g.spawn(() => {
        let s = accept(listener)
        defer s.shutdown()
        assert_true(s.poll() is Ready(_))
        assert_true(s.poll() is Requested(1, _))
        s.socket.write(b"\x00\x00\x06\x00")
      })
      let c = connect(listener.local_addr())
      defer c.shutdown()
      c.dispatch(c.session.request_response(@wire.payload(b"q")).1)
      let truncated = try {
        ignore(c.poll())
        false
      } catch {
        @wire.Truncated("tcp_body", 4) => true
        e => raise e
      }
      assert_true(truncated && c.session.is_closed())
      assert_eq(c.session.active_count(), 0)
      peer.wait()
    }
  })
}

///|
async test "idle client drives real heartbeat before a reply" {
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| g => {
      let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
      defer listener.close()
      let peer = g.spawn(() => {
        let s = accept(listener)
        defer s.shutdown()
        assert_true(s.poll() is Ready(_))
        assert_true(s.poll() is Requested(1, _))
        // Read the next body directly to establish that a timer really fired.
        let ping = s.socket.read_exactly(17)
        assert_eq(ping[:3].to_owned(), b"\x00\x00\x0e")
        let heartbeat = @wire.decode_frame(ping[3:].to_owned())
        assert_true(heartbeat is Keepalive(true, 0L, _))
        s.dispatch(s.session.receive(heartbeat))
        s.dispatch(s.session.complete(1))
        assert_true(s.poll() is Closed(0, _))
      })
      let c = connect(
        listener.local_addr(),
        params=@wire.setup_params(interval_ms=150, lifetime_ms=3000),
      )
      defer c.shutdown()
      c.dispatch(c.session.request_response(@wire.payload(b"q")).1)
      assert_true(c.poll() is Completed(1))
      c.shutdown()
      peer.wait()
    }
  })
}

///|
async test "TCP replacement replays a lost request and keeps the same live subscription" {
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| g => {
      let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
      defer listener.close()
      let peer = g.spawn(() => {
        let a = accept(listener)
        defer a.shutdown()
        assert_true(a.poll() is Ready(_))
        assert_true(a.poll() is Subscribed(1, 1, _))
        let lost = try {
          ignore(a.poll())
          false
        } catch {
          SuspendedConnection => true
          e => raise e
        }
        assert_true(lost)
        let b = resume_accept(listener, a.session)
        defer b.shutdown()
        assert_true(b.poll() is Requested(3, _))
        b.dispatch(b.session.try_next(3, @wire.payload(b"replayed")))
        b.dispatch(b.session.complete(1))
      })
      let addr = listener.local_addr()
      let c = connect(addr, params=@wire.setup_params(token=b"fixture-token"))
      defer c.shutdown()
      let p = @wire.payload(b"price")
      c.dispatch(c.session.request_stream(p, 1).1)
      // Failure injection after the transport accepted a request but before writing it.
      c.session.record_sent(c.session.request_response(p).1)
      let sent = c.session.positions().0
      assert_true(c.detach())
      let d = reconnect(addr, c.session)
      defer d.shutdown()
      assert_true(d.poll() is Next(3, q) && q.data == b"replayed")
      assert_true(d.poll() is Completed(3))
      assert_true(d.poll() is Completed(1))
      assert_eq(d.session.active_count(), 0)
      assert_eq(d.session.positions().0, sent)
      peer.wait()
    }
  })
}

///|
async test "loopback batches up to 128 RPCs and replies in reverse order" {
  @async.with_timeout(15000, () => {
    @async.with_task_group() <| g => {
      let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
      defer listener.close()
      let sizes = [1, 16, 64, 128]
      let peer = g.spawn(() => {
        let s = accept(listener)
        defer s.shutdown()
        guard s.poll() is Ready(_) else { fail("setup") }
        for n in sizes {
          let ids = []
          for _ in 0..<n {
            guard s.poll() is Requested(id, _) else { fail("request") }
            ids.push(id)
          }
          assert_eq(s.session.active_count(), n)
          for i in 0..<n {
            s.dispatch(s.session.complete(ids[n - 1 - i]))
          }
        }
      })
      let c = connect(listener.local_addr())
      defer c.shutdown()
      for n in sizes {
        let ids = []
        for _ in 0..<n {
          let (id, a) = c.session.request_response(@wire.payload(b"x"))
          ids.push(id)
          c.dispatch(a)
        }
        assert_eq(c.session.active_count(), n)
        for i in 0..<n {
          assert_true(c.poll() == Completed(ids[n - 1 - i]))
        }
        assert_eq(c.session.active_count(), 0)
      }
      peer.wait()
    }
  })
}
