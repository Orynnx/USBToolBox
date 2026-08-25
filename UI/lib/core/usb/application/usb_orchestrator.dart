import 'dart:developer' as developer;

import '../domain/usb_intent.dart';
import '../domain/usb_operation.dart';
import '../domain/usb_session_token.dart';
import '../domain/usb_system_state.dart';
import '../domain/virtual_disk.dart';
import 'ports/core_gateway.dart';
import 'ports/desired_state_repository.dart';
import 'usb_intent_reducer.dart';
import 'manager_runtime_coordinator.dart';
import 'usb_health_monitor.dart';
import 'usb_mutation_queue.dart';
import 'usb_state_store.dart';
import 'usb_transaction_runner.dart';

/// The only public configuration-mutation entry point for Manager. Data-plane
/// APIs deliberately do not pass through this queue.
class UsbOrchestrator {
  factory UsbOrchestrator({
    required DesiredStateRepository repository,
    required Future<List<VirtualDisk>> Function() loadDisks,
    required CoreGateway coreGateway,
    UsbIntentReducer reducer = const UsbIntentReducer(),
    UsbMutationQueue? queue,
    ManagerRuntimeCoordinator? runtimeCoordinator,
  }) {
    final runtimes = runtimeCoordinator ?? const ManagerRuntimeCoordinator([]);
    return UsbOrchestrator._(
      repository,
      loadDisks,
      coreGateway,
      reducer,
      queue ?? UsbMutationQueue(),
      runtimes,
    );
  }

  UsbOrchestrator._(
    this._repository,
    this._loadDisks,
    CoreGateway coreGateway,
    this._reducer,
    this._queue,
    ManagerRuntimeCoordinator runtimeCoordinator,
  ) : _coreGateway = coreGateway,
      _runtimeCoordinator = runtimeCoordinator,
      _runner = UsbTransactionRunner(coreGateway, runtimes: runtimeCoordinator);

  final DesiredStateRepository _repository;
  final Future<List<VirtualDisk>> Function() _loadDisks;
  final UsbIntentReducer _reducer;
  final UsbMutationQueue _queue;
  final CoreGateway _coreGateway;
  final ManagerRuntimeCoordinator _runtimeCoordinator;
  final UsbTransactionRunner _runner;
  UsbStateStore? _store;
  UsbHealthMonitor? _healthMonitor;

  UsbSystemState get current => _requireStore.current;
  Stream<UsbSystemState> get states => _requireStore.changes;
  UsbStateStore get _requireStore {
    final store = _store;
    if (store == null) {
      throw StateError('UsbOrchestrator.initialize must be called first');
    }
    return store;
  }

  Future<void> initialize() async {
    if (_store != null) {
      return;
    }
    final desired = await _repository.load();
    _store = UsbStateStore(UsbSystemState.initial(desired));
    final core = _coreGateway;
    if (core is CoreStatusGateway) {
      _healthMonitor = UsbHealthMonitor(
        core: core as CoreStatusGateway,
        runtimes: _runtimeCoordinator,
        read: () => _requireStore.current,
        publish: _publishHealth,
        onSessionDrift: () => dispatch(const ReconcileUsb()),
      )..start();
    }
  }

  Future<UsbSystemState> dispatch(UsbIntent intent) => _queue.enqueue(() async {
    final store = _requireStore;
    final previousState = store.current;
    final currentDesired = await _repository.load();
    final reduced = _reducer.reduce(currentDesired, intent);
    final reconcileOnly = intent is ReconcileUsb;
    final target = reconcileOnly
        ? reduced
        : reduced.copyWith(revision: currentDesired.revision + 1);
    final operation = UsbOperation(
      id: 'op-${DateTime.now().microsecondsSinceEpoch}',
      revision: target.revision,
      enqueuedAt: DateTime.now(),
      deadline: DateTime.now().add(const Duration(seconds: 30)),
    );
    developer.log(
      'dispatch start intent=${intent.runtimeType} operation=${operation.id} '
      'revision=${target.revision} reconcileOnly=$reconcileOnly',
      name: 'HyperUSB.Orchestrator',
    );
    store.publish(
      UsbSystemState(
        desired: target,
        observed: previousState.observed,
        runtimes: previousState.runtimes,
        health: previousState.health,
        mutationPhase: UsbMutationPhase.applyingCore,
        activeOperation: operation,
      ),
    );
    if (!reconcileOnly) await _repository.save(target);
    final result = await _runner.run(
      previous: currentDesired,
      desired: target,
      disks: await _loadDisks(),
      operation: operation,
      previousApplied: previousState.applied,
      previousRuntimes: previousState.runtimes,
      previousObserved: previousState.observed,
      reconcileOnly: reconcileOnly,
    );
    store.publish(result);
    developer.log(
      'dispatch complete operation=${operation.id} health=${result.health.name} '
      'corePhase=${result.observed.corePhase} '
      'failure=${result.lastFailure?.message ?? '-'}',
      name: 'HyperUSB.Orchestrator',
    );
    return result;
  });

  Future<void> dispose() async {
    _healthMonitor?.stop();
    _healthMonitor = null;
    final store = _store;
    _store = null;
    if (store != null) await store.dispose();
  }

  void _publishHealth(
    CoreGatewaySnapshot snapshot,
    ManagerRuntimeState runtimes,
  ) {
    final store = _store;
    if (store == null || store.current.mutationPhase != UsbMutationPhase.idle) {
      return;
    }
    final current = store.current;
    final appliedToken = current.applied?.sessionToken;
    final coreToken = snapshot.instanceId == null
        ? null
        : UsbSessionToken(
            coreInstanceId: snapshot.instanceId!,
            generation: snapshot.generation ?? 0,
          );
    final health = deriveUsbSystemHealth(
      desired: current.desired,
      coreActive: snapshot.active,
      appliedToken: appliedToken,
      observedCoreToken: coreToken,
      runtimes: runtimes,
      storageLuns: snapshot.storageLuns,
      lastFailure: current.lastFailure,
    );
    store.publish(
      UsbSystemState(
        desired: current.desired,
        applied: current.applied,
        observed: snapshot.toObserved(),
        runtimes: runtimes,
        health: health,
        mutationPhase: UsbMutationPhase.idle,
        lastFailure: current.lastFailure,
      ),
    );
  }
}
