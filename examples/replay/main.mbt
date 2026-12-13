///|
fn main {
  try! ({
    let f = @wire.TcpFramer::new()
    let packet = @wire.wrap(
      @wire.encode_frame(RequestResponse(1, @wire.payload(b"ping"))),
    )
    for part in [packet[:2].to_owned(), packet[2:].to_owned() + packet] {
      let frames = f.feed(part)
      println("frames recovered: \{frames.length()}")
    }
    f.finish()
  })
}
