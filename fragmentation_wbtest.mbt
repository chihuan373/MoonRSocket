///|
test "two requests finish in reverse order, fragmented item spends just one credit" {
  let lim = limits(max_frame=80)
  let c = client(limits=lim)
  let s = server(limits=lim)
  ignore(transfer(s, c.start(0L)))
  let data = Bytes::from_array(Array::make(120, b'x'))
  let p = @wire.payload(data, metadata=data)
  let (_, a) = c.request_stream(p, 1)
  let (_, b) = c.request_response(p)
  ignore(transfer(s, [a[0]]))
  for act in b {
    ignore(transfer(s, [act]))
  }
  for i in 1..<a.length() {
    let out = transfer(s, [a[i]])
    if i == a.length() - 1 {
      assert_true(out == [Deliver(Subscribed(1, 1, p))])
    }
  }
  assert_eq(s.buffered_bytes(), 0)
  let parts = s.try_next(1, p)
  assert_true(parts.length() > 1)
  for act in parts {
    ignore(transfer(c, [act]))
  }
  assert_true(c.streams.get(1) is Some(Many(0L)))
  assert_true((Some(s.try_next(1, p)) catch { _ => None }) is None)
  assert_eq(c.buffered_bytes(), 0)
}

///|
test "cancel and aggregate limit reclaim only the affected partial message" {
  let s = server(limits=limits(max_reassembly=5))
  ignore(s.receive(Setup(@wire.setup_params())))
  for id in [1, 3] {
    ignore(s.receive(Fragment(RequestResponse(id, @wire.payload(b"ab")))))
  }
  assert_eq(s.buffered_bytes(), 4)
  assert_true(
    s.receive(Next(1, @wire.payload(b"xx"), false))
    is [Send(Failure(1, 0x204, _))],
  )
  assert_eq(s.buffered_bytes(), 2)
  ignore(s.receive(Cancel(3)))
  assert_eq(s.buffered_bytes(), 0)
  assert_true(s.receive(Next(3, @wire.payload(b"late"), false)).is_empty())
  assert_true(s.is_open())
}
