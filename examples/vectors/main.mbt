///|
fn emit(name : String, f : @wire.Frame) -> Unit raise {
  let body = @wire.encode_frame(f)
  let tcp = Bytes::from_array([0, 0, body.length().to_byte()]) + body
  println("\{name} \{@hex.encode(body)} \{@hex.encode(tcp)}")
}

///|
fn main {
  try! ({
    emit("request", RequestResponse(1, @wire.payload(b"ping")))
    emit("empty-meta", RequestResponse(3, @wire.payload(b"a", metadata=b"")))
    emit(
      "binary",
      RequestResponse(5, @wire.payload(b"\x80", metadata=b"\x00\xff")),
    )
    emit("empty", RequestResponse(7, @wire.payload(b"")))
    emit("reply", Next(1, @wire.payload(b"pong"), true))
    emit("reply-meta", Next(3, @wire.payload(b"", metadata=b"m"), true))
  })
}
