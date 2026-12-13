///|
priv enum Stream {
  Unary
}

///|
pub fn Session::active_count(self : Session) -> Int32 {
  self.streams.length()
}

///|
fn Session::validate_outbound(
  _self : Session,
  frame : @wire.Frame,
) -> Unit raise SessionError {
  ignore(@wire.encode_frame(frame)) catch {
    _ => raise InvalidPayload
  }
}

///|
/// Returns the allocated stream and exactly one action to send.
pub fn Session::request_response(
  self : Session,
  p : @wire.Payload,
) -> (Int32, Array[Action]) raise SessionError {
  if !self.is_client || !self.is_open() {
    raise BadState
  }
  if self.next_id > 2147483647L {
    raise IdExhausted
  }
  let id = self.next_id.to_int()
  let frame = @wire.Frame::RequestResponse(id, p)
  self.validate_outbound(frame)
  self.next_id += 2L
  self.streams[id] = Unary
  (id, [Send(frame)])
}

///|
fn Session::accept_request(
  self : Session,
  id : Int32,
  p : @wire.Payload,
) -> Array[Action] {
  if self.is_client || id <= self.last_peer || id % 2 == 0 {
    return self.end_session(0x101, b"invalid request stream id", true)
  }
  self.last_peer = id
  self.streams[id] = Unary
  [Deliver(Requested(id, p))]
}

///|
fn Session::incoming_next(
  self : Session,
  id : Int32,
  p : @wire.Payload,
  last : Bool,
) -> Array[Action] {
  if !self.is_client || self.streams.get(id) is None {
    return []
  }
  self.streams.remove(id)
  if !last {
    return [
      Send(Failure(id, 0x204, b"expected final response")),
      Deliver(Failed(id, 0x204, b"expected final response")),
    ]
  }
  [Deliver(Next(id, p)), Deliver(Completed(id))]
}

///|
fn Session::responder(self : Session, id : Int32) -> Stream raise SessionError {
  if !self.is_open() || self.is_client {
    raise BadState
  }
  guard self.streams.get(id) is Some(stream) else { raise UnknownStream(id) }
  stream
}

///|
pub fn Session::try_next(
  self : Session,
  id : Int32,
  p : @wire.Payload,
  last~ : Bool = true,
) -> Array[Action] raise SessionError {
  ignore(self.responder(id))
  if !last {
    raise BadState
  }
  let frame = @wire.Frame::Next(id, p, last)
  self.validate_outbound(frame)
  self.streams.remove(id)
  [Send(frame)]
}

///|
/// Complete without an element, including an empty unary response.
pub fn Session::complete(
  self : Session,
  id : Int32,
) -> Array[Action] raise SessionError {
  ignore(self.responder(id))
  self.streams.remove(id)
  [Send(Complete(id))]
}

///|
/// Report an application error on just this stream.
pub fn Session::fail(
  self : Session,
  id : Int32,
  reason : Bytes,
) -> Array[Action] raise SessionError {
  ignore(self.responder(id))
  let frame = @wire.Frame::Failure(id, 0x201, reason)
  self.validate_outbound(frame)
  self.streams.remove(id)
  [Send(frame)]
}
