# 回归测试与覆盖范围

在仓库根目录运行以下命令。默认目标是 Native。TCP 测试使用本机回环地址和系统分配的端口，Wasm 只运行可移植部分。

```sh
moon test --target native --deny-warn --verbose
moon test --target wasm --deny-warn
moon test --target native --deny-warn tcp
moon coverage analyze -- -f full_summary
```

## 计数方法

当前 Native 共 229 项，其中根包 146 项、wire 56 项、TCP 23 项、[指南](../README.mbt.md) 4 项。Wasm 共 206 项，与 Native 共享同一组可移植测试。CI 从 Native 成功日志中提取 `*test.mbt` 的测试名，去重后检查是否超过 200 项。指南、对拍数据行、重复运行和基准轮次都不计入这道门槛。

## 从安装到运行

[CI](../.github/workflows/ci.yml) 在 Ubuntu 上运行调试构建、示例、Java 联调、差分对拍和基准。Linux、macOS 和 Windows 的 Release 作业分别检查编译器版本，执行 Wasm 与 Native 测试，并运行真实 TCP 示例和[检查器的 7 项进程测试](../tests/check_inspector.py)。这些进程测试不计入 MoonBit 测试数。

以下命令使用 PowerShell 7。第一条核查 `moonc` 版本，第二条逐行核对 README 中 TCP 示例和检查器的输出，再检查本地打包内容、相对链接和规范索引，第三条在仓库外的临时模块中安装 Mooncakes 版本。最后一条需要可用的注册表索引。

```powershell
pwsh -File .github/scripts/compiler.ps1
pwsh -File .github/scripts/verify.ps1
pwsh -File .github/scripts/consumer.ps1
```

## 重点回归

| 路径 | 测试怎么判断 |
| --- | --- |
| [二进制字段](../wire/boundary_test.mbt)、[连接控制](../wire/control_test.mbt)、[分片与 TCP 包](../wire/packet_test.mbt) | 直接对照预期字节、异常类型及字段偏移。最大帧长、最大令牌长度和被截断的可选字段都在边界两侧验证。 |
| [建连与关闭](../establishment_wbtest.mbt) | 用受控时钟验证首帧、心跳及过期顺序。交叉关闭期间现有流可结束，新流不能进入。 |
| [双向流控](../flow_control_wbtest.mbt)、[重组状态](../assembly_lifecycle_wbtest.mbt) | 额度溢出时流和分片一起释放。接收方向已结束或不允许发送的分片不占内存。最后一个流结束后连接可以正常关闭。 |
| [租约](../lease_lifecycle_wbtest.mbt) | 检查新旧额度替换、接收时间、到期与首片准入。取消不返还额度，失败的本地准入不消费额度。 |
| [恢复日志和时钟](../replay_lifecycle_wbtest.mbt) | 仅重放未确认的完整帧。入站计数接近 63 位上限时在交付前终止。挂起后仍拒绝时间回退，多次 tick 不延长恢复窗口。 |
| [真实 TCP](../tcp/transport_wbtest.mbt)、[替换连接](../tcp/replacement_wbtest.mbt) | 验证断开、排空、半关闭、租约、双端请求和握手失败。把恢复帧和下一条请求合并写入，检查首条业务帧不会被握手读取吞掉。 |

## 覆盖工具的口径

在 Windows x64、moon 0.1.20261218、moonc 1.0.0-rc3 上，按 `full_summary` 的分文件记录累计运行库的插桩点。统计根包、wire、internal 和 tcp，排除单独运行的 cmd、bench、examples 目录下的全部文件。CI 另外输出未经筛选的完整报告。

| 运行库 | 扩充前（61f4f33） | 本轮 |
| --- | ---: | ---: |
| 根包与 internal | 481 / 558 | 547 / 566 |
| wire | 406 / 438 | 436 / 438 |
| tcp | 102 / 114 | 113 / 114 |
| 合计 | 989 / 1,110（89.1%） | 1,096 / 1,118（98.0%） |

插桩点命中率无法证明所有状态组合都正确。剩余路径包括内部不变量失效时的防御分支及底层连接初始化异常。Java 对拍、联调的实测边界见[互操作说明](../tests/interop/README.md)。
