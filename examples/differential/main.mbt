///|
/// Deterministic integer generator shared with the independent Java codec driver.
fn sample(i : Int32, seed : Int32) -> @wire.Frame {
  let id = seed % 100000 * 2 + 1
  let n = seed % 65534 + 1
  let data = Bytes::from_array(
    Array::makei(seed % 71, j => (seed + j * 17).to_byte()),
  )
  let meta = Bytes::from_array(
    Array::makei(seed % 17 + 1, j => (seed + j * 13).to_byte()),
  )
  let p = @wire.payload(data, metadata=meta)
  match i % 14 {
    0 => RequestResponse(id, p)
    1 => FireAndForget(id, p)
    2 => RequestStream(id, n, p)
    3 => RequestChannel(id, n, p, seed % 2 == 0)
    4 => RequestN(id, n)
    5 => Next(id, p, seed % 2 == 1)
    6 => Lease(n, id, Some(meta))
    7 => MetadataPush(meta)
    8 => Keepalive(true, seed.to_int64(), data)
    9 => Resume(meta, seed.to_int64(), n.to_int64())
    10 => ResumeOk(seed.to_int64())
    11 => Extension(id, n, true, p)
    12 => Fragment(RequestResponse(id, p))
    _ => Cancel(id)
  }
}

///|
fn main {
  try! ({
    let mut state = 373L
    for i in 0..<10100 {
      state = state * 48271L % 2147483647L
      let seed = if i < 100 { i + 1 } else { state.to_int() }
      let f = sample(i, seed)
      let body = @wire.encode_frame(f)
      guard @wire.decode_frame(body) == f else { fail("roundtrip row \{i}") }
      println(@hex.encode(@wire.wrap(body)))
    }
    // One thousand distinct truncated REQUEST_N bodies, covering all short lengths.
    for i in 0..<1000 {
      let b = @wire.encode_frame(RequestN(1 + 2 * i, i + 1))
      let cut = b[:6 + i % 4].to_owned()
      guard (Some(@wire.decode_frame(cut)) catch { _ => None }) is None else {
        fail("accepted short request \{i}")
      }
      println(@hex.encode(cut))
    }
  })
}
