# HyperUSB Core v2 硬件验收清单

> 本文是验收步骤，不是已通过的实机报告。

前提：Root Android 设备支持 ConfigFS，已启用无线 ADB，并直接连接 Windows Host。构建前先执行：

```powershell
cargo test --target x86_64-pc-windows-msvc
cargo clippy --target x86_64-pc-windows-msvc -- -D warnings
```

在 Root shell 启动 daemon 后，以 `toybox nc -U` 向 `/data/adb/usb_sub/usb.sock` 发送单行 v2 JSON；每次请求都应收到同 id 的 JSON 响应。

1. `hello` / `status`：记录 `instanceId` 与 `generation`；未启用任何 Function 时确认 state 为 Android、network.enabled 为 false。
2. `apply`：通过 Manager 写入 Core 工作目录内的声明式配置，并请求应用。确认 Windows 只枚举配置中声明的 Storage、HID、CDC ACM、NCM、UVC Function。
3. NCM：以 status 中的 `network` 验证 device MAC 所匹配的实际 Linux ifname；确认 Host 可获得预期 IPv4/路由，停止后 DHCP/NAT 辅助进程与规则均清理。
4. HID：使用 status 返回的 sessionToken 发起 `job.start`，轮询 `job.status` 至完成；在 Windows 记事本确认输入。重新调和后旧 token 必须失效。
5. UVC：确认 Windows 相机应用收到连续画面；后台/前台、生产者停止及 Core 重启后，Manager 以事件和 status 恢复，不依赖固定延时。
6. Storage：确认挂载、弹出、恢复 Android USB、再次挂载均不破坏镜像数据。
7. CDC ACM：确认 Host 收发字符，Core 调和或停止后端点关闭且重连不复用旧文件描述符。

验收报告必须分别记录 Host 观察、设备 session token、目标 PC 实际接收的字符或网络/视频结果。
