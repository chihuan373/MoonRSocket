# 离线检查 RSocket 帧

遇到订阅提前停止时，可以先检查请求端实际写出了多少额度、何时取消。输入是一条连接**单个方向**的明文 RSocket TCP 字节流，包含三字节长度前缀。请先在应用中导出字节流，或从已有的抓包中重组 TCP 数据。工具不连接网络，不解析 pcap、TLS 或 WebSocket。

## 从已知样本开始

从源码根目录执行。以下输入拼接了[参考向量](../tests/fixtures/frames.txt)里的 stream、more 和 cancel。

```sh
moon run --target native cmd/inspect -- --hex 00000b000000011800000000027100000a00000001200000000002000006000000012400
```

```text
offset=0 length=11 stream=1 type=REQUEST_STREAM n=2 metadata=- data=1
offset=14 length=10 stream=1 type=REQUEST_N n=2
offset=27 length=6 stream=1 type=CANCEL
```

流 1 的初始额度为 2，后续又追加 2，随后取消。单看请求方向只能确定授权了 4 条，实际收到多少条需要检查另一个方向。offset 从第一个前缀的第 0 字节算起，length 不含前缀。metadata=- 表示不存在，metadata=0 表示存在但长度为零。分片逐帧显示，follows=true 表示后续还有分片。

## 文件、管道与自动检查

```sh
moon run --target native cmd/inspect -- --file capture.bin
moon run --target native cmd/inspect -- --file capture.bin --check
```

要保留进程退出码，直接运行 `moon build --target native --release cmd/inspect` 构建的可执行文件。下面是 POSIX shell 的二进制管道示例。

```sh
tool=_build/native/release/build/cmd/inspect/inspect
if [ -x "$tool.exe" ]; then tool="$tool.exe"; fi
printf '\000\000\006\000\000\000\001\044\000' | "$tool" -
```

| 退出码 | 行为 |
| --- | --- |
| 0 | 所有帧均通过线格式检查。加 `--check` 可关闭正常输出。 |
| 1 | 读取失败，如文件不存在。 |
| 2 | 参数错误、空输入、残帧或解码错误。标准错误流指出首个异常，字段错误使用输入流绝对偏移。 |

例如 `--hex 00000600000001240000000a00000003200000000000` 的第二帧将报告 `offset=18 invalid request_n`。前一帧占 9 字节，再加上当前帧的 3 字节前缀和 6 字节头，正好定位到第一个计数字节。

文件和标准输入逐帧读取，单帧最多 16,777,215 字节。输出省略业务数据、元数据内容、令牌和错误文本。命令行参数可能保存在历史记录里，有敏感内容时使用文件或二进制管道。检查范围仅包含封包和单帧解码。流号生命周期、租约和需求是否匹配由会话层判断。

[集成测试](../tests/check_inspector.py)直接调用编译后的程序，验证参考数据、跨多次读取的偏移、保密字段、标准错误流与退出码。
