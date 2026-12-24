///|
fn main {
  try! ({
    let c = @rs.client()
    let s = @rs.server()
    guard c.start(0L) is [Send(setup)] else { fail("setup") }
    ignore(s.receive(setup))
    let (id, a) = c.request_stream(@wire.payload(b"prices"), 2)
    guard a is [Send(req)] else { fail("request") }
    ignore(s.receive(req))
    for price in [b"101", b"102", b"103"] {
      let p = @wire.payload(price)
      if price == b"103" {
        let blocked = try {
          ignore(s.try_next(id, p))
          false
        } catch {
          @rs.WouldBlock => true
          e => raise e
        }
        guard blocked else { fail("unbounded publisher") }
        println("paused after 2")
        guard c.request_n(id, 1) is [Send(grant)] else { fail("grant") }
        ignore(s.receive(grant))
      }
      guard s.try_next(id, p) is [Send(f)] &&
        c.receive(f) == [Deliver(Next(id, p))] else {
        fail("price")
      }
      println("price=\{@utf8.decode(price)}")
    }
    guard c.cancel(id) is [Send(stop)] &&
      s.receive(stop) is [Deliver(Cancelled(_))] else {
      fail("cancel")
    }
    println("cancelled, active=\{s.active_count()}")
  })
}
