# MoonRSocket

MoonRSocket is an independent MoonBit implementation of [RSocket 1.0](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md) over TCP, licensed under Apache-2.0.

行情订阅只给了两条额度，第三条就得等。此时，同一条 TCP 连接上的查询还能返回吗？下面的 [TCP 示例](#try-a-real-tcp-stream)把订阅放在流 1、查询放在流 3，验证查询能在订阅暂停期间完成。

[中文可运行指南](README.mbt.md) · [Mooncakes 0.1.0](https://mooncakes.io/docs/chihuan373/MoonRSocket) · [CI](https://github.com/chihuan373/MoonRSocket/actions/workflows/ci.yml) · [条款与测试索引](docs/conformance.md)

Both peers can initiate request-response, fire-and-forget, request-stream and request-channel interactions. The session handles fragmentation, connection metadata, leases and optional replay after a disconnect. See [executable examples](README.mbt.md), [interoperability evidence and limits](docs/compatibility.md#conformance-target) and [native benchmarks](docs/benchmarks.md).

## Install

Install [MoonBit](https://www.moonbitlang.com/download/) with `moonc` 1.0.0-rc3 or newer. Native builds require a C compiler. In an existing MoonBit module, run the following commands.

```sh
moonc -v
moon add chihuan373/MoonRSocket@0.1.0
```

See the [market feed imports](examples/market/moon.pkg) and [caller](examples/market/main.mbt). The registry package provides the library. Use the GitHub checkout below for the new offline inspector, Java recovery tests and CI scripts.

## Verification paths

| What to check | Reproduction |
| --- | --- |
| Protocol behavior | [Clause index](docs/conformance.md), [architecture and limits](docs/architecture.md), [regression tests and coverage](docs/testing.md) |
| External compatibility | [Packet oracle and loopback](tests/interop/README.md), pinned to rsocket-java 1.1.5 |
| Independent consumer | With PowerShell 7, run `pwsh -File .github/scripts/consumer.ps1` for Mooncakes or `pwsh -File .github/scripts/verify.ps1` for the local archive. |
| Examples | [Market feed](examples/market/main.mbt), [order tracking](examples/orders/main.mbt), [resumable telemetry](examples/telemetry/main.mbt) |
| Continuous checks | [CI runs](https://github.com/chihuan373/MoonRSocket/actions/workflows/ci.yml) report core, oracle, interop, examples and native benchmarks separately, plus release builds on Linux, macOS and Windows. |

## Try a real TCP stream

Clone the repository once. Run subsequent commands from its root. No external server is required.

```sh
git clone https://github.com/chihuan373/MoonRSocket.git
cd MoonRSocket
moon run --target native --deny-warn cmd/demo
```

```text
stream 1: A
stream 1: B
stream 0: METADATA_PUSH sent region=cn, received schema=2
stream 3: pong while stream 1 is paused
stream 1: REQUEST_N 2
stream 1: C
stream 1: D
stream 1: CANCEL
stream 5: COMPLETE without data
stream 7: APPLICATION_ERROR bad
client: active=0, connection open
server: C blocked until grant, E never sent, active=0
```

The demo binds only to 127.0.0.1 on a dynamic port. A subscriber requests two items from A–E. The producer checks that C is blocked. A separate RPC returns pong on stream 3. Two more credits allow C and D, then the subscriber cancels before E. Two further calls check empty completion and a stream-local failure. Both ends assert zero remaining streams. Any mismatch fails the command.

For a replay without a C compiler, run `moon run --target wasm examples/replay` to recover two frames across a split TCP prefix. The protocol and tests need no running service.

## Inspect a recording

Run the [offline inspector](docs/inspect.md) on length-prefixed RSocket bytes. It reads hex, a binary file or standard input. It prints frame fields without printing tokens or payload content.

```sh
moon run --target native cmd/inspect -- --hex 00000b000000011800000000027100000a00000001200000000002000006000000012400
```

```text
offset=0 length=11 stream=1 type=REQUEST_STREAM n=2 metadata=- data=1
offset=14 length=10 stream=1 type=REQUEST_N n=2
offset=27 length=6 stream=1 type=CANCEL
```

## Connection metadata

Either peer can call `session.metadata_push(bytes)` after setup and dispatch the returned action. The other peer receives one `MetadataPushed(bytes)` event. The demo prints this line between B and the concurrent RPC:

```text
stream 0: METADATA_PUSH sent region=cn, received schema=2
```

These are two independent notifications chosen by the applications. RSocket sends no acknowledgement. The demo runs against both a MoonBit responder and [rsocket-java](tests/interop/README.md). See the [session tests](metadata_push_wbtest.mbt) for stream isolation and limits.

## Using the library

For the native adapter see [the demo imports](cmd/demo/moon.pkg) and [complete caller](cmd/demo/main.mbt). For a custom transport use the root and wire packages.

| Package | Backend | Contract |
| --- | --- | --- |
| [wire](wire/pkg.generated.mbti) | Wasm, native | Frame values, optional metadata, binary codec and TCP framing |
| [root](pkg.generated.mbti) | Wasm, native | Deterministic session state and demand accounting with an injected clock |
| [tcp](tcp/pkg.generated.mbti) | Native | One async owner per connection, backed by MoonBit core async sockets |

## Local verification

```sh
moon check --deny-warn
moon test --deny-warn
moon fmt --check
moon info
moon build --target wasm
moon test --target wasm --deny-warn
moon build --target native
```

The default native backend includes TCP in the interface snapshot. The explicit Wasm checks cover the portable packages. See the [compatibility matrix](docs/compatibility.md) and [Java loopback instructions](tests/interop/README.md).

Run `moon run examples/vectors` to see named request and response frames as hex (body, then TCP packet). The wire package keeps absent and empty metadata distinct. Use `moon test --deny-warn` for offline tests.

## Codec cross-check

MoonRSocket is independently implemented under [Apache-2.0](LICENSE). The RSocket specification uses [Apache-2.0](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/LICENSE). The test driver uses the frame codecs from [rsocket-java 1.1.5](https://github.com/rsocket/rsocket-java/tree/1.1.5) ([Apache-2.0](https://github.com/rsocket/rsocket-java/blob/1.1.5/LICENSE)). Regenerate the reference rows with JDK 17 and Maven 3.9, then compare with the tracked outputs and independently decode the MoonBit packets (POSIX shell):

```sh
mvn -q -f tests/oracle/java/pom.xml compile exec:java -Dexec.mainClass=Vectors
moon run --target wasm examples/vectors > vectors.tmp
diff -u tests/fixtures/frames.txt vectors.tmp
mvn -q -f tests/oracle/java/pom.xml compile exec:java -Dexec.mainClass=Vectors "-Dexec.args=$PWD/vectors.tmp"
```

The row name identifies the input in Vectors.java and examples/vectors. Every length prefix counts the body only. No JVM is needed at library runtime.

## TCP envelope

Run `moon run examples/replay`. The first chunk ends mid-prefix and the second finishes two frames. Use one TcpFramer per connection. Pass the recovered bodies to decode_frame, call finish on EOF, and discard the connection on a framing error. The default frame cap is 1 MiB.

## Driving a session

Create a client or server. Call start once on the client, then feed unprefixed bodies with receive_bytes. For trusted frames use receive. Dispatch each returned action in order. Drive tick with monotonic milliseconds from a shared origin per endpoint, including idle periods, and call close for final shutdown. On a resumable transport failure use suspend before replacing the connection. Set `lease=true` in `setup_params` for symmetric leases. Both sides initially grant `max_streams` requests for 60 seconds. Renew explicitly with `session.lease(ttl_ms, count)`. A new lease replaces the previous one. Existing streams retain their credit. There is no setup acknowledgement.

## Unary RPC

Either peer can initiate calls. The client allocates odd IDs and the server even IDs with request_response. Route each returned Send in order. On Requested, the responder can reply with try_next (final by default for unary), complete without data or fail the stream. Match responses by ID rather than arrival order. An application failure leaves other calls alive.

## Streaming

Use request_stream with a positive initial count. Each try_next consumes one credit (non-final by default for streams). WouldBlock leaves ownership with the caller. Resume on Granted after a request_n. A final item costs one credit. A separate completion costs none. Each side maintains a checked 64-bit running balance.

## Lifecycle

cancel terminates a request locally. A responder receiving Cancelled should stop the producer. Late terminal frames cannot recreate state. Defaults per connection are 128 active streams, a 1 MiB frame limit and a 4 MiB pending-write budget. A rejected outbound payload does not consume credit. The session returns actions rather than retaining queued application payloads.

## Fire-and-forget

Call `fire_and_forget(payload)` and dispatch the returned actions once. The peer receives `Notification(id, payload)`. Delivery is best effort. Neither endpoint keeps a reply slot.

## Bidirectional demand

Use `request_channel(first, n)` to grant n responses. The peer receives `ChannelOpened` and sends an initial REQUEST_N even for a completed opening. Only an open input may use the grant. Dispatch returned actions in order. Each endpoint can use `request_n` to request more items from the other direction.

Use `complete_send(id)` to half-close or `try_next(id, payload, last=true)` to finish with data. `Completed(id)` ends only the incoming direction of a channel. Requester cancellation or a stream error ends both directions.

## Fragmentation

The session splits REQUEST and PAYLOAD messages at `max_frame` (1 MiB by default). Dispatch all returned frames in order. One logical item consumes one credit. `max_message` bounds metadata plus data (4 MiB), `max_reassembly` bounds partial content per connection (8 MiB), and `max_pending` must fit the encoded batch including prefixes. `buffered_bytes()` reports logical bytes retained for incomplete messages.

## Resume positions

A nonempty opaque token in SETUP enables a bounded in-memory replay journal. Supply a fresh, unpredictable token per session. The TCP adapter records outgoing actions automatically. Custom transports call `record_sent` once on each accepted batch. The journal retains at most 1 MiB of encoded frames and 4096 entries. `positions()` reports sent, received and first retained positions.

On transport loss, check `session.is_suspended()` and explicitly use `tcp.reconnect` or `tcp.resume_accept` with the retained session. The latter accepts a replacement for a single selected session. Use a trusted transport, a unique token per connection and a timeout. Call `tick` on detached sessions to expire them after `lifetime_ms`. Explicit shutdown is final. Replay does not guarantee exactly-once application effects.
