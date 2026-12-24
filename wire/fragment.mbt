///|
/// Fields shared by the initial request and continuation PAYLOAD frames.
pub fn parts(f : Frame) -> (Int32, Payload, Bool)? {
  match f {
    RequestResponse(i, p) | FireAndForget(i, p) | RequestStream(i, _, p) =>
      Some((i, p, false))
    RequestChannel(i, _, p, c) | Next(i, p, c) => Some((i, p, c))
    _ => None
  }
}

///|
fn replace_payload(
  f : Frame,
  p : Payload,
  last : Bool,
) -> Frame raise FrameError {
  match f {
    RequestResponse(i, _) => RequestResponse(i, p)
    FireAndForget(i, _) => FireAndForget(i, p)
    RequestStream(i, n, _) => RequestStream(i, n, p)
    RequestChannel(i, n, _, _) => RequestChannel(i, n, p, last)
    Next(i, _, _) => Next(i, p, last)
    _ => raise Invalid("payload", 4)
  }
}

///|
/// Split a logical message into complete wire frames. The cap excludes TCP framing.
pub fn fragment(
  f : Frame,
  cap : Int32,
  max_parts~ : Int32 = 65536,
) -> Array[Frame] raise FrameError {
  check_size(cap, 0xffffff)
  guard parts(f) is Some((id, p, complete)) else { raise Invalid("payload", 4) }
  let meta = p.metadata.unwrap_or(b"")
  let mut m = 0
  let mut d = 0
  let result : Array[Frame] = []
  let mut with_meta = p.metadata is Some(_)
  while true {
    let first = result.is_empty()
    let header = if first &&
      (f is RequestStream(_, _, _) || f is RequestChannel(_, _, _, _)) {
      10
    } else {
      6
    }
    let space = cap - header - (if with_meta { 3 } else { 0 })
    if result.length() >= max_parts {
      raise TooLarge(result.length() + 1, max_parts)
    }
    if space < 0 || (space == 0 && (m < meta.length() || d < p.data.length())) {
      raise Invalid("fragment_size", 0)
    }
    let end_m = m + (meta.length() - m).min(space)
    let end_d = d + (p.data.length() - d).min(space - (end_m - m))
    let chunk : Payload = {
      metadata: if with_meta {
        Some(meta[m:end_m].to_owned())
      } else {
        None
      },
      data: p.data[d:end_d].to_owned(),
    }
    let more = end_m < meta.length() || end_d < p.data.length()
    let frame : Frame = if first {
      replace_payload(f, chunk, complete && !more)
    } else {
      Next(id, chunk, complete && !more)
    }
    if !more {
      result.push(frame)
      break
    }
    result.push(Fragment(frame))
    m = end_m
    d = end_d
    with_meta = m < meta.length()
  }
  result
}

///|
/// One accumulator per fragmented message. A caller must discard it on error.
struct Assembly {
  first : Frame
  id : Int32
  limit : Int32
  metadata : @buffer.Buffer
  data : @buffer.Buffer
  mut has_meta : Bool
  mut done : Bool
}

///|
pub fn Assembly::size(self : Assembly) -> Int32 {
  self.metadata.length() + self.data.length()
}

///|
fn Assembly::append(self : Assembly, p : Payload) -> Unit raise FrameError {
  let m = p.metadata.unwrap_or(b"")
  if m.length() > self.limit - self.size() ||
    p.data.length() > self.limit - self.size() - m.length() {
    raise TooLarge(self.limit + 1, self.limit)
  }
  if p.metadata is Some(_) {
    if self.data.length() != 0 {
      raise Invalid("metadata_after_data", 6)
    }
    self.has_meta = true
    self.metadata.write_bytesview(m)
  }
  self.data.write_bytesview(p.data)
}

///|
pub fn Assembly::start(f : Frame, limit : Int32) -> Assembly raise FrameError {
  guard f is Fragment(first) &&
    parts(first) is Some((id, p, false)) &&
    limit > 0 else {
    raise Invalid("first", 0)
  }
  let a : Assembly = {
    first: replace_payload(first, payload(b""), false),
    id,
    limit,
    metadata: @buffer.Buffer(),
    data: @buffer.Buffer(),
    has_meta: false,
    done: false,
  }
  a.append(p)
  a
}

///|
pub fn Assembly::feed(self : Assembly, f : Frame) -> Frame? raise FrameError {
  let more = f is Fragment(_)
  let item = match f {
    Fragment(inner) => inner
    _ => f
  }
  guard !self.done &&
    item is Next(i, p, last) &&
    i == self.id &&
    !(last && more) else {
    raise Invalid("continuation", 0)
  }
  self.append(p)
  if more {
    return None
  }
  self.done = true
  let joined : Payload = {
    metadata: if self.has_meta {
      Some(self.metadata.to_bytes())
    } else {
      None
    },
    data: self.data.to_bytes(),
  }
  Some(replace_payload(self.first, joined, last))
}
