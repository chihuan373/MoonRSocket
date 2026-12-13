///|
test "cancellation wins over in-flight last item, late errors and duplicate close" {
  let (c, s) = pair()
  let p = @wire.payload(b"x")
  ignore(transfer(s, c.request_stream(p, 1).1))
  let late = s.try_next(1, p, last=true)
  assert_true(transfer(s, c.cancel(1)).is_empty())
  assert_true(transfer(c, late).is_empty())
  assert_true(c.cancel(1).is_empty())
  assert_true(c.receive(Failure(1, 0x201, b"late")).is_empty())
  assert_true(s.receive(Cancel(0)).is_empty())
  assert_true(c.receive(Next(0, p, true)).is_empty())
  ignore(transfer(s, c.request_response(p).1))
  assert_true(transfer(s, c.cancel(3)) is [Deliver(Cancelled(3))])
  assert_true((Some(s.try_next(3, p)) catch { _ => None }) is None)
  ignore(transfer(s, c.request_stream(p, 1).1))
  ignore(s.close())
  ignore(c.close())
  assert_true(c.close().is_empty() && s.close().is_empty())
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}

///|
test "peer capacity is stream-local; local capacity doesn't spend stream ids" {
  let c = client(limits=limits(max_streams=2))
  let s = server(limits=limits(max_streams=1))
  ignore(transfer(s, c.start(0L)))
  let p = @wire.payload(b"q")
  ignore(transfer(s, c.request_stream(p, 1).1))
  let denied = transfer(s, c.request_response(p).1)
  assert_true((Some(c.request_response(p)) catch { _ => None }) is None)
  assert_true(transfer(c, denied) is [Deliver(Failed(3, 0x202, _))])
  ignore(transfer(s, c.cancel(1)))
  assert_true(
    transfer(s, c.request_response(p).1) is [Deliver(Requested(5, _))],
  )
  assert_true(s.receive(RequestResponse(5, p)).is_empty())
  assert_eq(s.active_count(), 1)
  assert_true(
    s.receive(RequestResponse(3, p)) is [Send(Failure(0, 0x101, _)), ..],
  )
  assert_eq(s.active_count(), 0)
}

///|
test "refusing oversized output never spends credit" {
  let c = client()
  let s = server(limits=limits(max_pending=80, max_frame=128))
  ignore(transfer(s, c.start(0L)))
  ignore(transfer(s, c.request_stream(@wire.payload(b"q"), 1).1))
  let big = @wire.payload(Bytes::from_array(Array::make(80, b'x')))
  assert_true(
    try {
      ignore(s.try_next(1, big))
      false
    } catch {
      WouldBlock => true
      _ => false
    },
  )
  assert_true(s.streams.get(1) is Some(Many(1L)))
  assert_true(
    transfer(c, s.try_next(1, @wire.payload(b"fits"))) is [Deliver(Next(1, _))],
  )
  assert_true(
    s.receive_bytes(Bytes::from_array(Array::make(129, b'x')))
    is [Send(Failure(0, 0x101, _)), ..],
  )
}

///|
test "two credits, other stream, two more, cancel before E" {
  let (c, s) = pair()
  let p = @wire.payload(b"prices")
  ignore(transfer(s, c.request_stream(p, 2).1))
  let got = []
  for b in [b"A", b"B", b"C", b"D", b"E"] {
    if b == b"C" {
      assert_true(
        (Some(s.try_next(1, @wire.payload(b))) catch { _ => None }) is None,
      )
      ignore(transfer(s, c.request_response(p).1))
      assert_true(
        transfer(c, s.try_next(3, p))
        is [Deliver(Next(3, _)), Deliver(Completed(3))],
      )
      ignore(transfer(s, c.request_n(1, 2)))
    }
    if b == b"E" {
      assert_true(transfer(s, c.cancel(1)) is [Deliver(Cancelled(1))])
      assert_true(
        (Some(s.try_next(1, @wire.payload(b))) catch { _ => None }) is None,
      )
    } else {
      guard transfer(c, s.try_next(1, @wire.payload(b)))
        is [Deliver(Next(1, item))] else {
        fail("item")
      }
      got.push(item.data)
    }
  }
  assert_eq(got, [b"A", b"B", b"C", b"D"])
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}
