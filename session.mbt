///|
#derive(Eq, Debug)
pub(all) enum Event {
  Cancelled(Int32)
  Subscribed(Int32, Int32, @wire.Payload)
  Granted(Int32, Int32)
  Notification(Int32, @wire.Payload)
  ChannelOpened(Int32, Int32, @wire.Payload, Bool)
  Requested(Int32, @wire.Payload)
  Next(Int32, @wire.Payload)
  Completed(Int32)
  Failed(Int32, Int32, Bytes)
  Leased(Int32, Int32, Bytes?)
  Ready(@wire.SetupParams)
  MetadataPushed(Bytes)
  Closed(Int32, Bytes)
}

///|
#derive(Eq, Debug)
pub(all) enum Action {
  Send(@wire.Frame)
  Deliver(Event)
  CloseTransport
}

///|
#derive(Debug)
pub(all) suberror SessionError {
  BadState
  BadConfig
  BadClock
  UnknownStream(Int32)
  InvalidPayload
  IdExhausted
  NoLease
  BadDemand
  WouldBlock
  AtCapacity
}

///|
#derive(Eq)
priv enum Phase {
  Fresh
  Open
  Suspended
  Resuming
  Ended
}

///|
/// One serialized event loop owns this value. Time is monotonic milliseconds.
pub struct Session {
  limits : Limits
  priv partials : Map[Int32, @wire.Assembly]
  priv mut buffered : Int32
  priv streams : Map[Int32, Stream]
  priv mut next_id : Int64
  priv mut draining : Bool
  priv mut confirmed : Bool
  priv mut last_peer : Int32
  priv is_client : Bool
  priv mut phase : Phase
  priv mut params : @wire.SetupParams
  priv journal : Journal
  priv inbound : Permit
  priv outbound : Permit
  priv mut suspended_at : Int64
  priv mut now : Int64
  priv mut last_ping : Int64
  priv mut last_beat : Int64
}

///|
fn create(
  is_client : Bool,
  params : @wire.SetupParams,
  limits : Limits,
) -> Session {
  {
    is_client,
    params,
    limits,
    draining: false,
    confirmed: false,
    streams: {},
    partials: {},
    buffered: 0,
    next_id: if is_client {
      1L
    } else {
      2L
    },
    last_peer: 0,
    phase: Fresh,
    journal: journal(),
    inbound: permit(),
    outbound: permit(),
    suspended_at: 0L,
    now: 0L,
    last_ping: 0L,
    last_beat: 0L,
  }
}

///|
pub fn client(
  params~ : @wire.SetupParams = @wire.setup_params(),
  limits~ : Limits = defaults,
) -> Session {
  create(true, params, limits)
}

///|
pub fn server(limits~ : Limits = defaults) -> Session {
  create(false, @wire.setup_params(), limits)
}

///|
pub fn Session::is_open(self : Session) -> Bool {
  self.phase == Open
}

///|
pub fn Session::is_closed(self : Session) -> Bool {
  self.phase == Ended
}

///|
/// SETUP has no success acknowledgement. A peer may still reject it later.
pub fn Session::start(
  self : Session,
  now : Int64,
) -> Array[Action] raise SessionError {
  if !self.is_client || self.phase != Fresh {
    raise BadState
  }
  if now < 0L {
    raise BadClock
  }
  let frame = @wire.Frame::Setup(self.params)
  if self.params.major != 1 || self.params.minor != 0 {
    raise BadConfig
  }
  self.validate_outbound(frame)
  self.phase = Open
  self.now = now
  self.last_ping = now
  self.last_beat = now
  if self.params.lease {
    return [Send(frame), self.initial_lease()]
  }
  [Send(frame)]
}

///|
fn Session::end_session(
  self : Session,
  code : Int32,
  detail : Bytes,
  notify : Bool,
) -> Array[Action] {
  if self.phase == Ended {
    return []
  }
  self.phase = Ended
  self.streams.clear()
  self.journal.entries.clear()
  self.partials.clear()
  self.buffered = 0
  let out : Array[Action] = []
  if notify {
    out.push(Send(Failure(0, code, detail)))
  }
  out.push(Deliver(Closed(code, detail)))
  out.push(CloseTransport)
  out
}

///|
pub fn Session::close(self : Session) -> Array[Action] {
  self.end_session(0, b"", false)
}

