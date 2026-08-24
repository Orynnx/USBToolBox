import 'dart:async';
import '../../features/disk/models/virtual_disk.dart';
import '../../features/disk/services/disk_storage_service.dart';
import 'core_client.dart';
import 'core_deployment_service.dart';
import 'root_shell_service.dart';

/// 全局启动引导与预检初始化结果
class BootstrapResult {
  const BootstrapResult({
    required this.rootGranted,
    required this.coreReady,
    this.coreStatus,
    this.networkStatus,
    this.virtualDisks = const [],
    this.coreRestarted = false,
    this.errorMessage,
  });

  final bool rootGranted;
  final bool coreReady;
  final CoreStatus? coreStatus;
  final CoreNetworkStatus? networkStatus;
  final List<VirtualDisk> virtualDisks;
  final bool coreRestarted;
  final String? errorMessage;
}

/// 统一启动服务：在应用开屏阶段集中完成 Root 会话建立、Core 守护进程就绪校验与全局状态预拉取
class BootstrapService {
  BootstrapService({
    RootShellService? root,
    CoreClient? client,
    CoreDeploymentService? deployment,
    DiskStorageService? disks,
  }) : _root = root ?? RootShellService.shared,
       _disks = disks ?? DiskStorageService() {
    _client =
        client ??
        (identical(_root, RootShellService.shared)
            ? CoreClient.shared
            : CoreClient(_root));
    _deployment =
        deployment ??
        (identical(_root, RootShellService.shared) &&
                identical(_client, CoreClient.shared)
            ? CoreDeploymentService.shared
            : CoreDeploymentService(_root, _client));
  }

  final RootShellService _root;
  late final CoreClient _client;
  late final CoreDeploymentService _deployment;
  final DiskStorageService _disks;

  /// 执行完整的预检与就绪流程
  Future<BootstrapResult> bootstrap({
    void Function(String stepMessage)? onProgress,
  }) async {
    try {
      // 1. 检查并建立持久化 Root 会话
      onProgress?.call('checkingRoot');
      final hasRoot = await _root.probeRoot();
      if (!hasRoot) {
        return const BootstrapResult(
          rootGranted: false,
          coreReady: false,
          errorMessage: 'root_permission_required',
        );
      }

      // 2. 检查并确保 Core 守护进程安装与运行
      onProgress?.call('deployingCore');
      await _deployment.ensureReady();

      // 3. 预加载虚拟磁盘
      onProgress?.call('loadingDisks');
      final disks = await _disks.load();

      // 4. STATUS 已携带网络 Function 的实际状态；只对旧 Core 回退到
      // NET_STATUS，避免启动时多一次 root shell / Unix Socket 往返。
      onProgress?.call('fetchingStatus');
      final coreStatus = await _client.getStatus();
      final networkStatus =
          coreStatus.network ?? await _client.getNetworkStatus();

      onProgress?.call('ready');
      return BootstrapResult(
        rootGranted: true,
        coreReady: true,
        coreStatus: coreStatus,
        networkStatus: networkStatus,
        virtualDisks: disks,
        coreRestarted: _deployment.coreInstanceChangedDuringLastEnsure,
      );
    } catch (e) {
      return BootstrapResult(
        rootGranted: _root.state == RootState.available,
        coreReady: false,
        errorMessage: '$e',
      );
    }
  }
}
