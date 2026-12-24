///|
priv enum Stream {
  Unary
  OneWay
  Many(Int64)
  Channel(Duplex)
}

///|
fn Session::local_id(self : Session, id : Int32) -> Bool {
  @ids.owned_by(self.is_client, id)
}

///|
pub fn Session::active_count(self : Session) -> Int32 {
  self.streams.length()
}

///|
fn Session::validate_outbound(
  self : Session,
  frame : @wire.Frame,
) -> Unit raise SessionError {
  let bytes = @wire.encode_frame(frame) catch { _ => raise InvalidPayload }
  if bytes.length() > self.limits.max_frame {
    raise InvalidPayload
  }
  if bytes.length() + 3 > self.limits.max_pending {
    raise WouldBlock
  }
}

///|
/// Returns the allocated stream and all frames of the request.
pub fn Session::request_response(
  self : Session,
  p : @wire.Payload,
) -> (Int32, Array[Action]) raise SessionError {
  self.open_request(p, Unary)
}

///|
pub fn Session::request_stream(
  self : Session,
  p : @wire.Payload,
  initial : Int32,
) -> (Int32, Array[Action]) raise SessionError {
  if initial <= 0 {
    raise BadDemand
  }
  self.open_request(p, Many(initial.to_int64()))
}

///|
/// Ends locally on dispatch. There is no reply or implicit retry.
pub fn Session::fire_and_forget(
  self : Session,
  p : @wire.Payload,
) -> (Int32, Array[Action]) raise SessionError {
  self.open_request(p, OneWay)
}

///|
fn Session::open_request(
  self : Session,
  p : @wire.Payload,
  stream : Stream,
) -> (Int32, Array[Action]) raise SessionError {
  if !self.is_open() || self.draining {
    raise BadState
  }
  if !(stream is OneWay) && self.active_count() >= self.limits.max_streams {
    raise AtCapacity
  }
  if self.next_id > 2147483647L {
    raise IdExhausted
  }
  let id = self.next_id.to_int()
  let frame : @wire.Frame = match stream {
    Channel(d) => RequestChannel(id, d.rx.to_int(), p, d.tx_done)
    OneWay => FireAndForget(id, p)
    Unary => RequestResponse(id, p)
    Many(n) => RequestStream(id, n.to_int(), p)
  }
  let actions = self.outgoing(frame)
  if self.params.lease && !self.outbound.take(self.now) {
    raise NoLease
  }
  self.next_id += 2L
  if !(stream is OneWay) {
    self.streams[id] = stream
  }
  (id, actions)
}

///|
fn Session::accept_request(
  self : Session,
  id : Int32,
  p : @wire.Payload,
  stream : Stream,
) -> Array[Action] {
  if self.streams.get(id) is Some(_) {
    return []
  }

  if self.draining ||
    (!(stream is OneWay) && self.active_count() >= self.limits.max_streams) {
    return [Send(Failure(id, 0x202, b"busy"))]
  }
  if !(stream is OneWay) {
    self.streams[id] = stream
  }
  match stream {
    Channel(d) => {
      let a : Array[Action] = []
      if !d.rx_done {
        a.push(Send(RequestN(id, 1)))
      }
      a.push(Deliver(ChannelOpened(id, d.tx.to_int(), p, d.rx_done)))
      a
    }
    OneWay => [Deliver(Notification(id, p))]
    Unary => [Deliver(Requested(id, p))]
    Many(n) => [Deliver(Subscribed(id, n.to_int(), p))]
  }
}

///|
fn Session::incoming_next(
  self : Session,
  id : Int32,
  p : @wire.Payload,
  last : Bool,
) -> Array[Action] {
  if self.streams.get(id) is Some(Channel(d)) {
    if d.rx_done {
      return []
    }
    if d.rx == 0L {
      self.streams.remove(id)
      return [
        Send(Failure(id, 0x204, b"no channel demand")),
        Deliver(Failed(id, 0x204, b"no channel demand")),
      ]
    }
    d.rx -= 1L
    if last {
      ignore(self.finish_rx(id))
      return [Deliver(Next(id, p)), Deliver(Completed(id))]
    }
    return [Deliver(Next(id, p))]
  }
  guard self.local_id(id) && self.streams.get(id) is Some(stream) else {
    return []
  }
  if stream is Many(n) {
    if n == 0L {
      self.streams.remove(id)
      return [
        Send(Failure(id, 0x204, b"no demand")),
        Deliver(Failed(id, 0x204, b"no demand")),
      ]
    }
    if !last {
      self.streams[id] = Many(n - 1L)
      return [Deliver(Next(id, p))]
    }
  }
  self.streams.remove(id)
  // A unary PAYLOAD implies completion even if the peer omits the flag.
  [Deliver(Next(id, p)), Deliver(Completed(id))]
}

///|
fn Session::responder(self : Session, id : Int32) -> Stream raise SessionError {
  if !self.is_open() ||
    (self.local_id(id) && !(self.streams.get(id) is Some(Channel(_)))) {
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
  last? : Bool,
) -> Array[Action] raise SessionError {
  let stream = self.responder(id)
  let final_item = last.unwrap_or(stream is Unary)
  match stream {
    Channel(d) => {
      if d.tx_done {
        raise BadState
      }
      if d.tx == 0L {
        raise WouldBlock
      }
    }
    OneWay => raise BadState
    Unary => if !final_item { raise BadState }
    Many(0L) => raise WouldBlock
    Many(_) => ()
  }
  let frame = @wire.Frame::Next(id, p, final_item)
  let actions = self.outgoing(frame)
  if stream is Channel(d) {
    d.tx -= 1L
  }
  if final_item {
    self.finish_tx(id, stream)
  } else if stream is Many(n) {
    self.streams[id] = Many(n - 1L)
  }
  self.finish_drain(actions)
}

///|
/// Complete without an element, including an empty unary response.
pub fn Session::complete(
  self : Session,
  id : Int32,
) -> Array[Action] raise SessionError {
  self.finish_tx(id, self.responder(id))
  self.finish_drain([Send(Complete(id))])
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
  self.drop_partial(id)
  self.streams.remove(id)
  self.finish_drain([Send(frame)])
}
