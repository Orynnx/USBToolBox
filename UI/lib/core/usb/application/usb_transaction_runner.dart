import 'dart:developer' as developer;

import '../domain/usb_desired_state.dart';
import '../domain/usb_failure.dart';
import '../domain/usb_operation.dart';
import '../domain/usb_session_token.dart';
import '../domain/usb_system_state.dart';
import '../domain/virtual_disk.dart';
import 'ports/core_gateway.dart';
import 'ports/runtime_ports.dart';
import 'manager_runtime_coordinator.dart';
import 'usb_apply_planner.dart';

class UsbTransactionRunner {
  UsbTransactionRunner(this._core, {ManagerRuntimeCoordinator? runtimes})
    : _runtimes = runtimes ?? const ManagerRuntimeCoordinator([]);

  final CoreGateway _core;
  final ManagerRuntimeCoordinator _runtimes;
  static const _planner = UsbApplyPlanner();

  Future<UsbSystemState> run({
    required DesiredUsbState previous,
    required DesiredUsbState desired,
    required List<VirtualDisk> disks,
    required UsbOperation operation,
    AppliedUsbState? previousApplied,
    ManagerRuntimeState previousRuntimes = const ManagerRuntimeState(),
    bool reconcileOnly = false,
  }) async {
    final plan = _planner.plan(previous: previous, target: desired);
    final coreApplyRequired =
        desired.masterEnabled &&
        (reconcileOnly || plan.coreApplyRequired || previousApplied == null);
    final runtimeKinds = <RuntimeKind>{
      if (plan.ncmRuntimeChanged) RuntimeKind.ncm,
      if (plan.serialModeChanged) RuntimeKind.serial,
      if (plan.uvcRuntimeChanged) RuntimeKind.uvc,
    };
    final changedCore = coreApplyRequired || !desired.masterEnabled;
    try {
      developer.log(
        'transaction start operation=${operation.id} changedCore=$changedCore '
        'coreApplyRequired=$coreApplyRequired runtimes=${runtimeKinds.map((e) => e.name).join(',')}',
        name: 'HyperUSB.Transaction',
      );
      if (changedCore) {
        await _runtimes.stopInvalidated(
          previousApplied?.sessionToken,
          deadline: operation.deadline,
        );
      } else if (runtimeKinds.isNotEmpty) {
        await _runtimes.stopKinds(
          runtimeKinds,
          previousApplied?.sessionToken,
          deadline: operation.deadline,
        );
      }
      final snapshot = !desired.masterEnabled
          ? await _core.restoreAndroidUsb(desired, deadline: operation.deadline)
          : coreApplyRequired
          ? await (reconcileOnly
                ? _core.reconcile(desired, disks, deadline: operation.deadline)
                : _core.apply(desired, disks, deadline: operation.deadline))
          : _snapshotFromApplied(previousApplied!);
      developer.log(
        'core stage complete operation=${operation.id} active=${snapshot.active} '
        'generation=${snapshot.generation} ncm=${snapshot.endpoints.ncmIfname} '
        'serial=${snapshot.endpoints.serialEndpoint} uvc=${snapshot.endpoints.uvcSocketPath}',
        name: 'HyperUSB.Transaction',
      );
      final result = _success(
        desired,
        snapshot,
        operation,
        reenumerated: coreApplyRequired && plan.reenumerates,
      );
      final applied = result.applied;
      if (applied == null) return result;
      final runtimes = changedCore
          ? await _runtimes.startRequired(
              token: applied.sessionToken,
              endpoints: applied.endpoints,
              desired: desired,
              deadline: operation.deadline,
            )
          : runtimeKinds.isEmpty
          ? previousRuntimes
          : await _runtimes.startKinds(
              runtimeKinds,
              token: applied.sessionToken,
              endpoints: applied.endpoints,
              desired: desired,
              deadline: operation.deadline,
              previous: previousRuntimes,
            );
      developer.log(
        'runtime stage complete operation=${operation.id} '
        'ncm=${runtimes.ncm.phase.name} serial=${runtimes.serial.phase.name} '
        'uvc=${runtimes.uvc.phase.name}',
        name: 'HyperUSB.Transaction',
      );
      return UsbSystemState(
        desired: result.desired,
        applied: result.applied,
        observed: result.observed,
        runtimes: runtimes,
        health: result.health,
        mutationPhase: result.mutationPhase,
        activeOperation: result.activeOperation,
        lastFailure: result.lastFailure,
      );
    } catch (error) {
      developer.log(
        'transaction failed operation=${operation.id}',
        name: 'HyperUSB.Transaction',
        error: error,
      );
      UsbFailure? rollbackFailure;
      if (changedCore) {
        try {
          if (previous.masterEnabled) {
            await _core.apply(previous, disks, deadline: operation.deadline);
          } else {
            await _core.restoreAndroidUsb(
              previous,
              deadline: operation.deadline,
            );
          }
        } catch (rollbackError) {
          rollbackFailure = UsbFailure(
            code: 'rollback_failed',
            stage: 'rollingBack',
            message: '$rollbackError',
          );
        }
      }
      if (rollbackFailure == null) {
        try {
          await _runtimes.rollback(
            rollbackToken: previousApplied?.sessionToken,
            deadline: operation.deadline,
          );
        } catch (rollbackError) {
          rollbackFailure = UsbFailure(
            code: 'runtime_rollback_failed',
            stage: 'rollingBack',
            message: '$rollbackError',
          );
        }
      }
      final failure = UsbFailure(
        code: 'apply_failed',
        stage: 'applyingCore',
        message: '$error',
        rollbackFailure: rollbackFailure,
      );
      return UsbSystemState(
        desired: desired,
        observed: ObservedUsbState.unavailable(),
        runtimes: const ManagerRuntimeState(),
        health: rollbackFailure == null
            ? UsbSystemHealth.degraded
            : UsbSystemHealth.restorePending,
        mutationPhase: UsbMutationPhase.idle,
        lastFailure: failure,
      );
    }
  }

