///|
fn put_token(out : @buffer.Buffer, t : Bytes) -> Unit raise FrameError {
  if t.length() == 0 || t.length() > 65535 {
    raise Invalid("token", out.length())
  }
  out.write_byte((t.length() >> 8).to_byte())
  out.write_byte(t.length().to_byte())
  out.write_bytesview(t)
}

///|
fn read_token(b : Bytes, i : Int32) -> Bytes raise FrameError {
  require(b, i, 2, "token length")
  let n = b[i].to_int() * 256 + b[i + 1].to_int()
  if n == 0 {
    raise Invalid("token", i)
  }
  require(b, i + 2, n, "token")
  b[i + 2:i + 2 + n].to_owned()
}

///|
fn position(b : Bytes, i : Int32) -> Int64 raise FrameError {
  let mut n = 0L
  for j in i..<(i + 8) {
    n = (n << 8) | b[j].to_int64()
  }
  if n < 0L {
    raise Invalid("position", i)
  }
  n
}

///|
fn put_position(out : @buffer.Buffer, n : Int64) -> Unit raise FrameError {
  if n < 0L {
    raise Invalid("position", out.length())
  }
  out.write_int64_be(n)
}
