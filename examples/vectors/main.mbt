///|
fn emit(name : String, f : @wire.Frame) -> Unit raise {
  let body = @wire.encode_frame(f)
  guard @wire.decode_frame(body) == f else { fail(name) }
  let tcp = @wire.wrap(body)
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
    emit("setup", Setup(@wire.setup_params()))
    emit("ping", Keepalive(true, 0L, b"x"))
    emit("stream", RequestStream(1, 2, @wire.payload(b"q")))
    emit("more", RequestN(1, 2))
    emit("item", Next(1, @wire.payload(b"A"), false))
    emit("complete", Complete(1))
    emit("cancel", Cancel(1))
    emit("error", Failure(3, 0x201, b"bad"))
    emit("metadata-push", MetadataPush(b"\x00\xff\x01"))
  })
}
