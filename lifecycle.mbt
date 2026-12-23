///|
/// Limits apply to a single connection. No unbounded producer queue.
pub struct Limits {
  max_frame : Int32
  max_streams : Int32
  max_pending : Int32
}

///|
let defaults : Limits = {
  max_frame: 1048576,
  max_streams: 128,
  max_pending: 4194304,
}

///|
pub fn limits(
  max_frame~ : Int32 = 1048576,
  max_streams~ : Int32 = 128,
  max_pending~ : Int32 = 4194304,
) -> Limits raise SessionError {
  if max_frame < 6 ||
    max_frame > 0xffffff ||
    max_streams <= 0 ||
    max_pending < 17 {
    raise BadConfig
  }
  { max_frame, max_streams, max_pending, }
}

///|
/// Only the requester can cancel. Terminal races do not produce new frames.
pub fn Session::cancel(
  self : Session,
  id : Int32,
) -> Array[Action] raise SessionError {
  if !self.local_id(id) || !self.is_open() {
    raise BadState
  }
  if self.streams.remove_and_get(id) is None {
    return []
  }
  [Send(Cancel(id))]
}
