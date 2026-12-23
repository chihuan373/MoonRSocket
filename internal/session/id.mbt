///|
/// Parity belongs to the endpoint opening a stream, regardless of who set up TCP.
pub fn owned_by(client : Bool, id : Int32) -> Bool {
  id > 0 && (id % 2 == 1) == client
}
