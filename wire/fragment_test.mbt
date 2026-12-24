///|
test "metadata precedes data across every fragment size and interaction" {
  let p = @wire.payload(b"abcdefghij", metadata=b"0123456789abcdef")
  let frames : Array[@wire.Frame] = [
    RequestResponse(1, p),
    RequestStream(1, 2, p),
    RequestChannel(1, 3, p, true),
    FireAndForget(1, p),
    Next(1, p, true),
  ]
  for f in frames {
    for cap in 14..<=31 {
      let fs = @wire.fragment(f, cap)
      let a = @wire.Assembly::start(
        @wire.decode_frame(@wire.encode_frame(fs[0])),
        26,
      )
      for j in 1..<fs.length() {
        let body = @wire.encode_frame(fs[j])
        assert_true(body.length() <= cap)
        let out = a.feed(@wire.decode_frame(body))
        if j == fs.length() - 1 {
          assert_true(out == Some(f))
        } else {
          assert_true(out is None)
        }
      }
    }
  }
}

///|
test "fragment order, stream identity and message budget" {
  let p = @wire.payload(b"abc")
  let a = @wire.Assembly::start(Fragment(Next(1, p, false)), 5)
  assert_true((Some(a.feed(Next(3, p, false))) catch { _ => None }) is None)
  assert_true(
    (Some(a.feed(Next(1, @wire.payload(b"", metadata=b"m"), false))) catch {
      _ => None
    })
    is None,
  )
  assert_true((Some(a.feed(Next(1, p, false))) catch { _ => None }) is None)
}
