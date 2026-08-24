import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/cam/services/uvc_service.dart';
import '../../features/hid/services/keyboard_service.dart';
import '../../features/net/services/ncm_service.dart';
import '../../features/serial/services/serial_service.dart';
import '../daemon/core_client.dart';
import 'usb_session_service.dart';

class UsbRuntimeSnapshot {
  const UsbRuntimeSnapshot({
    required this.connected,
    required this.core,
    required this.network,
    this.coreRestarted = false,
  });

  final bool connected;
  final CoreStatus core;
  final CoreNetworkStatus network;
  final bool coreRestarted;

  factory UsbRuntimeSnapshot.disconnected({String? instanceId}) =>
      UsbRuntimeSnapshot(
        connected: false,
        core: CoreStatus(
          instanceId: instanceId,
          active: false,
          storageLuns: const [],
          keyboard: false,
          serial: false,
          uvc: false,
          network: const CoreNetworkStatus.disabled(),
        ),
        network: const CoreNetworkStatus.disabled(),
      );
}

/// One foreground monitor is the authority for status displayed by Manager.
/// It also treats a Core instance change as a hard lifecycle boundary.
class UsbRuntimeCoordinator {
  UsbRuntimeCoordinator(this._client, this._session, {this.restartCleanup});

  static final shared = UsbRuntimeCoordinator(
    CoreClient.shared,
    UsbSessionService.instance,
  );

  static const _instancePreference = 'hyperusb.core.instance_id';
  static const _pollInterval = Duration(seconds: 2);

  final CoreClient _client;
  final UsbSessionService _session;
  final Future<bool> Function()? restartCleanup;
  final _snapshots = StreamController<UsbRuntimeSnapshot>.broadcast();

  UsbRuntimeSnapshot? _current;
  Timer? _timer;
  Future<void>? _refreshing;
  String? _lastInstanceId;

  Stream<UsbRuntimeSnapshot> get snapshots => _snapshots.stream;
  UsbRuntimeSnapshot? get current => _current;

  Future<void> start({
    CoreStatus? initialCore,
    CoreNetworkStatus? initialNetwork,
    bool forceReset = false,
  }) async {
    if (_timer != null) {
      await refresh();
      return;
    }
    if (initialCore != null) {
      await _accept(
        initialCore,
        initialNetwork ??
            initialCore.network ??
            const CoreNetworkStatus.disabled(),
        forceReset: forceReset,
      );
    } else {
      await refresh();
    }
    _timer = Timer.periodic(_pollInterval, (_) => unawaited(refresh()));
  }

  Future<void> refresh() {
    final running = _refreshing;
    if (running != null) return running;
    final work = _refresh();
    _refreshing = work;
    return work.whenComplete(() {
      if (identical(_refreshing, work)) _refreshing = null;
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _refresh() async {
    try {
      var core = await _client.getStatus();
      var network = core.network ?? await _client.getNetworkStatus();
      final restarted = await _isNewCoreInstance(core.instanceId);
      if (restarted) {
        _publish(
          UsbRuntimeSnapshot(
            connected: true,
            core: CoreStatus(
              instanceId: core.instanceId,
              active: false,
              storageLuns: const [],
              keyboard: false,
              serial: false,
              uvc: false,
              network: const CoreNetworkStatus.disabled(),
            ),
            network: const CoreNetworkStatus.disabled(),
            coreRestarted: true,
          ),
        );
        if (!await _resetAfterCoreRestart()) return;
        await _rememberInstance(core.instanceId);
        core = await _client.getStatus();
        network = core.network ?? await _client.getNetworkStatus();
      } else {
        await _rememberInstance(core.instanceId);
      }
      _publish(
        UsbRuntimeSnapshot(connected: true, core: core, network: network),
      );
    } catch (_) {
      _publish(UsbRuntimeSnapshot.disconnected(instanceId: _lastInstanceId));
    }
  }

  Future<void> _accept(
    CoreStatus core,
    CoreNetworkStatus network, {
    bool forceReset = false,
  }) async {
    final restarted = forceReset || await _isNewCoreInstance(core.instanceId);
    if (restarted) {
      _publish(
        UsbRuntimeSnapshot(
          connected: true,
          core: CoreStatus(
            instanceId: core.instanceId,
            active: false,
            storageLuns: const [],
            keyboard: false,
            serial: false,
            uvc: false,
            network: const CoreNetworkStatus.disabled(),
          ),
          network: const CoreNetworkStatus.disabled(),
          coreRestarted: true,
        ),
      );
      if (!await _resetAfterCoreRestart()) return;
      await _rememberInstance(core.instanceId);
      await refresh();
      return;
    }
    await _rememberInstance(core.instanceId);
    _publish(UsbRuntimeSnapshot(connected: true, core: core, network: network));
  }

  Future<bool> _isNewCoreInstance(String? instanceId) async {
    if (instanceId == null || instanceId.isEmpty) return false;
    final preferences = await SharedPreferences.getInstance();
    final previous =
        _lastInstanceId ?? preferences.getString(_instancePreference);
    // With no recorded instance, Manager cannot prove that persisted feature
    // switches/configuration belong to the daemon it has just discovered.
    // Treat first adoption as the same hard boundary as an observed id change;
    // otherwise stale settings can be replayed by the next unrelated toggle.
    return previous == null || previous != instanceId;
  }

  Future<void> _rememberInstance(String? instanceId) async {
    if (instanceId == null || instanceId.isEmpty) return;
    _lastInstanceId = instanceId;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_instancePreference, instanceId);
  }

  Future<bool> _resetAfterCoreRestart() async {
    final injected = restartCleanup;
    if (injected != null) return injected();
    KeyboardService.instance.resetAfterCoreRestart();
    for (final cleanup in <Future<void> Function()>[
      NcmService.instance.resetAfterCoreRestart,
      UvcService.instance.resetAfterCoreRestart,
      SerialService.instance.resetAfterCoreRestart,
    ]) {
      try {
        await cleanup();
      } catch (_) {
        // Continue resetting the remaining independently-owned runtimes.
      }
    }
    try {
      await _session.resetAfterCoreRestart();
      return true;
    } catch (_) {
      // The reset snapshot remains authoritative even when Core is racing
      // another restart; the next foreground poll will retry reconciliation.
      return false;
    }
  }

  void _publish(UsbRuntimeSnapshot value) {
    final previous = _current;
    if (!value.coreRestarted &&
        previous != null &&
        previous.coreRestarted == value.coreRestarted &&
        previous.connected == value.connected &&
        previous.core.instanceId == value.core.instanceId &&
        previous.core.active == value.core.active &&
        listEquals(previous.core.storageLuns, value.core.storageLuns) &&
        previous.core.keyboard == value.core.keyboard &&
        previous.core.serial == value.core.serial &&
        previous.core.uvc == value.core.uvc &&
        previous.network.enabled == value.network.enabled &&
        previous.network.ifname == value.network.ifname &&
        previous.network.deviceMac == value.network.deviceMac &&
        previous.network.hostMac == value.network.hostMac) {
      return;
    }
    _current = value;
    _snapshots.add(value);
  }
}
