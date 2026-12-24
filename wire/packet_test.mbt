///|
test "maximum TCP frame uses three nonzero length octets" {
  let b = Bytes::make(0xffffff, b'x')
  let packet = @wire.wrap(b)
  assert_eq(packet[:3].to_owned(), b"\xff\xff\xff")
  assert_eq(packet.length(), 0x1000002)
  assert_true(
    (Ok(@wire.wrap(b + b"x")) catch { e => Err(e) })
    is Err(@wire.TooLarge(0x1000000, 0xffffff)),
  )
}

///|
test "header-only packets fit the minimum legal reader capacity" {
  let framer = @wire.TcpFramer::new(max_frame=6)
  let cancel = @wire.encode_frame(Cancel(7))
  assert_eq(framer.feed(@wire.wrap(cancel)), [cancel])
  framer.finish()
  assert_true(
    (Ok(@wire.TcpFramer::new(max_frame=5)) catch { e => Err(e) })
    is Err(@wire.Invalid("length", 0)),
  )
  assert_true(
    (Ok(@wire.TcpFramer::new(max_frame=0x1000000)) catch { e => Err(e) })
    is Err(@wire.TooLarge(0x1000000, 0xffffff)),
  )
}

///|
test "empty reads between prefix and body leave framing intact" {
  let f = @wire.TcpFramer::new()
  for piece in [b"\x00", b"", b"\x00\x06ab", b""] {
    assert_eq(f.feed(piece), [])
  }
  assert_eq(f.feed(b"cdef"), [b"abcdef"])
  f.finish()
  assert_true(
    (Ok(f.feed(b"")) catch { e => Err(e) }) is Err(@wire.Invalid("closed", 0)),
  )
}

///|
test "truncated prefix counts only bytes after the last complete frame" {
  let f = @wire.TcpFramer::new()
  assert_eq(f.feed(@wire.wrap(b"abcdef") + b"\x01\x02"), [b"abcdef"])
  assert_true(
    (Ok(f.finish()) catch { e => Err(e) })
    is Err(@wire.Truncated("tcp_length", 2)),
  )
  assert_true(
    (Ok(f.feed(b"\x03")) catch { e => Err(e) })
    is Err(@wire.Invalid("closed", 0)),
  )
}

///|
test "TCP framing remains independent of application header validity" {
  let f = @wire.TcpFramer::new()
  let first = b"\xff\xff\xff\xff\xff\xff"
  let valid = @wire.encode_frame(Complete(1))
  assert_eq(f.feed(@wire.wrap(first) + @wire.wrap(valid)), [first, valid])
  bad_body(first, Invalid("stream_id", 0))
}

///|
test "a body view with nonzero origin cannot leak bytes outside the slice" {
  let b = b"pre" + @wire.wrap(b"123456") + b"post"
  let f = @wire.TcpFramer::new()
  assert_eq(f.feed(b[3:12]), [b"123456"])
  f.finish()
}

///|
test "only request and next bodies can carry follows" {
  for frame in [@wire.Frame::Cancel(1), Complete(1), MetadataPush(b"m")] {
    bad_output(Fragment(frame), Invalid("fragment", 5))
    assert_true(
      (Ok(@wire.fragment(frame, 64)) catch { e => Err(e) })
      is Err(@wire.Invalid("payload", 4)),
    )
  }
}

///|
test "terminal or nested fragment cannot start a second assembly" {
  for
    f in [
      @wire.Frame::Fragment(Next(1, @wire.payload(b"x"), true)),
      Fragment(Fragment(RequestResponse(1, @wire.payload(b"")))),
    ] {
    bad_output(f, Invalid("fragment", 5))
    assert_true(
      (Ok(@wire.Assembly::start(f, 64)) catch { e => Err(e) })
      is Err(@wire.Invalid("first", 0)),
    )
  }
}

