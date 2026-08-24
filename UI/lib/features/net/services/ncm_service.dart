import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/daemon/core_client.dart';
import '../../../core/daemon/core_deployment_service.dart';
import '../../../core/daemon/root_shell_service.dart';
import '../../../core/usb/usb_session_service.dart';
import '../../disk/services/disk_storage_service.dart';
import '../models/ncm_configuration.dart';

enum NcmEgressMode { direct, clash }

class NcmServiceStatus {
  const NcmServiceStatus({
    required this.enabled,
    this.ifname,
    this.deviceMac,
    this.hostMac,
    this.subnet,
    this.phoneIp,
    this.computerIp,
    this.dhcpEnabled,
    this.egress,
    this.mode,
    this.error,
  });

  const NcmServiceStatus.disabled() : this(enabled: false);

  final bool enabled;
  final String? ifname;
  final String? deviceMac;
  final String? hostMac;
  final String? subnet;
  final String? phoneIp;
  final String? computerIp;
  final bool? dhcpEnabled;
  final String? egress;
  final NcmEgressMode? mode;
  final String? error;
}

/// Owns only the IP layer placed on top of Core's CDC-NCM Function.  The
/// Function itself remains configured by [UsbSessionService] and Core.
class NcmService {
  NcmService({
    RootShellService? root,
    CoreDeploymentService? deployment,
    CoreClient? client,
    UsbSessionService? session,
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
    _session =
        session ??
        (identical(_root, RootShellService.shared) &&
                identical(_deployment, CoreDeploymentService.shared) &&
                identical(_client, CoreClient.shared)
            ? UsbSessionService.instance
            : UsbSessionService(_root, _deployment, _client));
  }

  static final instance = NcmService();

  static const _runtimeDir = '/data/adb/usb_sub/ncm';
  static const _statePath = '$_runtimeDir/state';
  static const _runtimeScript = '$_runtimeDir/ncm_runtime.sh';

  final RootShellService _root;
  late final CoreDeploymentService _deployment;
  late final CoreClient _client;
  late final UsbSessionService _session;
  final DiskStorageService _disks;
  bool _runtimeScriptVerified = false;

  Future<void> resetAfterCoreRestart() async {
    // The ConfigFS Function disappears with Core, but DHCP/NAT helpers are
    // Manager-owned and otherwise survive as orphaned processes/rules.
    final script = RootShellService.shellQuote(_runtimeScript);
    final state = RootShellService.shellQuote(_statePath);
    await _root.runRootCommand(
      'if [ -x $script ]; then $script stop; else rm -f $state; fi',
    );
    _runtimeScriptVerified = false;
  }

  Future<String?> activeClashTunnel() async {
    final output = await _root.runRootCommand(
      "ip -o link show | awk '\$2 ~ /^tun[0-9]+:|^tun[0-9]+@/ && \$0 ~ /UP/ {sub(/[:@].*/, \"\", \$2); print \$2; exit}'",
    );
    final ifname = output.trim();
    return ifname.isEmpty ? null : ifname;
  }

  Future<NcmServiceStatus> status() async {
    final net = await _client.getNetworkStatus();
    if (!net.enabled) return const NcmServiceStatus.disabled();
    final runtime = await _readRuntimeState();
    return NcmServiceStatus(
      enabled: true,
      ifname: runtime['ifname'] ?? net.ifname,
      deviceMac: net.deviceMac,
      hostMac: net.hostMac,
      subnet: runtime['subnet'],
      phoneIp: runtime['phone_ip'],
      computerIp: runtime['computer_ip'],
      dhcpEnabled: runtime.containsKey('dhcp')
          ? runtime['dhcp'] == 'true'
          : null,
      egress: runtime['egress'],
      mode: runtime['mode'] == 'clash' || runtime['mode'] == 'flclash'
          ? NcmEgressMode.clash
          : runtime.isEmpty
          ? null
          : NcmEgressMode.direct,
      error: runtime['error'],
    );
  }

  Future<NcmServiceStatus> enable({
    required String deviceMac,
    required String hostMac,
    required NcmEgressMode mode,
    NcmIpConfiguration? addresses,
  }) async {
    final clashTunnel = mode == NcmEgressMode.clash
        ? await activeClashTunnel()
        : null;
    if (mode == NcmEgressMode.clash && clashTunnel == null) {
      throw StateError('clash_not_running');
    }
    try {
      await _session.apply(
        await _disks.load(),
        ncm: NcmConfiguration(deviceMac: deviceMac, hostMac: hostMac),
      );
      var net = await _client.getNetworkStatus();
      var runtimeInterface = net.enabled && net.ifname != null
          ? await _resolveInterface(net.ifname!, net.deviceMac ?? deviceMac)
          : null;
      if (net.enabled && net.ifname != null && runtimeInterface == null) {
        // A stale daemon session can retain an interface name after the kernel
        // removed that netdev. Force one safe Core re-enumeration before the
        // privileged network layer touches it.
        await _session.apply(await _disks.load(), ncmEnabled: false);
        await _session.apply(
          await _disks.load(),
          ncm: NcmConfiguration(deviceMac: deviceMac, hostMac: hostMac),
        );
        net = await _client.getNetworkStatus();
        runtimeInterface = net.enabled && net.ifname != null
            ? await _resolveInterface(net.ifname!, net.deviceMac ?? deviceMac)
            : null;
      }
      if (!net.enabled || runtimeInterface == null) {
        throw StateError('ncm_interface_unavailable');
      }
      // Android's Tethering service may update legacy iptables shortly after
      // USB re-enumeration. Wait only until its existing table can be read,
      // rather than imposing a fixed 1.2s delay on every successful enable.
      await _waitForNetd();
      await _startRuntime(
        runtimeInterface,
        mode,
        addresses: addresses,
        hostMac: hostMac,
        clashTunnel: clashTunnel,
      );
      return status();
    } catch (_) {
      try {
        await _stopRuntime();
      } finally {
        await _session.apply(await _disks.load(), ncmEnabled: false);
      }
      rethrow;
    }
  }

  Future<void> disable() async {
    Object? runtimeFailure;
    try {
      await _stopRuntime();
    } catch (error) {
      runtimeFailure = error;
    }
    await _session.apply(await _disks.load(), ncmEnabled: false);
    if (runtimeFailure != null) {
      Error.throwWithStackTrace(runtimeFailure, StackTrace.current);
    }
  }

  Future<Map<String, String>> _readRuntimeState() async {
    final raw = await _root.runRootCommand(
      'if [ -r ${RootShellService.shellQuote(_statePath)} ]; then cat ${RootShellService.shellQuote(_statePath)}; fi',
    );
    final values = <String, String>{};
    for (final line in raw.split('\n')) {
      final divider = line.indexOf('=');
      if (divider <= 0) continue;
      values[line.substring(0, divider)] = line.substring(divider + 1);
    }
    return values;
  }

  Future<void> _ensureRuntimeScript() async {
    if (_runtimeScriptVerified) return;
    final bytes = (await rootBundle.load(
      'assets/ncm/ncm_runtime.sh',
    )).buffer.asUint8List();
    if (bytes.isEmpty) {
      throw RootShellException(
        'ncm_runtime_asset_missing',
        'The bundled NCM runtime script is empty.',
      );
    }
    final support = await getApplicationSupportDirectory();
    final staged = File('${support.path}/ncm-runtime-stage.sh');
    await staged.writeAsBytes(bytes, flush: true);
    final qRuntime = RootShellService.shellQuote(_runtimeDir);
    final qScript = RootShellService.shellQuote(_runtimeScript);
    final qStage = RootShellService.shellQuote(staged.path);
    await _root.runRootCommand(
      'mkdir -p $qRuntime && chmod 700 $qRuntime && '
      'if [ -f $qScript ] && cmp -s $qStage $qScript; then '
      'chmod 700 $qScript; else cp $qStage $qScript.new && '
      'chown 0:0 $qScript.new && chmod 700 $qScript.new && '
      'mv -f $qScript.new $qScript; fi',
    );
    _runtimeScriptVerified = true;
  }

  Future<void> _waitForNetd() async {
    String? previous;
    var stableSamples = 0;
    for (var attempt = 0; attempt < 8; attempt++) {
      final rules = await _root.runRootCommand(
        '(iptables -S 2>/dev/null || iptables-legacy -S 2>/dev/null || true)',
      );
      if (rules == previous) {
        stableSamples++;
        if (stableSamples >= 2) return;
      } else {
        previous = rules;
        stableSamples = 0;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  Future<void> _startRuntime(
    String ifname,
    NcmEgressMode mode, {
    NcmIpConfiguration? addresses,
    required String hostMac,
    String? clashTunnel,
  }) async {
    final selected = addresses ?? await _defaultAddresses();
    final subnet = _subnetOf(selected.phoneIp);
    _validateAddresses(selected, subnet);
    // Recreating a ConfigFS network Function unregisters the old netdev
    // asynchronously on some vendor kernels. Its kernel route can remain for
    // a short time even though the old interface is already gone. Recheck for
    // up to two seconds so that transient teardown is not reported as a real
    // subnet conflict.
    for (var attempt = 0; attempt < 5; attempt++) {
      final routes = await _root.runRootCommand('ip -4 route show');
      if (!_hasForeignSubnetRoute(routes, subnet, ifname)) break;
      if (attempt == 4) throw StateError('ncm_subnet_conflict');
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final phoneIp = selected.phoneIp;
    final computerIp = selected.computerIp;
    final qIf = RootShellService.shellQuote(ifname);
    final qPhoneIp = RootShellService.shellQuote(phoneIp);
    final qComputerIp = RootShellService.shellQuote(computerIp);
    final qHostMac = RootShellService.shellQuote(hostMac);
    final qDhcp = selected.dhcpEnabled ? 'true' : 'false';
    final qMode = RootShellService.shellQuote(
      mode == NcmEgressMode.clash ? 'clash' : 'direct',
    );
    final qTunnel = RootShellService.shellQuote(clashTunnel ?? '');
    final qScript = RootShellService.shellQuote(_runtimeScript);
    await _ensureRuntimeScript();
    await _root.runRootCommand(
      '$qScript start --ifname $qIf --phone-ip $qPhoneIp '
      '--computer-ip $qComputerIp --host-mac $qHostMac --dhcp $qDhcp '
      '--mode $qMode --tunnel $qTunnel',
      timeout: const Duration(seconds: 30),
    );
  }

  Future<void> _stopRuntime() async {
    await _ensureRuntimeScript();
    await _root.runRootCommand(
      '${RootShellService.shellQuote(_runtimeScript)} stop',
    );
  }

  Future<String?> _resolveInterface(String reported, String deviceMac) async {
    final qReported = RootShellService.shellQuote(reported);
    final qDeviceMac = RootShellService.shellQuote(deviceMac.toLowerCase());
    final output = await _root.runRootCommand('''
if ip link show dev $qReported >/dev/null 2>&1; then
  printf %s $qReported
else
  for net_path in /sys/class/net/*; do
    [ -r "\$net_path/address" ] || continue
    address=\$(tr 'A-F' 'a-f' < "\$net_path/address")
    if [ "\$address" = $qDeviceMac ]; then
      basename "\$net_path"
      break
    fi
  done
fi
''');
    final ifname = output.trim();
    return ifname.isEmpty ? null : ifname;
  }

  bool _hasForeignSubnetRoute(String routes, String subnet, String ifname) {
    for (final rawLine in routes.split('\n')) {
      final line = rawLine.trim();
      if (!line.startsWith('$subnet/24 ')) continue;
      final fields = line.split(RegExp(r'\s+'));
      final deviceIndex = fields.indexOf('dev');
      if (deviceIndex < 0 ||
          deviceIndex + 1 >= fields.length ||
          fields[deviceIndex + 1] != ifname) {
        return true;
      }
    }
    return false;
  }

  Future<NcmIpConfiguration> _defaultAddresses() async {
    const candidates = ['192.168.42', '192.168.43', '172.31.253', '172.31.252'];
    final routes = await _root.runRootCommand('ip -4 route show');
    for (final candidate in candidates) {
      if (!routes.contains('$candidate.0/24')) {
        return NcmIpConfiguration(
          phoneIp: '$candidate.129',
          computerIp: '$candidate.2',
          dhcpEnabled: true,
        );
      }
    }
    throw StateError('no_private_subnet_available');
  }

  void _validateAddresses(NcmIpConfiguration value, String subnet) {
    for (final address in [value.phoneIp, value.computerIp]) {
      if (_subnetOf(address) != subnet) {
        throw StateError('ncm_address_subnet_mismatch');
      }
    }
    final phone = _lastOctet(value.phoneIp);
    final computer = _lastOctet(value.computerIp);
    if (phone == 0 ||
        phone == 255 ||
        computer == 0 ||
        computer == 255 ||
        phone == computer) {
      throw StateError('ncm_address_range_invalid');
    }
  }

  String _subnetOf(String address) {
    final parts = address.split('.');
    if (parts.length != 4 ||
        parts.any(
          (part) =>
              int.tryParse(part) == null ||
              int.parse(part) < 0 ||
              int.parse(part) > 255,
        )) {
      throw StateError('ncm_address_invalid');
    }
    return '${parts[0]}.${parts[1]}.${parts[2]}.0';
  }

  int _lastOctet(String address) => int.parse(address.split('.').last);
}
