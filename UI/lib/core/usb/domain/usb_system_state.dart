import 'usb_desired_state.dart';
import 'usb_failure.dart';
import 'usb_operation.dart';
import 'usb_session_token.dart';

enum UsbSystemHealth {
  unavailable,
  suspended,
  ready,
  degraded,
  restorePending,
  failed,
}

enum UsbMutationPhase {
  idle,
  preflight,
  stoppingRuntimes,
  applyingCore,
  discoveringEndpoints,
  startingRuntimes,
  verifying,
  rollingBack,
}

class CoreEndpointSnapshot {
  const CoreEndpointSnapshot({
    this.hidEndpoint,
    this.serialEndpoint,
    this.uvcVideoNode,
    this.uvcSocketPath,
    this.ncmIfname,
  });

  final String? hidEndpoint;
  final String? serialEndpoint;
  final String? uvcVideoNode;
  final String? uvcSocketPath;
  final String? ncmIfname;
}

class CoreTargetConfig {
  const CoreTargetConfig({
    required this.keyboardEnabled,
    required this.enabledDiskIds,
    required this.serialEnabled,
    required this.ncmEnabled,
    required this.uvcEnabled,
  });

  final bool keyboardEnabled;
  final Set<String> enabledDiskIds;
  final bool serialEnabled;
  final bool ncmEnabled;
  final bool uvcEnabled;
}

class AppliedUsbState {
  const AppliedUsbState({
    required this.coreInstanceId,
    required this.revision,
    required this.sessionToken,
    required this.target,
    required this.endpoints,
    required this.reenumerated,
  });

  final String coreInstanceId;
  final int revision;
  final UsbSessionToken sessionToken;
  final CoreTargetConfig target;
  final CoreEndpointSnapshot endpoints;
  final bool reenumerated;
}

class ObservedUsbState {
  const ObservedUsbState({
    required this.coreConnected,
    required this.corePhase,
    required this.androidUsbRestored,
    required this.gadgetPresent,
    required this.udcBound,
    required this.expectedFunctionsPresent,
    required this.lastObservedAt,
    this.coreInstanceId,
    this.generation,
    this.udcName,
    this.udcState,
    this.endpoints = const CoreEndpointSnapshot(),
    this.lastCoreFailure,
  });

  final bool coreConnected;
  final String corePhase;
  final String? coreInstanceId;
  final int? generation;
  final bool androidUsbRestored;
  final bool gadgetPresent;
  final String? udcName;
  final bool udcBound;
  final String? udcState;
  final bool expectedFunctionsPresent;
  final CoreEndpointSnapshot endpoints;
  final DateTime lastObservedAt;
  final UsbFailure? lastCoreFailure;

  factory ObservedUsbState.unavailable() => ObservedUsbState(
    coreConnected: false,
    corePhase: 'unavailable',
    androidUsbRestored: false,
    gadgetPresent: false,
    udcBound: false,
    expectedFunctionsPresent: false,
    lastObservedAt: DateTime.fromMillisecondsSinceEpoch(0),
  );
}

enum RuntimePhase { stopped, starting, ready, degraded, failed }

class ManagerRuntimeState {
  const ManagerRuntimeState({
    this.uvc = const RuntimeStatus(),
    this.ncm = const RuntimeStatus(),
    this.serial = const RuntimeStatus(),
  });

  final RuntimeStatus uvc;
  final RuntimeStatus ncm;
  final RuntimeStatus serial;
}

class RuntimeStatus {
  const RuntimeStatus({
    this.phase = RuntimePhase.stopped,
    this.sessionToken,
    this.lastError,
  });

  final RuntimePhase phase;
  final UsbSessionToken? sessionToken;
  final String? lastError;
}

class UsbSystemState {
  const UsbSystemState({
    required this.desired,
    required this.observed,
    required this.runtimes,
    required this.health,
    required this.mutationPhase,
    this.applied,
    this.activeOperation,
    this.lastFailure,
  });

  factory UsbSystemState.initial(DesiredUsbState desired) => UsbSystemState(
    desired: desired,
    observed: ObservedUsbState.unavailable(),
    runtimes: const ManagerRuntimeState(),
    health: UsbSystemHealth.unavailable,
    mutationPhase: UsbMutationPhase.idle,
  );

  final DesiredUsbState desired;
  final AppliedUsbState? applied;
  final ObservedUsbState observed;
  final ManagerRuntimeState runtimes;
  final UsbSystemHealth health;
  final UsbMutationPhase mutationPhase;
  final UsbOperation? activeOperation;
  final UsbFailure? lastFailure;
}
