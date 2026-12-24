///|
priv struct Permit {
  mut start : Int64
  mut ttl : Int32
  mut remaining : Int32
}

///|
fn permit() -> Permit {
  { start: 0L, ttl: 0, remaining: 0, }
}

///|
fn Permit::reset(
  self : Permit,
  now : Int64,
  ttl : Int32,
  count : Int32,
) -> Unit {
  self.start = now
  self.ttl = ttl
  self.remaining = count
}

///|
fn Permit::take(self : Permit, now : Int64) -> Bool {
  if self.remaining <= 0 || now - self.start >= self.ttl.to_int64() {
    return false
  }
  self.remaining -= 1
  true
}

///|
/// Both responders grant an initial minute with a request budget equal to max_streams.
fn Session::initial_lease(self : Session) -> Action {
  self.inbound.reset(self.now, 60000, self.limits.max_streams)
  Send(Lease(60000, self.limits.max_streams, None))
}

///|
/// Replace the peer's remaining request allowance. Zero pauses new requests.
pub fn Session::lease(
  self : Session,
  ttl_ms : Int32,
  count : Int32,
  metadata? : Bytes,
) -> Array[Action] raise SessionError {
  if !self.is_open() || !self.params.lease {
    raise BadState
  }
  let f = @wire.Frame::Lease(ttl_ms, count, metadata)
  self.validate_outbound(f)
  self.inbound.reset(self.now, ttl_ms, count)
  [Send(f)]
}
