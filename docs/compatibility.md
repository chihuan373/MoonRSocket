# Interoperability profile

MoonRSocket targets [RSocket 1.0](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md) over TCP. Both roles are available in MoonBit. [External interop tests](../tests/interop/README.md#role-reversal) exercise both connection roles against rsocket-java 1.1.5.

| Operation | Supported behavior | Regression evidence |
| --- | --- | --- |
| METADATA_PUSH | Either endpoint sends opaque bytes on stream 0. No stream allocation, demand change or automatic reply. | [Wire format](../wire/frame_test.mbt), [session isolation](../metadata_push_wbtest.mbt), [Java interop](../tests/interop/README.md) |
| Envelope | Big-endian, 3-byte length excluding itself, 6-byte header. Validate before accepting a body. | [All split points, multiple frames, EOF, length cap](../wire/tcp_framer_test.mbt) |
| Setup | Version 1.0, opaque initial payload, ASCII MIME names, no acknowledgement. Optional lease negotiation and opaque resume token. | [Handshake and controlled time](../session_wbtest.mbt) |
| KEEPALIVE | Respond once with echoed bytes, include the received position when resumable. Client sends periodic requests. | [Idle TCP and partial reads](../tcp/connection_wbtest.mbt) |
| Request-response | One payload or empty complete, cancellation or error. Client IDs start at 1 and server IDs at 2. Both increase by 2. Late terminal frames on unknown streams are ignored. | [Out-of-order RPC](../rpc_wbtest.mbt) |
| Request-stream | Positive 31-bit grants, checked 64-bit accumulation, independent credit per stream. No payload retained when blocked. | [Demand and overflow](../demand_wbtest.mbt) |
| Cancellation | Terminate immediately. A racing final item cannot reopen a stream. Duplicate active requests are ignored. | [Races, capacity and cleanup](../lifecycle_wbtest.mbt) |
| Unexpected input | Reserved flags ignored. COMPLETE overrides FOLLOWS. A unary item implicitly completes. Unsupported non-ignorable frames fail closed. | [Protocol exceptions](../interop_wbtest.mbt) |
| Channel and FNF | Separate demand and completion per direction, no response for notifications. | [Half-close](../channel_wbtest.mbt), [FNF](../rpc_wbtest.mbt) |
| Fragmentation | Metadata first. One grant per message. | [Assembly](../fragmentation_wbtest.mbt) |
| Lease and resume | Expiring symmetric permits. Bounded replay across explicit TCP replacement. | [Leases](../lease_wbtest.mbt), [positions](../resume_wbtest.mbt), [TCP](../tcp/connection_wbtest.mbt) |
| EXT and shutdown | Opaque extension payload. Unknown mandatory types close the connection. CONNECTION_CLOSE drains active streams. | [Errors and extensions](../interop_wbtest.mbt) |

## Conformance target

[条款与测试索引](conformance.md)将 RSocket 1.0 规范条款对应到回归测试。[设计与资源限制](architecture.md)列出分片、重放和并发上限。下表区分已与 Java 实测的路径和仅用 MoonBit 双端验证的路径。项目未取得第三方符合性认证。

| Evidence | Scope | Limits |
| --- | --- | --- |
| [Codec oracle](../tests/interop/README.md#deterministic-differential-corpus) | Named fixtures and independent packet encoders, including LEASE, RESUME, RESUME_OK and EXT | The 1,000 invalid bodies are truncated REQUEST_N frames. Other mutations run in the MoonBit suite. |
| [TCP interop](../tests/interop/README.md#role-reversal) | Both Java roles, four models, fragmentation, two paused subscriptions and binary metadata | [Lease and resume](../tests/interop/README.md#lease-and-resume) each run with a Java server and a MoonBit client. The reverse handshake direction is untested. |
| [Session tests](../interop_wbtest.mbt) and [loopback](../tcp/connection_wbtest.mbt) | Controlled time, closure, suspension, socket replacement, replay and concurrent streams | One selected suspended session per replacement. No automatic reconnect or persistent store. |

## Ownership and errors

A single task owns each connection. Await each dispatch before starting another operation. Poll promptly to drive control frames and timers. Apply application deadlines to setup, writes and resume. Call shutdown on a live connection when finished. On a detached connection call `session.close()` to abandon retained state.

Unrecoverable stream errors retire that ID. Connection errors end the session. With no resume token a clean EOF delivers Closed and a truncated packet raises. With a token, transport loss can suspend the session. Only complete tracked frames advance the received position. See [failure handling](architecture.md#failure-handling).

### Connection-level metadata on the wire

The [METADATA_PUSH frame](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#frame-metadata-push) has type `0x0C`, stream ID 0 and M set. The entire body after the six-byte header is metadata. There is no metadata length field or data section. The TCP envelope still carries its three-byte frame length.

The [Java fixture](../tests/fixtures/frames.txt) encodes bytes `00 ff 01` as `00 00 09 | 00 00 00 00 31 00 | 00 ff 01`. The session ignores pushes with nonzero stream IDs. The standalone decoder rejects those frames so they cannot be delivered as connection events.

### Application and transport boundaries

Business routing, application serialization, TLS and additional transports such as WebSocket are outside the protocol implementation. The plaintext examples use trusted loopback only.
