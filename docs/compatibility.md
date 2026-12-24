# Interoperability profile

MoonRSocket implements a subset of [RSocket 1.0](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md) over TCP. Both roles are available in MoonBit. [External interop tests](../tests/interop/README.md#role-reversal) exercise both connection roles against rsocket-java 1.1.5.

| Operation | Supported behavior | Regression evidence |
| --- | --- | --- |
| METADATA_PUSH | Either endpoint sends opaque bytes on stream 0. No stream allocation, demand change or automatic reply. | [Wire format](../wire/frame_test.mbt), [session isolation](../metadata_push_wbtest.mbt), [Java interop](../tests/interop/README.md) |
| Envelope | Big-endian, 3-byte length excluding itself, 6-byte header. Validate before accepting a body. | [All split points, multiple frames, EOF, length cap](../wire/tcp_framer_test.mbt) |
| Setup | Version 1.0, opaque initial payload, ASCII MIME names, no acknowledgement. Optional lease negotiation and opaque resume token. | [Handshake and controlled time](../session_wbtest.mbt) |
| KEEPALIVE | Respond once with echoed bytes, include the received position when resumable. Client sends periodic requests. | [Idle TCP and partial reads](../tcp/connection_wbtest.mbt) |
| Request-response | One payload or empty complete, cancellation or error. Client IDs start at 1 and server IDs at 2. Both increase by 2. Unknown late terminal frames are ignored. | [Out-of-order RPC](../rpc_wbtest.mbt) |
| Request-stream | Positive 31-bit grants, checked 64-bit accumulation, independent credit per stream. No payload retained when blocked. | [Demand and overflow](../demand_wbtest.mbt) |
| Cancellation | Terminate immediately. A racing final item cannot reopen a stream. Duplicate active requests are ignored. | [Races, capacity and cleanup](../lifecycle_wbtest.mbt) |
| Unexpected input | Reserved flags ignored. COMPLETE overrides FOLLOWS. A unary item implicitly completes. Unsupported non-ignorable frames fail closed. | [Protocol exceptions](../interop_wbtest.mbt) |
| Channel and FNF | Separate demand and completion per direction, no response for notifications. | [Half-close](../channel_wbtest.mbt), [FNF](../rpc_wbtest.mbt) |
| Fragmentation | Metadata first. One grant per message. | [Assembly](../fragmentation_wbtest.mbt) |
| Lease and resume | Expiring symmetric permits. Bounded replay across explicit TCP replacement. | [Leases](../lease_wbtest.mbt), [positions](../resume_wbtest.mbt), [TCP](../tcp/connection_wbtest.mbt) |
| EXT and shutdown | Opaque extension payload. Unknown mandatory types close the connection. CONNECTION_CLOSE drains active streams. | [Errors and extensions](../interop_wbtest.mbt) |

## Ownership and errors

Drive each TCP connection from one task. Pass actions from its own session directly to dispatch in order. Await each dispatch before the next operation. Poll until the next application event, then handle it promptly. The adapter advances the clock while polling, clamping backward time changes. It has no independent keepalive task. Put an application timeout around long operations, including initial setup and writes. Call shutdown in a defer block.

The framer retains at most one partial frame, with a default 1 MiB body cap (protocol maximum 16,777,215). Each socket read takes at most 8 KiB. Received bodies are processed in order. Invalid framing or a partial packet at EOF raises and closes the socket. A clean EOF produces a Closed event. A stream failure releases just that stream. Close releases all streams.

The default active limit is 128 streams per connection. A request rejected by the remote capacity limit receives REJECTED (0x202). Pending output is serialized, with one packet in flight and a default 4 MiB packet budget including the TCP prefix. The native writer submits at most 16 KiB at once. A local payload over the frame cap raises InvalidPayload. A credit shortage or a packet exceeding the pending budget raises WouldBlock without consuming credit. A grant only remedies a credit shortage. Once a send has been accepted, transport failure closes the session rather than replaying the item.

## Conformance target

**终验目标是完整符合 RSocket 1.0 协议。** 当前的双向元数据推送已在 TCP 上实测。终验将逐条核对规范要求，补齐下表中的缺项，并公开测试结果与差异。当前版本尚未达到完整符合性。

The final goal is full RSocket 1.0 conformance over TCP. Each applicable protocol requirement will be mapped to executable tests.

| Area | Current support | Final acceptance checks |
| --- | --- | --- |
| Connection metadata | Bidirectional `METADATA_PUSH` on TCP, including Java interop | Java client and MoonBit server exchange binary metadata with two paused streams and cancellation. Verify exact bytes and unchanged demand. |
| Interactions | All four models, either initiator | Both roles tested with Java. Verify stream ID parity, independent demand and half-close in both directions. |
| Framing | TCP and bounded protocol reassembly | Interleave fragments, cancel mid-message and account for one credit per logical payload. |
| Connection lifecycle | SETUP, KEEPALIVE, LEASE and optional RESUME/RESUME_OK | Test lease expiry and exhaustion, resume positions, replay, rejection and cleanup. |
| Extensions and exceptions | EXT envelope, IGNORE and graceful drain | Check EXT, IGNORE, reserved flags, invalid sequences, error codes and stream vs. connection termination against the specification. |

### Connection-level metadata on the wire

The [METADATA_PUSH frame](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#frame-metadata-push) has type `0x0C`, stream ID 0 and M set. The entire body after the six-byte header is metadata. There is no metadata length field or data section. The TCP envelope still carries its three-byte frame length.

The [Java fixture](../tests/fixtures/frames.txt) encodes bytes `00 ff 01` as `00 00 09 | 00 00 00 00 31 00 | 00 ff 01`. The session ignores pushes with nonzero stream IDs. The standalone decoder rejects those frames so they cannot be delivered as connection events.

### Application and transport boundaries

Business routing, application serialization, TLS and additional transports such as WebSocket are outside the protocol implementation. The plaintext examples use trusted loopback only.
