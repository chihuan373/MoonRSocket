///|
priv struct Duplex {
  mut tx : Int64
  mut rx : Int64
  tx_done : Bool
  rx_done : Bool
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
