///|
/// Parses just the TCP envelope. Discard the framer on any error.
pub struct TcpFramer {
  priv limit : Int32
  priv buf : @buffer.Buffer
  priv mut expected : Int32
  priv mut ended : Bool
}

///|
pub fn TcpFramer::new(
  max_frame~ : Int32 = 1048576,
) -> TcpFramer raise FrameError {
  check_size(max_frame, 0xffffff)
  { limit: max_frame, buf: @buffer.Buffer(), expected: 0, ended: false, }
}

///|
/// A zero expected length means that the buffer holds only a partial prefix.
/// Check the declared size before buffering a single body byte.
pub fn TcpFramer::feed(
  self : TcpFramer,
  chunk : BytesView,
) -> Array[Bytes] raise FrameError {
  if self.ended {
    raise Invalid("closed", 0)
  }
  let out = []
  let mut pos = 0
  while pos < chunk.length() {
    let want = if self.expected == 0 { 3 } else { self.expected }
    let take = (want - self.buf.length()).min(chunk.length() - pos)
    self.buf.write_bytesview(chunk[pos:pos + take])
    pos += take
    if self.buf.length() == want {
      let bytes = self.buf.to_bytes()
      self.buf.reset()
      if self.expected == 0 {
        let n = read24(bytes, 0)
        self.ended = true
        check_size(n, self.limit)
        self.ended = false
        self.expected = n
      } else {
        out.push(bytes)
        self.expected = 0
      }
    }
  }
  out
}

///|
/// EOF errors report how many bytes of the incomplete prefix or packet arrived.
pub fn TcpFramer::finish(self : TcpFramer) -> Unit raise FrameError {
  self.ended = true
  if self.expected != 0 {
    raise Truncated("tcp_body", 3 + self.buf.length())
  }
  if self.buf.length() != 0 {
    raise Truncated("tcp_length", self.buf.length())
  }
}

///|
pub fn wrap(body : Bytes) -> Bytes raise FrameError {
  check_size(body.length(), 0xffffff)
  let out = @buffer.Buffer(capacity=3 + body.length())
  put24(out, body.length())
  out.write_bytesview(body)
  out.to_bytes()
}
