///|
test "metadata crosses both ways while a stream is paused without granting credit" {
  let (c, s) = pair()
  let p = @wire.payload(b"x")
  ignore(transfer(s, c.request_stream(p, 1).1))
  ignore(transfer(c, s.try_next(1, p)))
  assert_true(
    transfer(s, c.metadata_push(b"\x00\xff"))
    is [Deliver(MetadataPushed(b"\x00\xff"))],
  )
  assert_true(
    transfer(c, s.metadata_push(b"")) is [Deliver(MetadataPushed(b""))],
  )
  assert_eq((c.active_count(), s.active_count()), (1, 1))
  assert_true(
    (Some(s.try_next(1, p)) catch {
      WouldBlock => None
      e => raise e
    })
    is None,
  )
  ignore(transfer(s, c.request_n(1, 1)))
  assert_true(
    transfer(c, s.try_next(1, p, last=true))
    is [Deliver(Next(1, _)), Deliver(Completed(1))],
  )
  assert_eq(c.request_response(p).0, 3)
}

///|
test "ignore misaddressed pushes even for active streams" {
  let (c, s) = pair()
  ignore(transfer(s, c.request_response(@wire.payload(b"x")).1))
  assert_true(s.receive_bytes(b"\x00\x00\x00\x01\x31\x00x").is_empty())
  assert_true(c.receive_bytes(b"\x00\x00\x00\x03\x31\x00x").is_empty())
  assert_true(transfer(c, s.complete(1)) is [Deliver(Completed(1))])
  assert_true(c.is_open() && s.is_open())
}

///|
test "push respects connection lifetime, frame limit and pending write budget" {
  let s = server(limits=limits(max_frame=16, max_pending=17))
  assert_true(
    (Some(s.metadata_push(b"a")) catch {
      BadState => None
      e => raise e
    })
    is None,
  )
  ignore(s.receive(Setup(@wire.setup_params())))
  assert_true(s.metadata_push(b"12345678") is [Send(MetadataPush(_))])
  assert_true(
    (Some(s.metadata_push(b"123456789")) catch {
      WouldBlock => None
      e => raise e
    })
    is None,
  )
  assert_true(
    (Some(s.metadata_push(b"12345678901")) catch {
      InvalidPayload => None
      e => raise e
    })
    is None,
  )
  assert_eq(s.active_count(), 0)
  assert_true(
    s.receive_bytes(b"\x00\x00\x00\x00\x31\x0012345678901")
    is [Send(Failure(0, 0x101, _)), ..],
  )
  assert_true(
    (Some(s.metadata_push(b"x")) catch {
      BadState => None
      e => raise e
    })
    is None,
  )
  assert_true(s.receive(MetadataPush(b"after close")).is_empty())
}
