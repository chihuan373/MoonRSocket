///|
const Usage = "usage: inspect (--hex HEX | --file PATH | -) [--check]"

///|
fn content(p : @wire.Payload) -> String {
  let size = match p.metadata {
    Some(m) => m.length().to_string()
    None => "-"
  }
  "metadata=\{size} data=\{p.data.length()}"
}

///|
/// Log structure only. Payloads, tokens, metadata and error text are private.
fn describe(frame : @wire.Frame) -> String {
  match frame {
    Setup(s) =>
      "type=SETUP version=\{s.major}.\{s.minor} lease=\{s.lease} resume=\{s.token is Some(_)} \{content(s.initial)}"
    Lease(ttl, n, _) => "type=LEASE ttl_ms=\{ttl} requests=\{n}"
    Keepalive(reply, pos, data) =>
      "type=KEEPALIVE respond=\{reply} position=\{pos} data=\{data.length()}"
    RequestResponse(_, p) => "type=REQUEST_RESPONSE \{content(p)}"
    FireAndForget(_, p) => "type=REQUEST_FNF \{content(p)}"
    RequestStream(_, n, p) => "type=REQUEST_STREAM n=\{n} \{content(p)}"
    RequestChannel(_, n, p, last) =>
      "type=REQUEST_CHANNEL n=\{n} complete=\{last} \{content(p)}"
    RequestN(_, n) => "type=REQUEST_N n=\{n}"
    Cancel(_) => "type=CANCEL"
    Next(_, p, last) => "type=PAYLOAD next=true complete=\{last} \{content(p)}"
    Complete(_) => "type=PAYLOAD next=false complete=true"
    Fragment(first) => "\{describe(first)} follows=true"
    Failure(_, code, data) =>
      "type=ERROR code=\{code.reinterpret_as_uint()} data=\{data.length()}"
    MetadataPush(m) => "type=METADATA_PUSH metadata=\{m.length()}"
    Resume(_, received, first) =>
      "type=RESUME received=\{received} first=\{first}"
    ResumeOk(received) => "type=RESUME_OK received=\{received}"
    Extension(_, kind, skip, p) =>
      "type=EXT kind=\{kind} ignore=\{skip} \{content(p)}"
  }
}

///|
priv suberror InspectError {
  Diagnostic(String)
}

///|
fn frame_line(b : Bytes, offset : Int64) -> String raise InspectError {
  let frame = @wire.decode_frame(b) catch {
    @wire.Truncated(field, i) =>
      raise Diagnostic(
        "offset=\{offset + 3L + i.to_int64()} truncated \{field}",
      )
    @wire.Invalid(field, i) =>
      raise Diagnostic("offset=\{offset + 3L + i.to_int64()} invalid \{field}")
    @wire.Unsupported(kind, i) =>
      raise Diagnostic(
        "offset=\{offset + 3L + i.to_int64()} unsupported type=\{kind}",
      )
    @wire.TooLarge(n, cap) =>
      raise Diagnostic("offset=\{offset} length=\{n} exceeds \{cap}")
  }
  let id = (b[0].to_int() << 24) |
    (b[1].to_int() << 16) |
    (b[2].to_int() << 8) |
    b[3].to_int()
  "offset=\{offset} length=\{b.length()} stream=\{id} \{describe(frame)}"
}

///|
/// Read one length-prefixed packet at a time, independently of socket read sizes.
async fn scan(reader : &@io.BinaryReader, emit : (String) -> Unit) -> Unit {
  let mut offset = 0L
  while reader.peek() is Some(_) {
    let prefix = reader.read_exactly(3) catch {
      @io.UnexpectedEof =>
        raise Diagnostic("offset=\{offset} truncated tcp_length")
      e => raise e
    }
    let n = (prefix[0].to_int() << 16) |
      (prefix[1].to_int() << 8) |
      prefix[2].to_int()
    if n < 6 {
      raise Diagnostic("offset=\{offset} invalid tcp_length=\{n}")
    }
    let body = reader.read_exactly(n) catch {
      @io.UnexpectedEof =>
        raise Diagnostic(
          "offset=\{offset + 3L} truncated tcp_body expected=\{n}",
        )
      e => raise e
    }
    emit(frame_line(body, offset))
    offset += 3L + n.to_int64()
  }
  if offset == 0L {
    raise Diagnostic("offset=0 empty input")
  }
}

///|
async fn inspect_input(args : Array[String]) -> Unit {
  if args is ["--help"] {
    println(Usage)
    return
  }
  let quiet = args.last() == Some("--check")
  let emit = fn(line : String) { if !quiet { println(line) } }
  let options = if quiet { args[:args.length() - 1] } else { args[:] }
  match options {
    ["--hex", hex] => {
      let bytes = @hex.decode(hex) catch {
        _ => raise Diagnostic("invalid hex")
      }
      let r = @io.MemoryReader(w => w.write(bytes))
      defer r.close()
      scan(r, emit)
    }
    ["--file", path] => {
      let f = @fs.open(path, mode=ReadOnly)
      defer f.close()
      scan(f, emit)
    }
    ["-"] => scan(@stdio.stdin, emit)
    _ => raise Diagnostic(Usage)
  }
}

///|
async fn main {
  inspect_input(@env.args()[1:].to_owned()) catch {
    Diagnostic(msg) => {
      @stdio.stderr.write(@utf8.encode("\{msg}\n"))
      @env.exit(2)
    }
    _ => {
      @stdio.stderr.write(b"cannot open or read input\n")
      @env.exit(1)
    }
  }
}