///|
test "fragment count limit permits the exact batch and rejects one more" {
  let f = @wire.Frame::Next(1, @wire.payload(b"12345"), true)
  let batch = @wire.fragment(f, 8, max_parts=3)
  assert_eq(batch.length(), 3)
  assert_true(batch[2] == Next(1, @wire.payload(b"5"), true))
  assert_true(
    (Ok(@wire.fragment(f, 8, max_parts=2)) catch { e => Err(e) })
    is Err(@wire.TooLarge(3, 2)),
  )
}

///|
test "no-progress capacity fails instead of manufacturing empty continuations" {
  let f = @wire.Frame::RequestStream(3, 1, @wire.payload(b"x", metadata=b""))
  for cap in [12, 13] {
    assert_true(
      (Ok(@wire.fragment(f, cap)) catch { e => Err(e) })
      is Err(@wire.Invalid("fragment_size", 0)),
    )
  }
}

///|
test "empty metadata remains present when the opener exactly fills the cap" {
  let f = @wire.Frame::RequestChannel(
    1,
    2,
    @wire.payload(b"", metadata=b""),
    true,
  )
  assert_true(@wire.fragment(f, 13) == [f])
}

///|
test "metadata ending on the split boundary must not repeat its header" {
  let f = @wire.Frame::Next(1, @wire.payload(b"x", metadata=b"abc"), true)
  assert_true(
    @wire.fragment(f, 12) ==
    [
      Fragment(Next(1, @wire.payload(b"", metadata=b"abc"), false)),
      Next(1, @wire.payload(b"x"), true),
    ],
  )
}

///|
test "channel opener reserves request count only once and moves COMPLETE to the end" {
  let p = @wire.payload(b"abcdefgh")
  let frames = @wire.fragment(RequestChannel(5, 42, p, true), 11)
  assert_true(
    frames ==
    [
      Fragment(RequestChannel(5, 42, @wire.payload(b"a"), false)),
      Fragment(Next(5, @wire.payload(b"bcdef"), false)),
      Next(5, @wire.payload(b"gh"), true),
    ],
  )
}

///|
test "an over-budget opener is rejected before accepting continuations" {
  let start = @wire.Frame::Fragment(
    RequestResponse(1, @wire.payload(b"a", metadata=b"bc")),
  )
  assert_true(
    (Ok(@wire.Assembly::start(start, 2)) catch { e => Err(e) })
    is Err(@wire.TooLarge(3, 2)),
  )
  assert_true(
    (Ok(@wire.Assembly::start(start, 0)) catch { e => Err(e) })
    is Err(@wire.Invalid("first", 0)),
  )
}

///|
test "reassembly cannot be restarted with a second request on the same id" {
  let a = @wire.Assembly::start(
    Fragment(FireAndForget(1, @wire.payload(b"a"))),
    5,
  )
  assert_true(
    (Ok(a.feed(RequestResponse(1, @wire.payload(b"b")))) catch { e => Err(e) })
    is Err(@wire.Invalid("continuation", 0)),
  )
  assert_eq(a.size(), 1)
}

///|
test "oversized final piece leaves the previous byte count intact" {
  let a = @wire.Assembly::start(
    Fragment(Next(1, @wire.payload(b"", metadata=b"x"), false)),
    3,
  )
  assert_true(
    (Ok(a.feed(Next(1, @wire.payload(b"ab", metadata=b"y"), false))) catch {
      e => Err(e)
    })
    is Err(@wire.TooLarge(4, 3)),
  )
  assert_eq(a.size(), 1)
}

///|
test "an assembly emits exactly once even after an empty final continuation" {
  let a = @wire.Assembly::start(
    Fragment(Next(1, @wire.payload(b"x"), false)),
    1,
  )
  let fin = @wire.Frame::Next(1, @wire.payload(b""), true)
  assert_true(a.feed(fin) == Some(Next(1, @wire.payload(b"x"), true)))
  assert_true(
    (Ok(a.feed(fin)) catch { e => Err(e) })
    is Err(@wire.Invalid("continuation", 0)),
  )
}
