# HyperUSB Core Protocol v2 草案

本草案记录控制面重构期间的目标协议；现有文本协议在迁移期仅由 legacy parser 兼容，禁止继续向其中增加新能力。

## 编码和边界

- Unix socket 使用一行一个 UTF-8 JSON 对象，单请求、响应和连接数均有上限。
- 所有响应携带请求 `id` 与 `v: 2`；解析失败和越界请求返回结构化错误。
- `status`、`hello`、`request.status` 读取最近一次 `CoreSnapshot`，不得等待控制队列、HID Job 或即时 ConfigFS 扫描。结果必须包含 `observedAt`。

## 请求

```json
{"v":2,"id":"op-42","method":"apply","params":{"schemaVersion":2,"managerInstanceId":"manager-1","requestId":"op-42","revision":42,"target":{}}}
```

首批方法：`hello`、`status`、`apply`、`reconcile`、`request.status`、`probe_image`、`job.start`、`job.status`、`job.cancel`。NCM 状态是统一 `status` 的一部分，不再拥有独立的 v2 真值接口。

Apply 使用 `(managerInstanceId, requestId, revision)`：相同 requestId 且内容相同返回 pending 或缓存结果；内容不同返回 `request_conflict`；同一 Manager 的旧 revision 返回 `stale_revision`。超时后 Manager 必须先查询 requestId 的结果。

若 Apply 的配置通过文件传递，Core 只接受工作目录内 canonicalize 后仍在允许目录的普通文件；拒绝符号链接、权限异常和目录。Manager 以临时文件、flush、rename 原子生成请求文件。

## 响应

成功：

```json
{"v":2,"id":"op-42","ok":true,"result":{"instanceId":"core-1","generation":7,"phase":"active","endpoints":{},"observed":{}}}
```

失败：

```json
{"v":2,"id":"op-42","ok":false,"error":{"code":"udc_bind_failed","stage":"binding","message":"...","retryable":true,"snapshot":{}}}
```

`generation` 与 `instanceId` 构成所有端点 Runtime 的 `UsbSessionToken`。凡发生或可能发生 UDC/ConfigFS 生命周期边界的操作，包括失败后的回滚与 Android USB 恢复，均递增 generation。纯 Manager Runtime 变更不递增 generation。

## Job 平面

HID 长文本通过 `job.start(type=hid_batch, sessionToken, strokes, interval)` 创建，返回 `jobId`。Job 在独立 Worker 执行，支持 `job.status` 和 `job.cancel`，并报告 completed/total。Apply 或 Restore 前取消旧 token 的 Job；generation 变化后旧 Job 以 `session_invalidated` 失败。Job 的 sleep、端点背压或取消等待不得阻塞 status、apply、restore 或 shutdown。
