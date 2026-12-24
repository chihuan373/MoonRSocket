///|
test "symmetric leases gate all new interactions, renew and expire at the boundary" {
  let c = client(params=@wire.setup_params(lease=true))
  let s = server()
  guard c.start(0L) is [Send(setup), Send(first)] else { fail("missing lease") }
  guard s.receive_bytes(@wire.encode_frame(setup))
    is [Send(reply), Deliver(Ready(_))] else {
    fail("setup")
  }
  let p = @wire.payload(b"x")
  for endpoint in [c, s] {
    assert_true(
      (Some(endpoint.fire_and_forget(p)) catch {
        NoLease => None
        e => raise e
      })
      is None,
    )
  }
  ignore(s.receive(first))
  ignore(c.receive(reply))
  assert_true(
    transfer(c, s.lease(10, 1, metadata=b"tag"))
    is [Deliver(Leased(10, 1, Some(b"tag")))],
  )
  ignore(transfer(s, c.request_stream(p, 1).1))
  assert_true((Some(c.request_channel(p, 1)) catch { _ => None }) is None)
  ignore(transfer(s, c.request_n(1, 1)))
  assert_true(s.receive(RequestResponse(3, p)) is [Send(Failure(3, 0x202, _))])
  ignore(transfer(c, s.lease(10, 2)))
  ignore(c.tick(10L))
  assert_true((Some(c.request_response(p)) catch { _ => None }) is None)
  ignore(transfer(c, s.lease(10, 0)))
  assert_true((Some(c.fire_and_forget(p)) catch { _ => None }) is None)
  ignore(transfer(c, s.lease(1, 1)))
  assert_eq(c.fire_and_forget(p).0, 3)
  assert_eq(s.request_response(p).0, 2)
}
