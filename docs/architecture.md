# Session and transport design

A [TCP connection](../tcp/connection.mbt) owns a [session](../session.mbt) and a [framer](../wire/tcp_framer.mbt). The root package has no socket dependency. A custom driver can supply unprefixed bodies and monotonic time to the same session on Wasm or native.

## One item, one credit

1. A requester allocates an odd or even ID. The two endpoint roles can start requests concurrently. Local exhaustion requires another connection. Incoming requests can wrap after exhaustion.
2. Each stream stores its remaining credit. A channel has separate send and receive credit and two completion bits. The opening item needs no grant. The first REQUEST_N cannot reopen a completed direction.
3. Before spending credit, [outgoing](../fragmentation.mbt) builds a bounded batch and checks encoded sizes including each TCP prefix. A WouldBlock result leaves the item with its caller. Sending an empty completion costs no credit.
4. Incoming request IDs and leases are accounted for on the first fragment. Each ID has its own accumulator. [Assembly](../wire/fragment.mbt) rejects metadata after data. Only the completed item reaches the stream and consumes one credit. Cancellation releases incomplete bytes immediately.

## Default limits

| Resource | Limit | Scope |
| --- | --- | --- |
| Frame body | 1 MiB | Before the 3-byte TCP prefix, at most 16,777,215 bytes on the wire excluding that prefix |
| Active reply slots | 128 | Per connection, both directions combined. Up to 128 incomplete assemblies are tracked separately. |
| Logical payload | 4 MiB | Metadata plus data, excluding frame headers |
| Reassembly | 8 MiB | Sum of incomplete logical bytes, excluding allocator overhead |
| Pending writes | 4 MiB | Encoded request or payload batch including prefixes. A message at the logical limit can exceed this budget. |
| Replay | 1 MiB and 4,096 frames | Evict the oldest whole frames until both conditions hold |
| Read / write chunk | 8 KiB / 16 KiB | A single read can produce multiple complete bodies |

The limits constrain logical content. They do not bound the process working set. Buffers, copies, event arrays and the runtime also consume memory. See [measurements](benchmarks.md).

## Failure handling

- **WouldBlock** can mean missing credit or a batch over budget. A grant only resolves the former. **NoLease** pauses new requests until a new allowance arrives. A lease never adds stream credit.
- **Failed** concerns one stream. **Closed** is final. During graceful drain, new requests are rejected while existing streams and started requests finish. Protocol errors and heartbeat expiry can still close the connection.
- **SuspendedConnection** or an I/O error requires inspecting `session.is_suspended()`. A negotiated token permits an explicit reconnect while state is retained. Supply a unique unpredictable token and a protected transport. An application with multiple clients must choose the correct suspended session before accepting the replacement. A rejected attempt can dispose of that selected session.
- [Replay](../resume.mbt) counts encoded frame bodies after fragmentation, without TCP prefixes. Record each outgoing batch once before writing. Acknowledge only whole frames. Resume starts at a retained boundary and renews negotiated leases. Once suspended, drive expiry with `tick` or discard the session explicitly. Both peers write replay before polling, so apply a deadline for large bidirectional backlogs.

The protocol cannot identify which application effects committed before a disconnect. Use application-level identifiers for operations that require deduplication.
