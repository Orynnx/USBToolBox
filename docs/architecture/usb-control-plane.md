# HyperUSB 控制面架构

本文冻结 **HyperUSB Control Plane Refactor v1.1** 的实现边界。详细实施规格以本次任务附带的《HyperUSB 控制面重构架构设计》为唯一准则；本文为仓库内的长期架构索引和迁移约束。

## 边界

重构控制面，而非重写 ConfigFS、Android USB lease/恢复、Mass Storage LUN、HID 编码、CDC ACM/NCM/UVC 描述符，或 Core 的 V4L2 UVC 机制。页面视觉和已存在的业务范围同样保持不变。

在迁移完成前，旧服务只可作为单向兼容 facade 调用新控制面；新控制面不得反向依赖 Feature 服务。

## 所有权与状态

`UsbOrchestrator` 是 Manager 对 USB Desired State 与 `UsbSystemState` 的唯一写入者和唯一配置变更入口。UI 只订阅系统状态并提交 `UsbIntent`；它不得保存 enabled、ready、endpoint 或 Core running 的副本。

状态必须严格分离：

| 状态 | Owner | 含义 |
| --- | --- | --- |
| Desired | `UsbOrchestrator` + `DesiredStateRepository` | 用户意图，原子持久化并有 schema/revision |
| Applied | Core `CoreStateStore` | 最近一次被 Core 成功确认的目标和 session |
| Observed | Core `CoreStateStore` | 真实 UDC、ConfigFS、endpoint、恢复与故障观测 |
| Runtime | 对应 Runtime Adapter | UVC、NCM、Serial 等旁路进程的会话绑定和健康情况 |

`UsbSystemState` 由上述状态派生 health 与 Feature 状态。相同 Desired State 仍必须核验 Observed State；漂移时必须执行 reconcile，而不是在内存比较后宣称成功。

## 会话和执行模型

每个端点生命周期使用 `(coreInstanceId, generation)` 作为 `UsbSessionToken`。任何可能解绑 UDC 的 Core Apply、回滚或恢复 Android USB 都递增 generation；Core 重启改变 instanceId。UVC、NCM、Serial、HID Job 以及所有缓存 endpoint/ifname 均必须绑定该 token，失配时不得显示 Ready。

Manager 的配置事务在单一 mutation queue 中执行：preflight、持久化新 Desired State、生成 Core/Runtime plan、停止失效 runtime、Core apply、按新 token 启动 runtime、验证；若失败则回滚到上一个稳定目标。整个操作共享一个从入队开始计算的 deadline。Desired State 在硬件失败时仍保留，失败与回滚失败必须可见地呈现为 `Degraded` 或 `RestorePending`。

Core 由唯一的 `UsbController` 持有 `UsbSession`。只读 `hello`、`status` 和 `request.status` 从原子 Snapshot 快速返回；`apply`、`reconcile`、`restore` 进入有界控制队列；HID Job 进入独立 JobManager。数据面（HID 字节、UVC 帧、Serial 字节、NCM 流量）不得占用控制锁。

## Runtime 边界

`ManagerRuntimeCoordinator` 仅编排 UVC、NCM、Serial Adapter 的 probe/start/stop/rollback，并不保存 Desired State 或发起 Core Apply。Adapter 只返回 observation/event，不能改写系统状态。

Core 返回真实 endpoint 和 NCM ifname；Manager 不猜测 `/dev/*` 或 ConfigFS 路径。ConfigFS `hyperusb%d` 只是模板，NCM 必须以 device MAC 在 `/sys/class/net` 匹配真实网卡。NCM 脚本仅执行 root 网络动作；其资源部署、生命周期和健康映射归 `NcmScriptInstaller` 与 `NcmRuntimeAdapter`。

## 迁移门禁

Phase 0 固定 NCM 脚本为 LF 并用 `sh -n` 测试，随后才迁移状态模型。最终门禁包括：Feature 不 import CoreClient、RootShellService 或 UsbSessionService；`core/usb` 不 import Feature；不保留 `desiredEnabled` 或硬编码 endpoint；不存在除 Composition Root 之外的隐式 `instance/shared` 所有权。
