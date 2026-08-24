import '../../features/disk/services/disk_storage_service.dart';
import '../../features/hid/services/keyboard_service.dart';
import '../../features/net/services/ncm_service.dart';
import '../../features/serial/services/serial_service.dart';
import '../../features/cam/services/uvc_service.dart';
import '../usb/application/manager_runtime_coordinator.dart';
import '../usb/application/usb_orchestrator.dart';
import '../daemon/core_client.dart';
import '../daemon/core_deployment_service.dart';
import '../daemon/root_shell_service.dart';
import '../usb/infrastructure/core/v2_core_gateway.dart';
import '../usb/application/ports/desired_state_repository.dart';
import '../usb/application/ports/manager_runtime_ports.dart';
import '../usb/infrastructure/persistence/json_desired_state_repository.dart';
import '../usb/infrastructure/runtime/ncm_runtime_adapter.dart';
import '../usb/infrastructure/runtime/serial_runtime_adapter.dart';
import '../usb/infrastructure/runtime/uvc_runtime_adapter.dart';

/// The composition root for the control-plane migration. Feature code must not
/// create or fetch these dependencies through static service locators.
class AppDependencies {
  AppDependencies({
    required this.desiredStateRepository,
    required this.usb,
    required this.ncmRuntime,
    required this.serialRuntime,
    required this.uvcRuntime,
    required this.keyboardDataPlane,
    required this.corePort,
  });

  final DesiredStateRepository desiredStateRepository;
  final UsbOrchestrator usb;
  final NcmService ncmRuntime;
  final SerialService serialRuntime;
  final UvcService uvcRuntime;
  final KeyboardService keyboardDataPlane;
  final CorePort corePort;

  static Future<AppDependencies> create() async {
    final repository = await JsonDesiredStateRepository.open();
    final disks = DiskStorageService();
    final root = RootShellService.shared;
    final core = CoreClient.shared;
    final deployment = CoreDeploymentService.shared;
    final ncmRuntime = NcmService(shell: root, core: core);
    final serialRuntime = SerialService(
      shell: root,
      core: core,
      deployment: deployment,
    );
    final uvcRuntime = UvcService(root);
    final keyboardDataPlane = KeyboardService(core);
    return AppDependencies(
      desiredStateRepository: repository,
      ncmRuntime: ncmRuntime,
      serialRuntime: serialRuntime,
      uvcRuntime: uvcRuntime,
      keyboardDataPlane: keyboardDataPlane,
      corePort: core,
      usb: UsbOrchestrator(
        repository: repository,
        loadDisks: disks.load,
        coreGateway: V2CoreGateway(root, deployment, core),
        runtimeCoordinator: ManagerRuntimeCoordinator([
          NcmRuntimeAdapter(ncmRuntime),
          SerialRuntimeAdapter(serialRuntime),
          UvcRuntimeAdapter(uvcRuntime),
        ]),
      ),
    );
  }
}
