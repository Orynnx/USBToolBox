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
    ObservedUsbState? previousObserved,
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
        // 契约：Runtime-only 变更不得伪造 Core 观测。沿用上一份真实观测，
        // 磁盘 ID 永远不允许被填进 storageLuns 这类协议字段。
        observedOverride: coreApplyRequired || !desired.masterEnabled
            ? null
            : previousObserved,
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
      if (desired.masterEnabled &&
          plan.uvcRotationChanged &&
          desired.uvc.enabled &&
          !plan.uvcRuntimeChanged) {
        // 旋转快速路径：失败只记录日志，绝不能让像素变换拖垮已成功的组合。
        try {
          await _runtimes.rotateUvc(
            desired.uvc.rotation,
            deadline: operation.deadline,
          );
        } catch (rotationError) {
          developer.log(
            'uvc rotation fast-path failed; composition kept',
            name: 'HyperUSB.Transaction',
            error: rotationError,
          );
        }
      }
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
      CoreGatewaySnapshot? rollbackSnapshot;
      if (changedCore) {
        try {
          rollbackSnapshot = previous.masterEnabled
              ? await _core.apply(previous, disks, deadline: operation.deadline)
              : await _core.restoreAndroidUsb(
                  previous,
                  deadline: operation.deadline,
                );
        } catch (rollbackError) {
          rollbackFailure = UsbFailure(
            code: 'rollback_failed',
            stage: 'rollingBack',
            message: '$rollbackError',
          );
        }
      }
      try {
        await _runtimes.rollback(
          rollbackToken: previousApplied?.sessionToken,
          deadline: operation.deadline,
        );
      } catch (rollbackError) {
        rollbackFailure ??= UsbFailure(
          code: 'runtime_rollback_failed',
          stage: 'rollingBack',
          message: '$rollbackError',
        );
      }
      // 契约：回滚到上一个稳定目标意味着旁路 Runtime 也必须恢复运行。
      // 否则 Desired 已回退而数据面全部停止，系统进入"假关机"状态。
      var healedRuntimes = const ManagerRuntimeState();
      var runtimeHealed = false;
      if (rollbackFailure == null &&
          previous.masterEnabled &&
          rollbackSnapshot != null &&
          rollbackSnapshot.active) {
        try {
          healedRuntimes = await _runtimes.startRequired(
            token: UsbSessionToken(
              coreInstanceId:
                  rollbackSnapshot.instanceId ?? 'legacy-core',
              generation: rollbackSnapshot.generation ?? 0,
            ),
            endpoints: rollbackSnapshot.endpoints,
            desired: previous,
            deadline: operation.deadline,
          );
          runtimeHealed = true;
        } catch (healError) {
          developer.log(
            'runtime rollback restart failed',
            name: 'HyperUSB.Transaction',
            error: healError,
          );
          rollbackFailure = UsbFailure(
            code: 'runtime_rollback_failed',
            stage: 'rollingBack',
            message: '$healError',
          );
        }
      }
      final failure = UsbFailure(
        code: 'apply_failed',
        stage: 'applyingCore',
        message: '$error',
        rollbackFailure: rollbackFailure,
      );
      final healed = rollbackFailure == null && runtimeHealed;
      return UsbSystemState(
        desired: desired,
        // 回滚成功时 Applied 必须反映被恢复的上一个目标，而不是留空。
        applied: healed && rollbackSnapshot != null
            ? _appliedFromSnapshot(
                previous,
                rollbackSnapshot,
                reenumerated: false,
              )
            : null,
        observed: rollbackSnapshot?.toObserved() ??
            ObservedUsbState.unavailable(),
        runtimes: healedRuntimes,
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
    ObservedUsbState? observedOverride,
  }) {
    final active = snapshot.active;
    return UsbSystemState(
      desired: desired,
      applied: _appliedFromSnapshot(
        desired,
        snapshot,
        reenumerated: reenumerated,
      ),
      observed: observedOverride ?? snapshot.toObserved(),
      runtimes: const ManagerRuntimeState(),
      health: desired.masterEnabled
          ? (active ? UsbSystemHealth.ready : UsbSystemHealth.degraded)
          : UsbSystemHealth.suspended,
      mutationPhase: UsbMutationPhase.idle,
    );
  }

  AppliedUsbState? _appliedFromSnapshot(
    DesiredUsbState source,
    CoreGatewaySnapshot snapshot, {
    required bool reenumerated,
  }) {
    if (!snapshot.active) return null;
    final instanceId = snapshot.instanceId ?? 'legacy-core';
    return AppliedUsbState(
      coreInstanceId: instanceId,
      revision: source.revision,
      sessionToken: UsbSessionToken(
        coreInstanceId: instanceId,
        generation: snapshot.generation ?? 0,
      ),
      target: CoreTargetConfig(
        keyboardEnabled: source.keyboard.enabled,
        enabledDiskIds: source.storage.enabledDiskIds,
        serialEnabled: source.serial.enabled,
        ncmEnabled: source.ncm.enabled,
        uvcEnabled: source.uvc.enabled,
      ),
      endpoints: snapshot.endpoints,
      reenumerated: reenumerated,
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
