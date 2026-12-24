///|
priv struct Journal {
  mut received : Int64
  mut sent : Int64
  mut first : Int64
  entries : Map[Int64, (Int64, @wire.Frame)]
}

///|
fn journal() -> Journal {
  { received: 0L, sent: 0L, first: 0L, entries: {}, }
}

///|
fn tracked(f : @wire.Frame) -> Bool {
  match f {
    RequestResponse(_, _)
    | RequestStream(_, _, _)
    | RequestChannel(_, _, _, _)
    | FireAndForget(_, _)
    | Fragment(_)
    | RequestN(_, _)
    | Cancel(_)
    | Failure(_, _, _)
    | Next(_, _, _)
    | Complete(_) => true
    _ => false
  }
}

///|
/// Record accepted outbound frames once, before writing. Never record replay twice.
pub fn Session::record_sent(
  self : Session,
  actions : Array[Action],
) -> Unit raise SessionError {
  if self.params.token is None || !self.is_open() {
    return
  }
  let j = self.journal
  for action in actions {
    if action is Send(f) && tracked(f) {
      let bytes = @wire.encode_frame(f) catch { _ => raise InvalidPayload }
      let end = j.sent + bytes.length().to_int64()
      if end < 0L {
        raise IdExhausted
      }
      j.entries[j.sent] = (end, f)
      j.sent = end
      while j.sent - j.first > 1048576L || j.entries.length() > 4096 {
        guard j.entries.remove_and_get(j.first) is Some((pos, _)) else {
          raise BadState
        }
        j.first = pos
      }
    }
  }
}

///|
/// Sent, received and earliest retained outbound byte positions (no TCP prefixes).
pub fn Session::positions(self : Session) -> (Int64, Int64, Int64) {
  (self.journal.sent, self.journal.received, self.journal.first)
}

///|
fn Journal::replay(self : Journal, from : Int64) -> Array[Action]? {
  if from < self.first || from > self.sent {
    return None
  }
  let out : Array[Action] = []
  let mut pos = from
  while pos < self.sent {
    guard self.entries.get(pos) is Some((next, frame)) else { return None }
    out.push(Send(frame))
    pos = next
  }
  Some(out)
}

///|
/// Return a replay batch only at a retained frame boundary.
pub fn Session::replay_from(self : Session, position : Int64) -> Array[Action]? {
  if self.params.token is None || self.is_closed() {
    return None
  }
  self.journal.replay(position)
}
