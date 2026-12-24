///|
pub fn Session::buffered_bytes(self : Session) -> Int32 {
  self.buffered
}

///|
fn Session::drop_partial(self : Session, id : Int32) -> Unit {
  if self.partials.remove_and_get(id) is Some(a) {
    self.buffered -= a.size()
  }
}

///|
fn Session::outgoing(
  self : Session,
  f : @wire.Frame,
) -> Array[Action] raise SessionError {
  guard @wire.parts(f) is Some((_, p, _)) else { raise InvalidPayload }
  if p.data.length() >
    self.limits.max_message - p.metadata.unwrap_or(b"").length() {
    raise InvalidPayload
  }
  let frames = @wire.fragment(f, self.limits.max_frame) catch {
    _ => raise InvalidPayload
  }
  let mut available = self.limits.max_pending
  let out : Array[Action] = []
  for item in frames {
    let b = @wire.encode_frame(item) catch { _ => raise InvalidPayload }
    if b.length() + 3 > available {
      raise WouldBlock
    }
    available -= b.length() + 3
    out.push(Send(item))
  }
  out
}

///|
fn Session::reject_piece(self : Session, id : Int32) -> Array[Action] {
  self.drop_partial(id)
  let actions : Array[Action] = [
    Send(Failure(id, 0x204, b"fragment limit or order")),
  ]
  if self.streams.remove_and_get(id) is Some(_) {
    actions.push(Deliver(Failed(id, 0x204, b"fragment limit or order")))
  }
  actions
}

///|
/// Reserve request IDs at the first fragment so interleaved requests may finish out of order.
fn Session::assemble(self : Session, f : @wire.Frame) -> Array[Action] {
  match f {
    Cancel(id) if self.partials.contains(id) => {
      self.drop_partial(id)
      if self.streams.remove_and_get(id) is Some(_) {
        return [Deliver(Cancelled(id))]
      }
      return []
    }
    Failure(id, _, _) => self.drop_partial(id)
    Complete(id) =>
      if self.partials.contains(id) {
        return self.reject_piece(id)
      }
    _ => ()
  }
  let inner = match f {
    Fragment(g) => g
    _ => f
  }
  guard @wire.parts(inner) is Some((id, p, _)) else { return self.handle(f) }
  let bytes = p.data.length() + p.metadata.unwrap_or(b"").length()
  if !(inner is Next(_, _, _)) {
    if self.streams.contains(id) || self.partials.contains(id) {
      return []
    }
    // A peer may restart its sequence after exhaustion, skipping live IDs.
    let max_peer = if self.is_client { 2147483646 } else { 2147483647 }
    if id <= self.last_peer &&
      self.last_peer >=
      max_peer - 2 * (self.streams.length() + self.partials.length()) {
      let mut next = self.last_peer.to_int64() + 2L
      while next <= max_peer.to_int64() &&
            (
              self.streams.contains(next.to_int()) ||
              self.partials.contains(next.to_int())
            ) {
        next += 2L
      }
      if next > max_peer.to_int64() {
        self.last_peer = 0
      }
    }
    if self.local_id(id) || id <= self.last_peer {
      return self.end_session(0x101, b"invalid request stream id", true)
    }
    self.last_peer = id
    // Check at the opening frame. An already started request may finish draining.
    if self.draining {
      return [Send(Failure(id, 0x202, b"draining"))]
    }
    if self.params.lease && !self.inbound.take(self.now) {
      return [Send(Failure(id, 0x202, b"lease exhausted"))]
    }
  } else if self.partials.get(id) is Some(a) {
    if bytes > self.limits.max_reassembly - self.buffered {
      return self.reject_piece(id)
    }
    let full = a.feed(f) catch { _ => return self.reject_piece(id) }
    self.buffered += bytes
    if full is Some(msg) {
      self.drop_partial(id)
      return self.handle(msg)
    }
    return []
  } else {
    // Apply the same direction checks to the first fragment and a whole NEXT.
    // Otherwise an ignored item can pin a buffer and block graceful shutdown.
    match self.streams.get(id) {
      Some(Channel(d)) => if d.rx_done { return [] }
      Some(Unary) | Some(Many(_)) => if !self.local_id(id) { return [] }
      _ => return []
    }
  }
  if bytes > self.limits.max_message {
    return self.reject_piece(id)
  }
  if f is Fragment(_) {
    if self.partials.length() >= self.limits.max_streams ||
      bytes > self.limits.max_reassembly - self.buffered {
      return self.reject_piece(id)
    }
    let a = @wire.Assembly::start(f, self.limits.max_message) catch {
      _ => return self.reject_piece(id)
    }
    self.partials[id] = a
    self.buffered += bytes
    return []
  }
  self.handle(f)
}
