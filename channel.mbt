///|
priv struct Duplex {
  mut tx : Int64
  mut rx : Int64
  mut tx_done : Bool
  mut rx_done : Bool
}

///|
/// The opening payload is exempt from demand. Subsequent items wait for REQUEST_N.
pub fn Session::request_channel(
  self : Session,
  p : @wire.Payload,
  initial : Int32,
  complete~ : Bool = false,
) -> (Int32, Array[Action]) raise SessionError {
  if initial <= 0 {
    raise BadDemand
  }
  self.open_request(
    p,
    Channel({
      tx: 0L,
      rx: initial.to_int64(),
      tx_done: complete,
      rx_done: false,
    }),
  )
}

///|
/// Only retire a channel when both directions are done.
fn Session::finish_tx(
  self : Session,
  id : Int32,
  stream : Stream,
) -> Unit raise SessionError {
  if stream is Channel(d) {
    if d.tx_done {
      raise BadState
    }
    d.tx_done = true
    if !d.rx_done {
      return
    }
  }
  self.streams.remove(id)
}

///|
fn Session::finish_rx(self : Session, id : Int32) -> Array[Action] {
  if self.streams.get(id) is Some(Channel(d)) {
    if d.rx_done {
      return []
    }
    d.rx_done = true
    if d.tx_done {
      self.streams.remove(id)
    }
    return [Deliver(Completed(id))]
  }
  if self.local_id(id) && self.streams.remove_and_get(id) is Some(_) {
    return [Deliver(Completed(id))]
  }
  []
}

///|
/// Close just the local channel direction. No demand is required.
pub fn Session::complete_send(
  self : Session,
  id : Int32,
) -> Array[Action] raise SessionError {
  guard self.streams.get(id) is Some(Channel(_)) else { raise BadState }
  self.complete(id)
}
