///|
/// The same checks run against a local MoonBit responder or a Java server.
async fn exercise(addr : @socket.Addr) -> Unit {
  let c = @tcp.connect(addr)
  defer c.shutdown()
  let session = c.session
  let (id, request) = session.request_stream(@wire.payload(b"prices"), 2)
  c.dispatch(request)
  let expected = [b"A", b"B", b"C", b"D"]
  for i in 0..<4 {
    if i == 2 {
      c.dispatch(session.metadata_push(b"region=cn"))
      guard c.poll() is MetadataPushed(b"schema=2") &&
        session.active_count() == 1 else {
        fail("server metadata")
      }
      println("stream 0: METADATA_PUSH sent region=cn, received schema=2")
      let (rpc, actions) = session.request_response(@wire.payload(b"ping"))
      c.dispatch(actions)
      guard c.poll() is Next(other, p) && other == rpc && p.data == b"pong" else {
        fail("RPC response")
      }
      guard c.poll() is Completed(done) && done == rpc else {
        fail("RPC termination")
      }
      println("stream \{rpc}: pong while stream \{id} is paused")
      c.dispatch(session.request_n(id, 2))
      println("stream \{id}: REQUEST_N 2")
    }
    guard c.poll() is Next(stream, item) &&
      stream == id &&
      item.data == expected[i] else {
      fail("unexpected item")
    }
    println("stream \{id}: \{@utf8.decode(item.data)}")
  }
  c.dispatch(session.cancel(id))
  println("stream \{id}: CANCEL")
  let (empty, empty_actions) = session.request_response(@wire.payload(b"empty"))
  c.dispatch(empty_actions)
  guard c.poll() is Completed(ended) && ended == empty else {
    fail("empty result")
  }
  println("stream \{empty}: COMPLETE without data")
  let (bad, fail_actions) = session.request_response(@wire.payload(b"fail"))
  c.dispatch(fail_actions)
  guard c.poll() is Failed(failed, 0x201, reason) &&
    failed == bad &&
    reason == b"bad" else {
    fail("stream error")
  }
  println("stream \{bad}: APPLICATION_ERROR bad")
  guard session.active_count() == 0 && session.is_open() else {
    fail("leaked client stream")
  }
  println("client: active=0, connection open")
}

///|
async fn serve(listener : @socket.TcpServer) -> Unit {
  let s = @tcp.accept(listener)
  defer s.shutdown()
  let session = s.session
  guard s.poll() is Ready(_) else { fail("no SETUP") }
  guard s.poll() is Subscribed(1, 2, p) && p.data == b"prices" else {
    fail("subscription")
  }
  for item in [b"A", b"B"] {
    s.dispatch(session.try_next(1, @wire.payload(item)))
  }
  let blocked = try {
    ignore(session.try_next(1, @wire.payload(b"C")))
    false
  } catch {
    @rs.WouldBlock => true
    e => raise e
  }
  guard blocked else { fail("third item bypassed backpressure") }
  guard s.poll() is MetadataPushed(b"region=cn") && session.active_count() == 1 else {
    fail("client metadata")
  }
  s.dispatch(session.metadata_push(b"schema=2"))
  guard s.poll() is Requested(3, q) && q.data == b"ping" else { fail("ping") }
  s.dispatch(session.try_next(3, @wire.payload(b"pong")))
  guard s.poll() is Granted(1, 2) else { fail("credit") }
  for item in [b"C", b"D"] {
    s.dispatch(session.try_next(1, @wire.payload(item)))
  }
  guard s.poll() is Cancelled(1) else { fail("cancel") }
  guard session.active_count() == 0 else { fail("leaked subscription") }
  guard s.poll() is Requested(5, e) && e.data == b"empty" else { fail("empty") }
  s.dispatch(session.complete(5))
  guard s.poll() is Requested(7, f) && f.data == b"fail" else { fail("fail") }
  s.dispatch(session.fail(7, b"bad"))
  guard session.active_count() == 0 else { fail("leaked server stream") }
  guard s.poll() is Closed(0, _) else { fail("expected clean EOF") }
  println("server: C blocked until grant, E never sent, active=0")
}

///|
async fn main {
  @async.with_timeout(15000, () => {
    let args = @env.args()
    if args.length() == 2 {
      exercise(@socket.Addr::parse("127.0.0.1:\{args[1]}"))
    } else {
      @async.with_task_group() <| group => {
        let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
        defer listener.close()
        let peer = group.spawn(() => serve(listener))
        exercise(listener.local_addr())
        peer.wait()
      }
    }
  })
}