  UsbSystemState _success(
    DesiredUsbState desired,
    CoreGatewaySnapshot snapshot,
    UsbOperation operation, {
    required bool reenumerated,
  }) {
    final active = snapshot.active;
    final instanceId = snapshot.instanceId ?? 'legacy-core';
    final applied = active
        ? AppliedUsbState(
            coreInstanceId: instanceId,
            revision: desired.revision,
            sessionToken: UsbSessionToken(
              coreInstanceId: instanceId,
              generation: snapshot.generation ?? 0,
            ),
            target: CoreTargetConfig(
              keyboardEnabled: desired.keyboard.enabled,
              enabledDiskIds: desired.storage.enabledDiskIds,
              serialEnabled: desired.serial.enabled,
              ncmEnabled: desired.ncm.enabled,
              uvcEnabled: desired.uvc.enabled,
            ),
            endpoints: snapshot.endpoints,
            reenumerated: reenumerated,
          )
        : null;
    return UsbSystemState(
      desired: desired,
      applied: applied,
      observed: snapshot.toObserved(),
      runtimes: const ManagerRuntimeState(),
      health: desired.masterEnabled
          ? (active ? UsbSystemHealth.ready : UsbSystemHealth.degraded)
          : UsbSystemHealth.suspended,
      mutationPhase: UsbMutationPhase.idle,
    );
  }

  CoreGatewaySnapshot _snapshotFromApplied(AppliedUsbState applied) =>
      CoreGatewaySnapshot(
        connected: true,
        active: true,
        keyboard: applied.target.keyboardEnabled,
        storageLuns: applied.target.enabledDiskIds.toList(growable: false),
        serial: applied.target.serialEnabled,
        ncm: applied.target.ncmEnabled,
        uvc: applied.target.uvcEnabled,
        instanceId: applied.coreInstanceId,
        generation: applied.sessionToken.generation,
        endpoints: applied.endpoints,
      );
}
