///|
async fn serve(addr : @socket.Addr) -> Unit {
  let listener = @socket.TcpServer(addr)
  defer listener.close()
  let c = @tcp.accept(listener)
  defer c.shutdown()
  let s = c.session
  let mut received : Bytes? = None
  let mut cancelled = 0
  let mut notifications = 0
  while true {
    match c.poll() {
      Ready(_) => ()
      Notification(_, p) => {
        received = Some(p.data)
        notifications += 1
      }
      Requested(id, p) => {
        guard received == Some(p.data) else { fail("missing notification") }
        received = None
        c.dispatch(s.try_next(id, p))
      }
      Subscribed(id, _, p) =>
        if p.data == b"pause" {
          c.dispatch(s.try_next(id, p))
        } else {
          c.dispatch(s.try_next(id, p))
          c.dispatch(s.try_next(id, p, last=true))
        }
      ChannelOpened(id, _, p, _) => c.dispatch(s.try_next(id, p))
      Next(id, p) => c.dispatch(s.try_next(id, p, last=true))
      Completed(_) | Granted(_, _) => ()
      MetadataPushed(m) => {
        guard m == b"\x00\xff" && s.active_count() == 2 else {
          fail("paused pushes")
        }
        c.dispatch(s.metadata_push(m))
      }
      Cancelled(_) => cancelled += 1
      Closed(_, _) => break
      _ => fail("unexpected server event")
    }
  }
  guard cancelled == 2 && notifications == 4 else {
    fail("lost cancellations or FNF")
  }
}

///|
async fn run_client(addr : @socket.Addr) -> Unit {
  let c = @tcp.connect(addr, limits=@rs.limits(max_frame=256))
  defer c.shutdown()
  let s = c.session
  for data in [b"", b"hello", Bytes::from_array(Array::make(2048, b'x'))] {
    let p = @wire.payload(data)
    c.dispatch(s.fire_and_forget(p).1)
    let (id, a) = s.request_response(p)
    c.dispatch(a)
    guard c.poll() is Next(i, q) && i == id && q.data == data else {
      fail("rpc")
    }
    guard c.poll() is Completed(_) else { fail("rpc end") }
    let (sub, b) = s.request_stream(p, 2)
    c.dispatch(b)
    for _ in 0..<2 {
      guard c.poll() is Next(i, q) && i == sub && q.data == data else {
        fail("stream")
      }
    }
    guard c.poll() is Completed(_) else { fail("stream end") }
    let (ch, opening) = s.request_channel(p, 2)
    c.dispatch(opening)
    let mut sent = false
    let mut count = 0
    while true {
      match c.poll() {
        Granted(i, _) if i == ch && !sent => {
          c.dispatch(s.try_next(i, @wire.payload(b"end"), last=true))
          sent = true
        }
        Granted(_, _) => ()
        Next(i, q) if i == ch => {
          guard q.data == (if count == 0 { data } else { b"end" }) else {
            fail("echo")
          }
          count += 1
        }
        Completed(i) if i == ch => break
        _ => fail("channel event")
      }
    }
    guard sent && count == 2 && s.active_count() == 0 else {
      fail("channel end")
    }
  }
}

///|
async fn main {
  @async.with_timeout(25000, () => {
    let args = @env.args()
    let addr = @socket.Addr::parse("127.0.0.1:\{args[2]}")
    match args[1] {
      "server" => serve(addr)
      "client" => run_client(addr)
      "lease" => leased(addr)
      "resume" => resume_stream(addr)
      _ => fail("expected server, client, lease or resume")
    }
  })
}
