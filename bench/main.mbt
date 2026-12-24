///|
fn report(
  name : String,
  start : @clock.Timestamp,
  count : Int32,
  bytes~ : Int32 = 0,
) -> Unit {
  let us = @clock.monotonic_clock_end(start)
  let ns = us * 1000.0 / count.to_double()
  let rate = count.to_double() * 1000000.0 / us
  let mb = bytes.to_double() * count.to_double() / us
  println(
    "\{name} ns/op=\{ns.to_int()} ops/s=\{rate.to_int()} MB/s=\{mb.to_int()}",
  )
}

///|
fn session_pair() -> (@rs.Session, @rs.Session) raise {
  let c = @rs.client()
  let s = @rs.server()
  guard c.start(0L) is [Send(setup)] else { fail("start") }
  ignore(s.receive(setup))
  (c, s)
}

///|
fn send(
  s : @rs.Session,
  actions : Array[@rs.Action],
) -> Array[@rs.Action] raise {
  guard actions is [Send(f)] else { fail("send") }
  s.receive(f)
}

///|
fn protocol() -> Unit raise {
  let bytes = Bytes::from_array(Array::make(1024, b'x'))
  let p = @wire.payload(bytes)
  let f = @wire.Frame::RequestResponse(1, p)
  let b = @wire.encode_frame(f)
  let mut total = 0
  let start = @clock.monotonic_clock_start()
  for _ in 0..<30000 {
    total += @wire.encode_frame(f).length()
  }
  report("encode", start, 30000, bytes=1024)
  let decode = @clock.monotonic_clock_start()
  for _ in 0..<30000 {
    guard @wire.decode_frame(b) is RequestResponse(_, q) else { fail("decode") }
    total += q.data.length()
  }
  report("decode", decode, 30000, bytes=1024)
  let tcp = @wire.wrap(b)
  for step in [16, 2048] {
    let framer = @wire.TcpFramer::new()
    let t = @clock.monotonic_clock_start()
    for _ in 0..<3000 {
      let mut pos = 0
      while pos < tcp.length() {
        let stop = (pos + step).min(tcp.length())
        total += framer.feed(tcp[pos:stop]).length()
        pos = stop
      }
    }
    framer.finish()
    report("framer-\{step}", t, 3000, bytes=tcp.length())
  }
  guard total == 30000 * (b.length() + 1024) + 6000 else { fail("codec count") }
  let (c, s) = session_pair()
  let churn = @clock.monotonic_clock_start()
  for _ in 0..<10000 {
    let (id, a) = c.request_response(p)
    ignore(send(s, a))
    ignore(send(c, s.complete(id)))
  }
  report("lifecycle", churn, 10000)
  for batch in [1, 32, 256] {
    let (id, req) = c.request_stream(p, batch)
    ignore(send(s, req))
    let t = @clock.monotonic_clock_start()
    for i in 0..<16384 {
      if i > 0 && i % batch == 0 {
        ignore(send(s, c.request_n(id, batch)))
      }
      ignore(send(c, s.try_next(id, p)))
    }
    report("stream-\{batch}", t, 16384, bytes=1024)
    ignore(send(s, c.cancel(id)))
  }
  let (id, a) = c.request_channel(p, 4096)
  guard send(s, a) is [Send(grant), ..] else { fail("channel") }
  ignore(c.receive(grant))
  ignore(send(c, s.request_n(id, 4095)))
  let ch = @clock.monotonic_clock_start()
  for _ in 0..<4096 {
    ignore(send(s, c.try_next(id, p)))
    ignore(send(c, s.try_next(id, p)))
  }
  report("channel-items", ch, 8192, bytes=1024)
  ignore(send(s, c.cancel(id)))
  let parallel = @clock.monotonic_clock_start()
  let ids = []
  for _ in 0..<64 {
    let (key, req) = c.request_channel(p, 64)
    guard send(s, req) is [Send(first), ..] else { fail("parallel channel") }
    ignore(c.receive(first))
    ignore(send(c, s.request_n(key, 63)))
    ids.push(key)
  }
  for _ in 0..<64 {
    for key in ids {
      ignore(send(s, c.try_next(key, p)))
      ignore(send(c, s.try_next(key, p)))
    }
  }
  for key in ids {
    ignore(send(s, c.cancel(key)))
  }
  report("channel-64", parallel, 8192, bytes=1024)
  let large = Bytes::from_array(Array::make(65536, b'a'))
  let parts = @wire.fragment(FireAndForget(1, @wire.payload(large)), 1024)
  let frag = @clock.monotonic_clock_start()
  for _ in 0..<500 {
    let assembly = @wire.Assembly::start(parts[0], 65536)
    for j in 1..<parts.length() {
      ignore(assembly.feed(parts[j]))
    }
    guard assembly.size() == 65536 else { fail("assembly") }
  }
  report("reassemble-64KiB", frag, 500, bytes=65536)
  let r = @rs.client(params=@wire.setup_params(token=b"bench-only"))
  let peer = @rs.server()
  ignore(send(peer, r.start(0L)))
  for _ in 0..<32 {
    r.record_sent(r.fire_and_forget(p).1)
  }
  let restart = @clock.monotonic_clock_start()
  for i in 0..<2000 {
    let now = i.to_int64()
    guard r.suspend(now) && peer.suspend(now) else { fail("pause") }
    guard peer.restore(r.begin_resume(now), now) is [Send(ok)] else {
      fail("server resume")
    }
    guard r.restore(ok, now).length() == 32 else { fail("replay") }
  }
  report("resume-plan-32", restart, 2000)
  println(
    "replay_bytes=\{r.positions().0} reassembled_bytes=65536 active=\{c.active_count()+s.active_count()}",
  )
}

