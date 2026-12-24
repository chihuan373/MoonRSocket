///|
/// Limits apply to a single connection. No unbounded producer queue.
pub struct Limits {
  max_frame : Int32
  max_streams : Int32
  max_message : Int32
  max_reassembly : Int32
  max_pending : Int32
}

///|
let defaults : Limits = {
  max_frame: 1048576,
  max_streams: 128,
  max_message: 4194304,
  max_reassembly: 8388608,
  max_pending: 4194304,
}

///|
pub fn limits(
  max_frame~ : Int32 = 1048576,
  max_streams~ : Int32 = 128,
  max_message~ : Int32 = 4194304,
  max_reassembly~ : Int32 = 8388608,
  max_pending~ : Int32 = 4194304,
) -> Limits raise SessionError {
  if max_frame < 6 ||
    max_frame > 0xffffff ||
    max_streams <= 0 ||
    max_message < 1 ||
    max_reassembly < 1 ||
    max_pending < 17 {
    raise BadConfig
  }
  { max_frame, max_streams, max_pending, max_message, max_reassembly, }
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
  self.drop_partial(id)
  if self.streams.remove_and_get(id) is None {
    return []
  }
  self.finish_drain([Send(Cancel(id))])
}
