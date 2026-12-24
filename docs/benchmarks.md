# Native measurements

Run `moon run --target native --release --deny-warn bench` from the repository root. On Windows, `pwsh -File bench/memory.ps1` also samples process memory. The [recorded run](../bench/windows-native.txt) used Windows 11 x64, Ryzen 9 8945HX, clang-cl, moon 0.1.20261218 and moonc 1.0.0-rc3, native release. Round 0 warms up. These are medians of the three following rounds. No throughput threshold is assumed across hosts.

| Workload | Per round | Median |
| --- | --- | --- |
| Encode / decode | 30,000 operations each, 1 KiB data | 355 / 183 ns per frame |
| TCP envelope | 3,000 packets, 16-byte chunks / whole packets | 247 / 2,959 MB/s |
| Open and complete | 10,000 in-memory RPCs | 494,931 pairs/s |
| Request stream | 16,384 items, batches 1 / 32 / 256 | 475,749 / 845,603 / 695,867 items/s |
| Channel | 8,192 items, 1 / 64 interleaved channels | 760,151 / 731,918 items/s |
| Reassemble | 500 messages of 64 KiB at 1 KiB per frame | 51,713 ns/message |
| Plan replay | 2,000 resumptions with 32 retained frames (32,960 bytes) | 3,881 ns/batch |
| TCP RPC | 1,000 sequential 16-byte echoes after 100 warmups | 10,041 QPS |
| TCP resume | 25 fresh sockets, no replay backlog | 479.5 µs mean per round (median of means) |

Loopback RPC P50/P95/P99 were 97.4/106.6/120.1 µs (median of each round's nearest-rank percentiles). These are same-host, single-process figures. Stream and channel measurements use in-memory actions, including outbound encoding checks. Only the last two rows open sockets. The 64-channel run includes setup and teardown. The replay planning benchmark builds actions without writing them. Reassembly ranged from 27,094 to 91,333 ns per message, so the median is a baseline, not a limit.

The Windows process peak working set was 10,129,408 bytes. The third and final samples were 8,265,728 and 10,121,216 bytes. Samples span all workloads and include the runtime. Each lifecycle round ended at zero active streams. These short measurements cannot establish long-term memory stability. See [bounded replay](../resume_wbtest.mbt) and [partial payload cleanup](../fragmentation_wbtest.mbt) for deterministic checks.
