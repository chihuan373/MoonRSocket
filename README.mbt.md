# MoonRSocket 使用指南

MoonRSocket 是一个独立实现的 RSocket 1.0 通信库。下面的示例用内存连接两个端点，验证应用如何控制每条流的发送速度。真实 TCP 示例见 [cmd/demo](cmd/demo/main.mbt)。协议核心支持 Native 和 Wasm，TCP 适配仅用于 Native。应用运行时无需 Java。

## 安装与验证

安装 [MoonBit](https://www.moonbitlang.com/download/) 和原生 C 编译器。下载源码后，在仓库根目录执行以下命令。在未发布版本上，使用本地路径依赖或 MoonBit 工作区引用本仓库。发布后可用 `moon add chihuan373/MoonRSocket`。

```sh
git clone https://github.com/chihuan373/MoonRSocket.git
cd MoonRSocket
moon test README.mbt.md --deny-warn
moon test README.mbt.md --target wasm --deny-warn
moon run --target native cmd/demo
```

业务包在 `moon.pkg` 中导入 `"chihuan373/MoonRSocket"` 和 `"chihuan373/MoonRSocket/wire"`。以下测试使用默认包名。发起操作会得到一组有序动作。`Send` 交给传输层，`Deliver` 交给应用，遇到 `CloseTransport` 时关闭连接。

## 单次查询和单向通知

客户端用奇数流号，服务端用偶数流号。通知在发出后就结束，不等待业务响应。

```mbt check
///|
test "guide: RPC and one-way notification" {
  let c = @MoonRSocket.client()
  let s = @MoonRSocket.server()
  guard c.start(0L) is [Send(setup)] else { fail("setup") }
  ignore(s.receive(setup))
  let (id, actions) = c.request_response(@wire.payload(b"ping"))
  guard actions is [Send(req)] && s.receive(req) is [Deliver(Requested(1, _))] else {
    fail("query")
  }
  guard s.try_next(id, @wire.payload(b"pong")) is [Send(reply)] else {
    fail("reply")
  }
  assert_true(
    c.receive(reply) is [Deliver(Next(1, p)), Deliver(Completed(1))] &&
    p.data == b"pong",
  )
  guard s.fire_and_forget(@wire.payload(b"updated")).1 is [Send(note)] else {
    fail("notice")
  }
  assert_true(c.receive(note) is [Deliver(Notification(2, _))])
  assert_eq(c.active_count(), 0)
}
```

## 没有额度时保留数据

当 `try_next` 返回 `WouldBlock`，应用仍持有未发送的数据。下例等到收到追加额度后重试。连接级推送使用流 0，不改变订阅的可用额度。

```mbt check
///|
test "guide: pause, push, grant and cancel" {
  let c = @MoonRSocket.client()
  let s = @MoonRSocket.server()
  guard c.start(0L) is [Send(setup)] else { fail("setup") }
  ignore(s.receive(setup))
  let p = @wire.payload(b"price")
  let (id, opening) = c.request_stream(p, 1)
  guard opening is [Send(req)] else { fail("request") }
  ignore(s.receive(req))
  guard s.try_next(id, p) is [Send(one)] else { fail("one") }
  ignore(c.receive(one))
  guard c.metadata_push(b"region=cn") is [Send(push)] else { fail("push") }
  assert_true(s.receive(push) is [Deliver(MetadataPushed(b"region=cn"))])
  let blocked = try {
    ignore(s.try_next(id, p))
    false
  } catch {
    @MoonRSocket.WouldBlock => true
    e => raise e
  }
  assert_true(blocked)
  guard c.request_n(id, 1) is [Send(more)] else { fail("grant") }
  ignore(s.receive(more))
  guard s.try_next(id, p) is [Send(two)] else { fail("two") }
  ignore(c.receive(two))
  guard c.cancel(id) is [Send(stop)] else { fail("cancel") }
  assert_true(s.receive(stop) is [Deliver(Cancelled(1))])
}
```

## 通道的两个方向独立结束

客户端提交最后一条数据后仍能接收服务端的处理结果。若发生流级错误，检查 `Failed` 事件。连接级错误则产生 `Closed`。

```mbt check
///|
test "guide: half-close and reply" {
  let c = @MoonRSocket.client()
  let s = @MoonRSocket.server()
  guard c.start(0L) is [Send(setup)] else { fail("setup") }
  ignore(s.receive(setup))
  let (id, a) = c.request_channel(@wire.payload(b"sensor"), 1)
  guard a is [Send(f)] &&
    s.receive(f) is [Send(grant), Deliver(ChannelOpened(_, _, _, false))] else {
    fail("open")
  }
  ignore(c.receive(grant))
  guard c.try_next(id, @wire.payload(b"32"), last=true) is [Send(value)] else {
    fail("send")
  }
  ignore(s.receive(value))
  assert_eq(s.active_count(), 1)
  guard s.try_next(id, @wire.payload(b"ok"), last=true) is [Send(ack)] else {
    fail("ack")
  }
  ignore(c.receive(ack))
  assert_eq((c.active_count(), s.active_count()), (0, 0))
}
```

## 租约与会话恢复

租约限制新请求数量。订阅中的追加额度不占用新租约。示例中的令牌只适用于测试。实际连接要使用唯一、不可预测的令牌，限定保存时间，并由应用保护传输通道。

```mbt check
///|
test "guide: negotiate leases and resume the same session" {
  let c = @MoonRSocket.client(
    params=@wire.setup_params(lease=true, token=b"demo-only"),
  )
  let s = @MoonRSocket.server()
  guard c.start(0L) is [Send(setup), Send(client_lease)] else { fail("setup") }
  guard s.receive(setup) is [Send(server_lease), Deliver(Ready(_))] else {
    fail("lease")
  }
  ignore(c.receive(server_lease))
  ignore(s.receive(client_lease))
  assert_true(c.suspend(1L) && s.suspend(1L))
  guard s.restore(c.begin_resume(2L), 2L) is [Send(ok), Send(new_lease)] else {
    fail("resume")
  }
  guard c.restore(ok, 2L) is [Send(reverse)] else { fail("resume ok") }
  ignore(s.receive(reverse))
  ignore(c.receive(new_lease))
  assert_true(c.is_open() && s.is_open())
}
```

自定义传输层应调用 `tick` 推进单调时钟，按序执行全部动作，向 `receive_bytes` 传入不含 TCP 长度前缀的完整帧体。启用恢复时，写入前对每批新动作调用一次 `record_sent`。重放不再计入位置。Native TCP 适配层代办这些工作。断开后由应用选择重连或销毁会话，恢复可能因缓存淘汰或过期而失败。

## 三个完整示例

```sh
moon run examples/market
moon run examples/orders
moon run examples/telemetry
```

- [行情](examples/market/main.mbt)在第 2 条暂停，追加 1 条额度后取消。
- [订单](examples/orders/main.mbt)让一个查询失败，再验证进度订阅仍能完成。
- [遥测](examples/telemetry/main.mbt)在第一个分片后模拟断线，恢复时仅重放缺失的分片。

## 在另一个模块中验证

在仓库根目录用 PowerShell 7 执行 `pwsh -File .github/scripts/verify.ps1`。脚本调用 `moon package --list`，解压本地包，将行情示例复制到单独的应用模块，在临时工作区中引用该包，并用 Wasm 运行。脚本不会上传包。

[条款与测试索引](docs/conformance.md)按规范行号列出受测行为。[资源限制](docs/architecture.md)说明请求额度、重组空间、恢复窗口以及断线后的处理。

测试分组、计数方法和覆盖范围见[回归测试](docs/testing.md)。更多细节见[协议验证](docs/compatibility.md)、[Java 联调](tests/interop/README.md)和[性能基准](docs/benchmarks.md)。本项目按 Apache-2.0 许可发布。
