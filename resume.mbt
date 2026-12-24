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

///|
pub fn Session::is_suspended(self : Session) -> Bool {
  self.phase == Suspended || self.phase == Resuming
}

///|
/// Keep stream state across transport loss only when a token was negotiated.
pub fn Session::suspend(self : Session, now : Int64) -> Bool {
  if !self.is_open() || self.params.token is None || now < self.now {
    return false
  }
  self.now = now
  // Keep the expiry origin fixed while tick and handshake advance the clock.
  self.suspended_at = now
  self.phase = Suspended
  true
}

///|
fn Session::expired(self : Session, now : Int64) -> Bool {
  now < self.now ||
  now - self.suspended_at >= self.params.lifetime_ms.to_int64()
}

///|
pub fn Session::begin_resume(
  self : Session,
  now : Int64,
) -> @wire.Frame raise SessionError {
  guard self.is_client &&
    self.phase == Suspended &&
    self.params.token is Some(token) else {
    raise BadState
  }
  if self.expired(now) {
    ignore(self.close())
    raise BadState
  }
  let f = @wire.Frame::Resume(token, self.journal.received, self.journal.first)
  self.validate_outbound(f)
  self.now = now
  self.phase = Resuming
  f
}

///|
/// Pass the RESUME or RESUME_OK from the replacement transport here.
/// The returned batch already has positions. Write it without recording again.
pub fn Session::restore(
  self : Session,
  frame : @wire.Frame,
  now : Int64,
) -> Array[Action] {
  if !self.is_suspended() {
    return self.end_session(0x101, b"unexpected resume", true)
  }
  if self.expired(now) {
    return self.end_session(4, b"expired", !self.is_client)
  }
  let position = match frame {
    Resume(t, received, first) if !self.is_client &&
      self.params.token == Some(t) &&
      first <= self.journal.received => received
    ResumeOk(received) if self.phase == Resuming => received
    Failure(0, code, detail) => return self.end_session(code, detail, false)
    _ =>
      return self.end_session(
        if self.is_client {
          0x101
        } else {
          4
        },
        b"resume rejected",
        true,
      )
  }
  guard self.replay_from(position) is Some(batch) else {
    return self.end_session(
      if self.is_client {
        0x101
      } else {
        4
      },
      b"position unavailable",
      true,
    )
  }
  let out : Array[Action] = []
  if !self.is_client {
    out.push(Send(ResumeOk(self.journal.received)))
  }
  self.phase = Open
  self.now = now
  self.last_ping = now
  self.last_beat = now
  for a in batch {
    out.push(a)
  }
  if self.params.lease {
    self.outbound.reset(now, 0, 0)
    out.push(self.initial_lease())
  }
  out
}
