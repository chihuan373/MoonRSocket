///|
/// Request additional data, retaining a mirror of the peer's credit.
pub fn Session::request_n(
  self : Session,
  id : Int32,
  n : Int32,
) -> Array[Action] raise SessionError {
  if !self.is_open() {
    raise BadState
  }
  if self.streams.get(id) is Some(Channel(d)) {
    if d.rx_done {
      raise BadState
    }
    guard @flow.add(d.rx, n) is Some(next) else { raise BadDemand }
    d.rx = next
    return [Send(RequestN(id, n))]
  }
  if !self.is_open() || !self.local_id(id) {
    raise BadState
  }
  guard self.streams.get(id) is Some(Many(current)) else {
    raise UnknownStream(id)
  }
  guard @flow.add(current, n) is Some(next) else { raise BadDemand }
  self.streams[id] = Many(next)
  [Send(RequestN(id, n))]
}

///|
fn Session::grant(self : Session, id : Int32, n : Int32) -> Array[Action] {
  if !self.is_open() {
    return []
  }
  if self.streams.get(id) is Some(Channel(d)) {
    if d.tx_done {
      return []
    }
    guard @flow.add(d.tx, n) is Some(next) else {
      self.drop_partial(id)
      self.streams.remove(id)
      return [
        Send(Failure(id, 0x204, b"bad demand")),
        Deliver(Failed(id, 0x204, b"bad demand")),
      ]
    }
    d.tx = next
    return [Deliver(Granted(id, n))]
  }
  guard !self.local_id(id) && self.streams.get(id) is Some(Many(current)) else {
    return []
  }
  guard @flow.add(current, n) is Some(next) else {
    self.streams.remove(id)
    return [
      Send(Failure(id, 0x204, b"bad demand")),
      Deliver(Failed(id, 0x204, b"bad demand")),
    ]
  }
  self.streams[id] = Many(next)
  [Deliver(Granted(id, n))]
}
