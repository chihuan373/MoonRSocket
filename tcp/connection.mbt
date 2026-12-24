///|
/// Serialized adapter. One task drives poll and dispatch, in order.
pub struct Connection {
  session : @rs.Session
  priv socket : @socket.Tcp
  priv framer : @wire.TcpFramer
  priv events : Array[@rs.Event]
  priv mut bodies : Array[Bytes]
  priv mut index : Int32
  priv mut closed : Bool
  priv mut now : Int64
  priv write_size : Int32
  priv read_size : Int32
}

///|
#derive(Debug)
pub(all) suberror TransportError {
  ClosedConnection
  PendingLimit
  SuspendedConnection
  RejectedResume
}

///|
fn connection(
  socket : @socket.Tcp,
  session : @rs.Session,
  read_size~ : Int32 = 8192,
  write_size~ : Int32 = 16384,
) -> Connection raise {
  let framer = @wire.TcpFramer::new(max_frame=session.limits.max_frame)
  {
    session,
    socket,
    framer,
    events: [],
    bodies: [],
    index: 0,
    closed: false,
    now: @async.now(),
    write_size,
    read_size,
  }
}

///|
/// Stops both halves and forgets outstanding streams. Safe to call again.
pub fn Connection::shutdown(self : Connection) -> Unit {
  if !self.closed {
    self.closed = true
    self.socket.close()
    self.bodies.clear()
    ignore(self.session.close())
  }
}

///|
pub async fn connect(
  addr : @socket.Addr,
  params~ : @wire.SetupParams = @wire.setup_params(),
  limits? : @rs.Limits,
) -> Connection {
  let session = @rs.client(params~, limits?)
  let socket = @socket.Tcp::connect(addr)
  let c = connection(socket, session)
  errdefer c.shutdown()
  c.dispatch(session.start(c.now))
  c
}

///|
pub async fn accept(
  listener : @socket.TcpServer,
  limits? : @rs.Limits,
) -> Connection {
  let socket = listener.accept()
  errdefer socket.close()
  connection(socket, @rs.server(limits?))
}

///|
/// No background write queue. Await each bounded write before accepting more.
/// The core writer handles partial OS writes within each chunk.
pub async fn Connection::dispatch(
  self : Connection,
  actions : Array[@rs.Action],
) -> Unit {
  if self.closed {
    raise ClosedConnection
  }
  errdefer self.transport_loss()
  self.session.record_sent(actions)
  self.write_actions(actions)
}

///|
async fn Connection::write_actions(
  self : Connection,
  actions : Array[@rs.Action],
) -> Unit {
  for action in actions {
    match action {
      Send(frame) => {
        let b = @wire.wrap(@wire.encode_frame(frame))
        if b.length() > self.session.limits.max_pending {
          raise PendingLimit
        }
        let mut pos = 0
        while pos < b.length() {
          let stop = (pos + self.write_size).min(b.length())
          self.socket.write(b[pos:stop])
          pos = stop
        }
      }
      Deliver(event) => self.events.push(event)
      CloseTransport => self.shutdown()
    }
  }
}

///|
/// Wait for one application event, pumping protocol control frames while idle.
/// A clean EOF returns Closed. A partial frame or I/O failure raises after cleanup.
pub async fn Connection::poll(self : Connection) -> @rs.Event {
  errdefer self.transport_loss()
  while self.events.is_empty() {
    if self.closed {
      raise ClosedConnection
    }
    self.now = self.now.max(@async.now())
    self.dispatch(self.session.tick(self.now))
    if self.closed {
      break
    }
    if self.index < self.bodies.length() {
      let body = self.bodies[self.index]
      self.index += 1
      self.dispatch(self.session.receive_bytes(body))
      continue
    }
    let buf = FixedArray::make(self.read_size, b'\x00')
    let result = @async.with_timeout_opt(self.session.next_wakeup_ms(), () => {
      self.socket.read_into(buf.mut_view())
    })
    match result {
      None => continue
      Some(0) => {
        if self.detach() {
          raise SuspendedConnection
        }
        self.framer.finish()
        self.dispatch(self.session.close())
      }
      Some(n) => {
        self.index = 0
        self.bodies = self.framer.feed(Bytes::from_array(buf[:n]))
      }
    }
  }
  self.events.remove(0)
}

///|
/// Drop the old socket but keep complete protocol state for an explicit reconnect.
pub fn Connection::detach(self : Connection) -> Bool {
  if self.closed || !self.session.suspend(self.now.max(@async.now())) {
    return false
  }
  self.closed = true
  self.socket.close()
  self.bodies.clear()
  true
}

///|
fn Connection::transport_loss(self : Connection) -> Unit {
  if !self.closed && !self.detach() {
    self.shutdown()
  }
}

///|
async fn Connection::read_handshake(self : Connection) -> @wire.Frame {
  let header = self.socket.read_exactly(3)
  let n = (header[0].to_int() << 16) |
    (header[1].to_int() << 8) |
    header[2].to_int()
  if n < 6 || n > self.session.limits.max_frame {
    raise RejectedResume
  }
  @wire.decode_frame(self.socket.read_exactly(n))
}

///|
async fn restore_connection(
  socket : @socket.Tcp,
  session : @rs.Session,
  client : Bool,
) -> Connection {
  errdefer socket.close()
  guard session.is_suspended() else { raise RejectedResume }
  let c = connection(socket, session)
  errdefer c.shutdown()
  if client {
    c.write_actions([Send(session.begin_resume(c.now))])
  }
  let f = c.read_handshake()
  let actions = session.restore(f, @async.now())
  c.write_actions(actions)
  if !session.is_open() {
    raise RejectedResume
  }
  c
}

///|
/// Reconnect explicitly. Apply an application timeout to the handshake.
pub async fn reconnect(
  addr : @socket.Addr,
  session : @rs.Session,
) -> Connection {
  restore_connection(@socket.Tcp::connect(addr), session, true)
}

///|
/// Accept a replacement transport for one selected suspended session.
pub async fn resume_accept(
  listener : @socket.TcpServer,
  session : @rs.Session,
) -> Connection {
  restore_connection(listener.accept(), session, false)
}
