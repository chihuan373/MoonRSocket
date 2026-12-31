///|
/// A permit authorizes a new stream, not each payload on that stream.
async fn leased(addr : @socket.Addr) -> Unit {
  let c = @tcp.connect(addr, params=@wire.setup_params(lease=true))
  defer c.shutdown()
  let s = c.session
  let q = @wire.payload(b"lease")
  guard c.poll() is Leased(ttl, 1, _) && ttl > 0 else { fail("no lease") }
  let (id, req) = s.request_stream(q, 1)
  c.dispatch(req)
  guard c.poll() is Next(i, p) && i == id && p.data == b"one" else {
    fail("first item")
  }
  guard (Ok(s.request_response(q)) catch { e => Err(e) }) is Err(@rs.NoLease) else {
    fail("exhausted lease allowed another request")
  }
  c.dispatch(s.request_n(id, 1))
  guard c.poll() is Next(i, p) &&
    i == id &&
    p.data == b"two" &&
    c.poll() is Completed(end) &&
    end == id &&
    s.active_count() == 0 else {
    fail("continuation")
  }
}

///|
/// Drop the transport after journalling a grant but before writing it.
/// Only a successful RESUME and replay can unblock the Java publisher.
async fn resume_stream(addr : @socket.Addr) -> Unit {
  let c = @tcp.connect(addr, params=@wire.setup_params(token=b"loopback-only"))
  defer c.shutdown()
  let s = c.session
  let (id, req) = s.request_stream(@wire.payload(b"resume"), 1)
  c.dispatch(req)
  guard c.poll() is Next(i, p) && i == id && p.data == b"one" else {
    fail("first item")
  }
  s.record_sent(s.request_n(id, 1))
  let (sent, received, _) = s.positions()
  guard received > 0L && c.detach() else { fail("detach") }
  let d = @tcp.reconnect(addr, s)
  defer d.shutdown()
  guard d.poll() is Next(i, p) &&
    i == id &&
    p.data == b"two" &&
    d.poll() is Completed(end) &&
    end == id else {
    fail("resumed stream")
  }
  guard s.positions().0 == sent &&
    s.positions().1 > received &&
    s.active_count() == 0 else {
    fail("position drift")
  }
  let (rpc, actions) = s.request_response(@wire.payload(b"barrier"))
  d.dispatch(actions)
  guard rpc == id + 2 &&
    d.poll() is Next(i, p) &&
    i == rpc &&
    p.data == b"ok" &&
    d.poll() is Completed(done) &&
    done == rpc else {
    fail("post-resume RPC")
  }
}
