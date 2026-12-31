# RSocket 1.0 条款与验证路径

以 [Protocol.md 固定版本](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md) 为准。下表按主题合并相邻条款，覆盖正文含 MUST、SHALL 的 99 个行号。行号是追踪索引，不代表独立测试数或认证结果。链接指向相关测试文件，部分字段还需结合 [wire 编解码器](../wire/frame.mbt)和 [Java 字节对拍](../tests/interop/README.md)核查。运行 `moon test --deny-warn`，或用 `moon test interop_wbtest.mbt` 单独复验异常处理。

| 规范行号 | 本库行为和适用条件 | 测试 |
| --- | --- | --- |
| [L48–100](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L48-L100) | TCP 提供可靠有序字节流。以三字节前缀恢复消息边界。保留消息边界的其他传输不适用于本适配器。 | [wire/tcp_framer](../wire/tcp_framer_test.mbt) · [tcp/connection](../tcp/connection_wbtest.mbt) |
| [L120–139](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L120-L139) | 长度不含前缀，帧体最小 6 字节，上限 0xffffff。短读、粘包、超限及 EOF 残帧可复现。 | [wire/tcp_framer](../wire/tcp_framer_test.mbt) |
| [L159–179](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L159-L179) | 大端头保留 I/M 位，区分无元数据与空元数据。长度越界在已建连接上触发 CONNECTION_ERROR，置 I 时忽略。 | [wire/frame](../wire/frame_test.mbt) · [regression](../regression_wbtest.mbt) · [interop](../interop_wbtest.mbt) |
| [L229–240](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L229-L240) | 每端独立分配奇偶流号。活动流不重复分配，对端耗尽编号后允许回绕。 | [rpc](../rpc_wbtest.mbt) · [regression](../regression_wbtest.mbt) |
| [L243–253](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L243-L253) | 本地选择耗尽时报 IdExhausted 并换连接。主动回绕的发送方分支不适用。接收允许跳过存活编号。 | [rpc](../rpc_wbtest.mbt) · [regression](../regression_wbtest.mbt) |
| [L281–289](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L281-L289) | SETUP 使用流 0，MIME 仅做字段校验。 | [session](../session_wbtest.mbt) · [interop](../interop_wbtest.mbt) |
| [L326–344](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L326-L344) | 心跳间隔、存活时间为正，MIME 是非空 ASCII，不带 NUL。支持恢复令牌，无恢复能力的服务端分支不适用。 | [session](../session_wbtest.mbt) · [interop](../interop_wbtest.mbt) · [resume](../resume_wbtest.mbt) |
| [L369–384](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L369-L384) | 连接级 ERROR 在流 0 上。应用负责错误文本编码，编码器拒绝结尾 NUL。非法首帧、版本及恢复拒绝分别处理。 | [session](../session_wbtest.mbt) · [interop](../interop_wbtest.mbt) · [resume](../resume_wbtest.mbt) |
| [L385](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L385) | CONNECTION_CLOSE 等待现有流和已开始分片的请求结束。拒绝新开流。 | [interop](../interop_wbtest.mbt) |
| [L386–391](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L386-L391) | 流级 ERROR 要求非零 ID。验证错误作用范围、容量拒绝和同连接其他请求不受影响。 | [rpc](../rpc_wbtest.mbt) · [lifecycle](../lifecycle_wbtest.mbt) · [interop](../interop_wbtest.mbt) |
| [L411–440](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L411-L440) | LEASE 用流 0，无元数据长度头，新值替换旧值。按第 436 行的例外将任一零值视为暂停。 | [lease](../lease_wbtest.mbt) · [regression](../regression_wbtest.mbt) |
| [L445–479](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L445-L479) | 客户端定时请求，双方回显数据且清除 R。未启用恢复或尚无可计数字节时位置为零。 | [session](../session_wbtest.mbt) · [tcp/connection](../tcp/connection_wbtest.mbt) · [resume](../resume_wbtest.mbt) |
| [L481–548](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L481-L548) | REQUEST_RESPONSE、REQUEST_FNF 和 REQUEST_STREAM 可双端发起。单向通知不预留回复槽，订阅初值为正。 | [rpc](../rpc_wbtest.mbt) · [demand](../demand_wbtest.mbt) · [interop](../interop_wbtest.mbt) |
| [L577–582](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L577-L582) | REQUEST_CHANNEL 只开一次。首项后等对端授权才发 PAYLOAD。 | [channel](../channel_wbtest.mbt) |
| [L604–660](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L604-L660) | REQUEST_N 取正 31 位值。CANCEL 终止。PAYLOAD 至少设置 NEXT、COMPLETE 之一。 | [demand](../demand_wbtest.mbt) · [lifecycle](../lifecycle_wbtest.mbt) · [wire/frame](../wire/frame_test.mbt) |
| [L672–691](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L672-L691) | METADATA_PUSH 只用流 0，直接传不透明元数据，无内部长度头。 | [metadata_push](../metadata_push_wbtest.mbt) · [wire/frame](../wire/frame_test.mbt) |
| [L693–715](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L693-L715) | EXT 扩展类型为正。无法理解时按 IGNORE 位决定跳过或关闭。 | [interop](../interop_wbtest.mbt) |
| [L733–749](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L733-L749) | 两端按分片后帧体长度单独累计位置。仅留存有限窗口，挂起会话由调用方驱动过期。 | [resume](../resume_wbtest.mbt) · [interop](../interop_wbtest.mbt) |
| [L753–763](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L753-L763) | 恢复握手期间禁止新请求。使用原令牌及接收位置，拒绝后不能重试该会话。 | [resume](../resume_wbtest.mbt) · [interop](../interop_wbtest.mbt) · [tcp/connection](../tcp/connection_wbtest.mbt) |
| [L768–777](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L768-L777) | 服务端校验令牌、帧边界与可重放位置。未知会话返回 REJECTED_RESUME，已建立的连接收到 RESUME 则返回 CONNECTION_ERROR。 | [resume](../resume_wbtest.mbt) · [interop](../interop_wbtest.mbt) |
| [L779](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L779) | 恢复后重发租约，双方等待新授权。 | [interop](../interop_wbtest.mbt) |
| [L786–823](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L786-L823) | RESUME 和 RESUME_OK 使用流 0。覆盖长位置、截断、错误令牌和实际 TCP 替换。 | [resume](../resume_wbtest.mbt) · [tcp/connection](../tcp/connection_wbtest.mbt) |
| [L849–855](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L849-L855) | 保留同一会话的令牌直至结束。唯一性、不可预测性及多会话分派由应用负责。 | [resume](../resume_wbtest.mbt) · [tcp/connection](../tcp/connection_wbtest.mbt) |
| [L864–866](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L864-L866) | 连接首帧限制为流 0 的 SETUP 或 RESUME。错误首帧返回 INVALID_SETUP。 | [session](../session_wbtest.mbt) · [resume](../resume_wbtest.mbt) |
| [L876–889](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L876-L889) | 协商租约时双方都发首份租约，未收到对端授权前不能开流。拒绝不支持的版本。 | [lease](../lease_wbtest.mbt) · [session](../session_wbtest.mbt) |
| [L891–898](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L891-L898) | 非租约连接支持快速发起。无额外 SETUP 确认，单独心跳不能使迟来的建连拒绝失效。 | [interop](../interop_wbtest.mbt) · [session](../session_wbtest.mbt) |
| [L952–990](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L952-L990) | 请求和响应均先分片元数据，再分片数据。交错重组，每个逻辑项只扣一次额度。 | [wire/fragment](../wire/fragment_test.mbt) · [fragmentation](../fragmentation_wbtest.mbt) |
| [L1033–1053](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L1033-L1053) | 终止后清理并隔离迟到数据。取消可与最后一条回复交错。 | [lifecycle](../lifecycle_wbtest.mbt) · [regression](../regression_wbtest.mbt) |
| [L1171–1184](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L1171-L1184) | 即使首个通道帧已标记 COMPLETE，接收端仍发初始授权。已半关闭的方向不能重开。 | [channel](../channel_wbtest.mbt) |
| [L1201](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L1201) | 双向需求独立，逐项计数，追加额度做溢出检查。只验证协议流控语义。 | [channel](../channel_wbtest.mbt) · [demand](../demand_wbtest.mbt) |
| [L1221–1224](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L1221-L1224) | 新请求受租约数量和有效期约束，超出时返回 REJECTED。 | [lease](../lease_wbtest.mbt) |
| [L1243–1248](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L1243-L1248) | 不代应用追加额度。单次回复隐含结束。重组逐消息回收，COMPLETE 覆盖 FOLLOWS。 | [interop](../interop_wbtest.mbt) · [demand](../demand_wbtest.mbt) · [fragmentation](../fragmentation_wbtest.mbt) |
| [L1249–1255](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L1249-L1255) | 保留标志位忽略。重复活动请求、未知流终止帧和非零流推送不影响业务。 | [interop](../interop_wbtest.mbt) · [metadata_push](../metadata_push_wbtest.mbt) · [lifecycle](../lifecycle_wbtest.mbt) |
| [L1256–1259](https://github.com/rsocket/rsocket/blob/0f6e5554a5f9abbb1c6c7ec2138d2f3e0ab280e8/Protocol.md#L1256-L1259) | 忽略重复 SETUP。按角色和建连状态判断建连错误是否仍有效。 | [interop](../interop_wbtest.mbt) · [session](../session_wbtest.mbt) |

## 如何理解结果

- **字节对拍**用 rsocket-java 1.1.5。固定命名向量覆盖 SETUP、错误、请求和回复等。另一组含 100 条固定包、10,000 条确定性生成包和 1,000 个截断 REQUEST_N。截断样本只代表这一类错误。
- **跨语言 TCP** 验证四种模型、双向连接角色、分片、暂停与取消、元数据推送及单流应用错误。[Java 服务端联调](../tests/interop/README.md#lease-and-resume)分别验证租约耗尽后继续原订阅，以及断线后重放未送达的 REQUEST_N。两项均由 MoonBit 发起连接。租约过期、错误令牌和缓存淘汰在 MoonBit 端验证。
- **实现选择**见 [兼容矩阵](compatibility.md)。第 1231 行建议优先处理流 0。本适配器按到达顺序串行处理，没有独立优先队列。应用要及时驱动轮询、设置超时，保证控制帧不会长期等待。
- 这里没有对任意畸形输入、任意对端或独立 Reactive Streams TCK 作通过承诺。协议测试和上游互操作证据分别报告。
