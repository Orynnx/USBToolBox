# HyperUSB Core v2 API

Core 仅接受 Unix socket 上的单行 JSON v2 请求：`/data/adb/usb_sub/usb.sock`。
工作目录权限为 `0700`，socket 权限为 `0600`，每行上限为 8 KiB。

每个请求包含 `v: 2`、非空 `id`、`method` 和对象 `params`。响应始终为一行 JSON：

```json
{"v":2,"id":"request-id","ok":true,"result":{}}
```

失败响应具有 `error.code`、`error.stage`、`error.message` 与 `error.retryable`。

## 只读方法

- `hello` 和 `status`：返回 Core instanceId、generation、实际 Function 状态和网络快照。
- `request.status`：参数为 `requestId`，返回最近 apply/reconcile 的完成状态。
- `probe_image`：参数为绝对 `path`，返回规范化路径和 `sizeBytes`。
- `job.status`、`job.cancel`：参数为 `jobId`，查询或取消 HID 作业。

## 控制方法

- `apply` 与 `reconcile`：参数必须有 `managerInstanceId`、`requestId`、`revision`、绝对 `configPath`。配置必须位于 Core 工作目录。相同请求会幂等返回原结果；同 requestId 的不同内容会被拒绝。
- `job.start`：目前仅支持 `type: "hid_batch"`。参数包含当前 status 提供的 `sessionToken`、1 至 128 个语义 `strokes` 和可选的 `intervalMs`（0 至 1000）。

所有写操作由唯一 USB 控制线程串行处理。status 与作业查询读取完成快照，不会等待重配置完成。