///|
/// Call periodically, including while no application data is flowing.
pub fn Session::tick(
  self : Session,
  now : Int64,
) -> Array[Action] raise SessionError {
  if now < self.now {
    raise BadClock
  }
  if self.is_suspended() && self.expired(now) {
    return self.end_session(4, b"resume expired", false)
  }
  self.now = now
  if self.phase != Open {
    return []
  }
  if now - self.last_beat >= self.params.lifetime_ms.to_int64() {
    return self.end_session(0x101, b"keepalive timeout", true)
  }
  if self.is_client &&
    now - self.last_ping >= self.params.interval_ms.to_int64() {
    self.last_ping = now
    return [Send(Keepalive(true, self.journal.received, b""))]
  }
  []
}

///|
/// Either peer can notify the connection without allocating a stream or credit.
pub fn Session::metadata_push(
  self : Session,
  metadata : Bytes,
) -> Array[Action] raise SessionError {
  if !self.is_open() {
    raise BadState
  }
  if metadata.length() > self.limits.max_frame - 6 {
    raise InvalidPayload
  }
  let frame = @wire.Frame::MetadataPush(metadata)
  self.validate_outbound(frame)
  [Send(frame)]
}

///|
pub fn Session::receive(self : Session, f : @wire.Frame) -> Array[Action] {
  self.process_frame(f, None)
}

///|
/// Resume positions use the original wire length, even for ignored frames.
fn Session::process_frame(
  self : Session,
  f : @wire.Frame,
  size : Int32?,
) -> Array[Action] {
  if self.phase == Ended {
    return []
  }
  if self.is_suspended() {
    return []
  }
  if self.phase == Fresh && !(f is Setup(_) || f is Resume(_, _, _)) {
    return self.end_session(1, b"expected SETUP", true)
  }
  if self.params.token is Some(_) && tracked(f) {
    let n = match size {
      Some(n) => n
      None => {
        let b = @wire.encode_frame(f) catch {
          _ => return self.end_session(0x101, b"invalid frame", true)
        }
        b.length()
      }
    }
    if self.journal.received > 9223372036854775807L - n.to_int64() {
      return self.end_session(0x101, b"receive position exhausted", true)
    }
    self.journal.received += n.to_int64()
  }
  if f is Cancel(0) ||
    f is Next(0, _, _) ||
    f is Complete(0) ||
    f is Fragment(Next(0, _, _)) {
    return []
  }
  if f is Failure(0, 0x102, _) &&
    (self.active_count() > 0 || !self.partials.is_empty()) {
    self.draining = true
    return []
  }
  if f is Failure(0, code, detail) {
    if code >= 1 && code <= 4 && (!self.is_client || self.confirmed) {
      return []
    }
    return self.end_session(code, detail, false)
  }
  if self.is_client && self.phase == Open && !self.confirmed {
    let body = match f {
      Fragment(inner) => inner
      _ => f
    }
    self.confirmed = match body {
      RequestResponse(_, _)
      | RequestChannel(_, _, _, _)
      | RequestStream(_, _, _)
      | FireAndForget(_, _) => true
      Lease(_, _, _) => self.params.lease
      Next(id, _, _) | Complete(id) | RequestN(id, _) | Failure(id, _, _) =>
        self.streams.contains(id)
      _ => false
    }
  }
  if self.phase == Fresh {
    if f is Resume(_, _, _) {
      return self.end_session(4, b"no previous session", true)
    }
    guard !self.is_client && f is Setup(s) else {
      return self.end_session(1, b"expected SETUP", true)
    }
    if s.major != 1 || s.minor != 0 {
      return self.end_session(2, b"unsupported version", true)
    }
    ignore(@wire.encode_frame(f)) catch {
      _ => return self.end_session(1, b"invalid SETUP", true)
    }
    self.params = s
    self.phase = Open
    self.last_beat = self.now
    if s.lease {
      return [self.initial_lease(), Deliver(Ready(s))]
    }
    return [Deliver(Ready(s))]
  }
  let actions = self.assemble(f)
  self.finish_drain(actions)
}

