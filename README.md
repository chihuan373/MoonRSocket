# MoonRSocket

A MoonBit implementation of a bounded [RSocket 1.0](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md) subset, licensed under Apache-2.0.

Run `moon run examples/vectors` to see named request and response frames as hex (body, then TCP packet). The wire package keeps absent and empty metadata distinct. Use `moon test --deny-warn` for offline tests.

## Codec cross-check

[rsocket-java 1.1.5](https://github.com/rsocket/rsocket-java/tree/1.1.5) and the protocol specification are Apache-2.0. This is an independent implementation. The Java driver is test-only and uses the upstream frame codecs. Regenerate the reference rows with JDK 17 and Maven 3.9, then compare with the tracked outputs and independently decode the MoonBit packets (POSIX shell):

```sh
mvn -q -f tests/oracle/java/pom.xml compile exec:java -Dexec.mainClass=Vectors
moon run examples/vectors > vectors.tmp
diff -u tests/fixtures/frames.txt vectors.tmp
mvn -q -f tests/oracle/java/pom.xml compile exec:java -Dexec.mainClass=Vectors "-Dexec.args=$PWD/vectors.tmp"
```

The row name identifies the input in Vectors.java and examples/vectors. Every length prefix counts the body only. No JVM is needed at library runtime.

## TCP envelope

Run `moon run examples/replay`. The first chunk ends mid-prefix and the second finishes two frames. Use one TcpFramer per connection. Pass the recovered bodies to decode_frame, call finish on EOF, and discard the connection on a framing error. The default frame cap is 1 MiB.

## Driving a session

Create a client or server. Call start once on the client, then feed unprefixed bodies with receive_bytes. For trusted frames use receive. Dispatch each returned action in order. Drive tick with monotonic milliseconds from a shared origin per endpoint, including idle periods, and call close on transport loss. SETUP negotiates RSocket 1.0 without leasing or resumption. There is no setup acknowledgement.

## Unary RPC

The client allocates increasing odd stream IDs with request_response. Route the resulting Send to the peer. On Requested, the responder can reply with try_next (final by default for unary), complete without data or fail the stream. Match responses by ID rather than arrival order. An application failure leaves other calls alive.

## Streaming

Use request_stream with a positive initial count. Each try_next consumes one credit (non-final by default for streams). WouldBlock leaves ownership with the caller. Resume on Granted after a request_n. A final item costs one credit; a separate complete costs none. Each side maintains a checked 64-bit running balance.

## Lifecycle

cancel terminates a request locally. A responder receiving Cancelled should stop the producer. Late terminal frames cannot recreate state. Defaults per connection are 128 active streams, a 1 MiB frame limit and a 4 MiB pending-write budget. A rejected outbound payload does not consume credit. The session returns actions rather than retaining queued application payloads.