///|
async fn loopback() -> Unit {
  @async.with_task_group() <| g => {
    let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
    defer listener.close()
    let peer = g.spawn(() => {
      let s = @tcp.accept(listener)
      defer s.shutdown()
      guard s.poll() is Ready(_) else { fail("setup") }
      for _ in 0..<1100 {
        guard s.poll() is Requested(id, p) else { fail("rpc") }
        s.dispatch(s.session.try_next(id, p))
      }
    })
    let c = @tcp.connect(listener.local_addr())
    defer c.shutdown()
    let p = @wire.payload(b"0123456789abcdef")
    let times : Array[Double] = []
    for i in 0..<1100 {
      let t = @clock.monotonic_clock_start()
      c.dispatch(c.session.request_response(p).1)
      guard c.poll() is Next(_, q) && q == p && c.poll() is Completed(_) else {
        fail("reply")
      }
      if i >= 100 {
        times.push(@clock.monotonic_clock_end(t))
      }
    }
    peer.wait()
    let mut sum = 0.0
    for time in times {
      sum += time
    }
    times.sort()
    println(
      "tcp-rpc qps=\{(1000000000.0/sum).to_int()} us p50=\{times[499]} p95=\{times[949]} p99=\{times[989]}",
    )
  }
}

///|
async fn reconnect_time() -> Unit {
  @async.with_task_group() <| g => {
    let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
    defer listener.close()
    let peer = g.spawn(() => {
      let mut s = @tcp.accept(listener)
      guard s.poll() is Ready(_) else { fail("setup") }
      for _ in 0..<25 {
        guard s.poll() is Requested(id, _) else { fail("warm rpc") }
        s.dispatch(s.session.complete(id))
        let suspended = try {
          ignore(s.poll())
          false
        } catch {
          @tcp.SuspendedConnection => true
          e => raise e
        }
        guard suspended else { fail("suspend") }
        s = @tcp.resume_accept(listener, s.session)
      }
      s.shutdown()
    })
    let addr = listener.local_addr()
    let mut c = @tcp.connect(
      addr,
      params=@wire.setup_params(token=b"local-benchmark"),
    )
    let mut us = 0.0
    for _ in 0..<25 {
      c.dispatch(c.session.request_response(@wire.payload(b"x")).1)
      guard c.poll() is Completed(_) && c.detach() else { fail("detach") }
      let ts = @clock.monotonic_clock_start()
      c = @tcp.reconnect(addr, c.session)
      us += @clock.monotonic_clock_end(ts)
    }
    c.shutdown()
    peer.wait()
    println("tcp-resume mean_us=\{us/25.0}")
  }
}

///|
async fn main {
  @async.with_timeout(120000, () => {
    for i in 0..<4 {
      println("round \{i}")
      protocol()
      loopback()
      reconnect_time()
    }
  })
}