///|
fn Session::handle(self : Session, f : @wire.Frame) -> Array[Action] {
  match f {
    Keepalive(reply, _, data) => {
      self.last_beat = self.now
      if reply {
        [Send(Keepalive(false, self.journal.received, data))]
      } else {
        []
      }
    }
    Fragment(_) => self.end_session(0x101, b"unexpected fragment", true)
    Lease(ttl, count, metadata) => {
      if !self.params.lease {
        return []
      }
      self.outbound.reset(self.now, ttl, count)
      [Deliver(Leased(ttl, count, metadata))]
    }
    Resume(_, _, _) if !self.is_client =>
      self.end_session(0x101, b"RESUME on live transport", true)
    Resume(_, _, _) | ResumeOk(_) => []
    Extension(_, _, true, _) => []
    Extension(_, _, false, _) =>
      self.end_session(0x101, b"unsupported extension", true)
    Setup(_) => []
    MetadataPush(bytes) => [Deliver(MetadataPushed(bytes))]
    Cancel(id) =>
      if !self.local_id(id) && self.streams.remove_and_get(id) is Some(_) {
        [Deliver(Cancelled(id))]
      } else {
        []
      }
    FireAndForget(id, p) => self.accept_request(id, p, OneWay)
    RequestResponse(id, p) => self.accept_request(id, p, Unary)
    RequestChannel(id, n, p, last) => {
      if n <= 0 {
        return self.end_session(0x101, b"invalid demand", true)
      }
      self.accept_request(
        id,
        p,
        Channel({
          tx: n.to_int64(),
          rx: if last {
            0L
          } else {
            1L
          },
          rx_done: last,
          tx_done: false,
        }),
      )
    }
    RequestStream(id, n, p) => {
      if n <= 0 {
        return self.end_session(0x101, b"invalid demand", true)
      }
      self.accept_request(id, p, Many(n.to_int64()))
    }
    RequestN(id, n) => self.grant(id, n)
    Next(id, p, last) => self.incoming_next(id, p, last)
    Complete(id) => self.finish_rx(id)
    Failure(id, code, detail) =>
      if self.streams.remove_and_get(id) is Some(_) {
        [Deliver(Failed(id, code, detail))]
      } else {
        []
      }
  }
}

///|
/// Decode one complete body. Unknown extensions marked IGNORE are skipped.
pub fn Session::receive_bytes(self : Session, b : Bytes) -> Array[Action] {
  if self.phase == Ended {
    return []
  }
  if self.is_suspended() {
    return []
  }
  if b.length() > self.limits.max_frame {
    return self.end_session(0x101, b"frame limit", true)
  }
  if self.phase == Open && b.length() >= 6 {
    let kind = b[4].to_int() >> 2
    if kind == 1 ||
      (kind == 12 && (b[0] != 0 || b[1] != 0 || b[2] != 0 || b[3] != 0)) {
      return []
    }
  }
  let f = @wire.decode_frame(b) catch {
    err => {
      if self.phase == Open && b.length() >= 6 && (b[4].to_int() & 2) != 0 {
        return []
      }
      let code = if self.phase == Fresh {
        if err is @wire.Unsupported(1, _) {
          2
        } else {
          1
        }
      } else {
        0x101
      }
      return self.end_session(code, b"invalid or unsupported frame", true)
    }
  }
  self.process_frame(f, Some(b.length()))
}

///|
/// Upper bound on the next blocking read after tick. Cap idle wakeups at 60s.
pub fn Session::next_wakeup_ms(self : Session) -> Int32 {
  if !self.is_open() {
    return 60000
  }
  let left = self.params.lifetime_ms.to_int64() - (self.now - self.last_beat)
  let wait = if self.is_client {
    left.min(self.params.interval_ms.to_int64() - (self.now - self.last_ping))
  } else {
    left
  }
  wait.max(1L).min(60000L).to_int()
}

///|
fn Session::finish_drain(
  self : Session,
  actions : Array[Action],
) -> Array[Action] {
  if self.draining && self.active_count() == 0 && self.partials.is_empty() {
    for a in self.end_session(0x102, b"", false) {
      actions.push(a)
    }
  }
  actions
}

///|
/// Stop opening new streams and let existing streams terminate normally.
pub fn Session::drain(self : Session) -> Array[Action] raise SessionError {
  if !self.is_open() || self.draining {
    raise BadState
  }
  self.draining = true
  self.finish_drain([Send(Failure(0, 0x102, b""))])
}
