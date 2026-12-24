///|
fn main {
  try! ({
    let c = @rs.client()
    let s = @rs.server()
    guard c.start(0L) is [Send(setup)] else { fail("setup") }
    ignore(s.receive(setup))
    let (progress, a) = c.request_stream(@wire.payload(b"order/17/events"), 1)
    guard a is [Send(req)] else { fail("subscribe") }
    ignore(s.receive(req))
    guard s.try_next(progress, @wire.payload(b"packed")) is [Send(item)] &&
      c.receive(item) is [Deliver(Next(_, p))] else {
      fail("status")
    }
    println("status=\{@utf8.decode(p.data)}")
    for query in [b"missing", b"17"] {
      let (id, actions) = c.request_response(@wire.payload(query))
      guard actions is [Send(f)] && s.receive(f) is [Deliver(Requested(_, q))] else {
        fail("request")
      }
      if q.data == b"missing" {
        guard s.fail(id, b"not found") is [Send(err)] &&
          c.receive(err) is [Deliver(Failed(_, _, reason))] else {
          fail("error")
        }
        println("query=\{@utf8.decode(reason)}")
      } else {
        guard s.try_next(id, @wire.payload(b"17: book")) is [Send(reply)] &&
          c.receive(reply) is [Deliver(Next(_, detail)), Deliver(Completed(_))] else {
          fail("detail")
        }
        println("detail=\{@utf8.decode(detail.data)}")
      }
    }
    guard c.active_count() == 1 &&
      s.complete(progress) is [Send(done)] &&
      c.receive(done) is [Deliver(Completed(_))] else {
      fail("isolation")
    }
    println("progress complete")
  })
}
