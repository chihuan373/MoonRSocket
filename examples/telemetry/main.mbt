///|
fn main {
  try! ({
    let opts = @rs.limits(max_frame=96)
    let c = @rs.client(
      params=@wire.setup_params(token=b"demo-only"),
      limits=opts,
    )
    let s = @rs.server(limits=opts)
    guard c.start(0L) is [Send(setup)] else { fail("setup") }
    ignore(s.receive(setup))
    guard s.metadata_push(b"schema=2") is [Send(meta)] &&
      c.receive(meta) is [Deliver(MetadataPushed(m))] else {
      fail("schema")
    }
    println(@utf8.decode(m))
    let (id, open) = c.request_channel(@wire.payload(b"sensor-7"), 1)
    c.record_sent(open)
    guard open is [Send(f)] else { fail("open") }
    let accepted = s.receive(f)
    s.record_sent(accepted)
    guard accepted is [Send(grant), Deliver(ChannelOpened(_, _, _, _))] else {
      fail("channel")
    }
    ignore(c.receive(grant))
    let bytes = Bytes::from_array(Array::make(512, b'x'))
    let packets = c.try_next(id, @wire.payload(bytes), last=true)
    c.record_sent(packets)
    guard packets[0] is Send(first) else { fail("first") }
    ignore(s.receive_bytes(@wire.encode_frame(first)))
    guard c.suspend(1L) &&
      s.suspend(1L) &&
      s.restore(c.begin_resume(2L), 2L) is [Send(ok)] else {
      fail("resume")
    }
    let replay = c.restore(ok, 2L)
    guard replay.length() == packets.length() - 1 else { fail("position") }
    for a in replay {
      guard a is Send(part) else { fail("part") }
      let events = s.receive_bytes(@wire.encode_frame(part))
      if !events.is_empty() {
        guard events is [Deliver(Next(_, p)), Deliver(Completed(_))] &&
          p.data == bytes else {
          fail("data")
        }
        println("received=\{p.data.length()} replayed=\{replay.length()}")
      }
    }
    let ack = s.try_next(id, @wire.payload(b"stored"), last=true)
    s.record_sent(ack)
    guard ack is [Send(reply)] &&
      c.receive(reply) is [Deliver(Next(_, result)), Deliver(Completed(_))] else {
      fail("reply")
    }
    println(@utf8.decode(result.data))
  })
}
