# Interoperability profile

MoonRSocket implements a client-initiated subset of [RSocket 1.0](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md) over TCP. Both roles are available in MoonBit. The external interop test covers a MoonBit client and a Java responder.

| Operation | Supported behavior | Regression evidence |
| --- | --- | --- |
| Envelope | Big-endian, 3-byte length excluding itself, 6-byte header. Validate before accepting a body. | [All split points, multiple frames, EOF, length cap](../wire/tcp_framer_test.mbt) |
| Setup | Version 1.0, opaque initial payload, ASCII MIME names, no acknowledgement. Unsupported lease/resume options reject setup. | [Handshake and controlled time](../session_wbtest.mbt) |
| KEEPALIVE | Respond once with echoed bytes, no resumption position. Client sends periodic requests. | [Idle TCP and partial reads](../tcp/connection_wbtest.mbt) |
| Request-response | One payload or empty complete, cancellation or error. IDs start at 1 and increase by 2. Unknown late terminal frames are ignored. | [Out-of-order RPC](../rpc_wbtest.mbt) |
| Request-stream | Positive 31-bit grants, checked 64-bit accumulation, independent credit per stream. No payload retained when blocked. | [Demand and overflow](../demand_wbtest.mbt) |
| Cancellation | Terminate immediately. A racing final item cannot reopen a stream. Duplicate active requests are ignored. | [Races, capacity and cleanup](../lifecycle_wbtest.mbt) |
| Unexpected input | Reserved flags ignored. COMPLETE overrides FOLLOWS. A unary item implicitly completes. Unsupported non-ignorable frames fail closed. | [Protocol exceptions](../interop_wbtest.mbt) |

## Ownership and errors

Drive each TCP connection from one task. Pass actions from its own session directly to dispatch in order. Await each dispatch before the next operation. Poll until the next application event, then handle it promptly. The adapter advances the clock while polling, clamping backward time changes. It has no independent keepalive task. Put an application timeout around long operations, including initial setup and writes. Call shutdown in a defer block.

The framer retains at most one partial frame, with a default 1 MiB body cap (protocol maximum 16,777,215). Each socket read takes at most 8 KiB. Received bodies are processed in order. Invalid framing or a partial packet at EOF raises and closes the socket. A clean EOF produces a Closed event. A stream failure releases just that stream. Close releases all streams.

The default active limit is 128 streams per connection. A request rejected by the remote capacity limit receives REJECTED (0x202). Pending output is serialized, with one packet in flight and a default 4 MiB packet budget including the TCP prefix. The native writer submits at most 16 KiB at once. A local payload over the frame cap raises InvalidPayload. A credit shortage or a packet exceeding the pending budget raises WouldBlock without consuming credit. A grant only remedies a credit shortage. Once a send has been accepted, transport failure closes the session rather than replaying the item.

## Out of scope

No channels, fire-and-forget, reverse requests, resumption, lease, protocol fragment assembly, metadata push, composite metadata interpretation, transparent reconnect, TLS or WebSocket adapter. TCP segmentation is handled independently of protocol fragmentation. Use a trusted loopback test environment for the plaintext examples. No production performance claim.
