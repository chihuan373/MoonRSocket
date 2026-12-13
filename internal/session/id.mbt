///|
/// A client may skip IDs, but this profile never reuses one on an active connection.
pub fn fresh_client_id(previous : Int32, id : Int32) -> Bool {
  id > previous && id % 2 == 1
}
