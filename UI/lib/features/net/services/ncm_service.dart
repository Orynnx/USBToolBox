import '../../../core/usb/application/ports/runtime_ports.dart';
import '../../../core/usb/application/ports/manager_runtime_ports.dart';
import '../../../core/usb/domain/usb_system_state.dart';
import '../../../core/usb/infrastructure/runtime/ncm_script_installer.dart';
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

/// Owns only the IP layer placed on top of Core's CDC-NCM Function. The
/// orchestration-facing methods below never mutate USB composition; legacy
/// enable/disable remain only as an upgrade facade.
class NcmService implements NcmRuntimeDriver {
  NcmService({
    required ShellPort shell,
    required CorePort core,
    NcmScriptInstaller? scriptInstaller,
  }) : _root = shell,
       _client = core,
       _scriptInstaller = scriptInstaller ?? NcmScriptInstaller(shell);

  static const _runtimeDir = NcmScriptInstaller.runtimeDirectory;
  static const _statePath = '$_runtimeDir/state';
  static const _runtimeScript = NcmScriptInstaller.runtimeScript;

  final ShellPort _root;
  final CorePort _client;
  final NcmScriptInstaller _scriptInstaller;

  Future<void> resetAfterCoreRestart() async {
    // The ConfigFS Function disappears with Core, but DHCP/NAT helpers are
    // Manager-owned and otherwise survive as orphaned processes/rules.
    final script = shellQuote(_runtimeScript);
    final state = shellQuote(_statePath);
    await _root.runRootCommand(
      'if [ -x $script ]; then $script stop; else rm -f $state; fi',
    );
    _scriptInstaller.invalidate();
  }

  Future<String?> activeClashTunnel({DateTime? deadline}) async {
    final output = await _root
        .runRootCommand(
          "ip -o link show | awk '\$2 ~ /^tun[0-9]+:|^tun[0-9]+@/ && \$0 ~ /UP/ {sub(/[:@].*/, \"\", \$2); print \$2; exit}'",
          timeout: boundedTimeout(const Duration(seconds: 10), deadline),
        )
        .timeout(boundedTimeout(const Duration(seconds: 12), deadline));
    final ifname = output.trim();
    return ifname.isEmpty ? null : ifname;
  }

  Future<NcmServiceStatus> status({DateTime? deadline}) async {
    final net = (await _client.getStatusV2().timeout(
          boundedTimeout(const Duration(seconds: 10), deadline),
        )).network;
    if (net == null || !net.enabled) return const NcmServiceStatus.disabled();
    final runtime = await _readRuntimeState(deadline: deadline);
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

  /// Starts Manager-owned IP/DHCP/NAT helpers for the ifname Core actually
  /// observed. No ConfigFS path, template name, or Core apply appears here.
  /// [deadline] 来自事务，约束本方法发出的每一个 root 调用与等待循环。
  Future<NcmServiceStatus> attachCoreNetwork({
    required String ifname,
    required String deviceMac,
    required String hostMac,
    required NcmEgressMode mode,
    required NcmIpConfiguration addresses,
    required String owner,
    required String sessionToken,
    required DateTime deadline,
  }) async {
    final runtimeInterface = await _resolveInterface(
      ifname,
      deviceMac,
      deadline: deadline,
    );
    if (runtimeInterface == null) {
      throw StateError('ncm_interface_unavailable');
    }
    final clashTunnel = mode == NcmEgressMode.clash
        ? await activeClashTunnel(deadline: deadline)
        : null;
    if (mode == NcmEgressMode.clash && clashTunnel == null) {
      throw StateError('clash_not_running');
    }
    await _waitForNetd(deadline);
    await _startRuntime(
      runtimeInterface,
      mode,
      addresses: addresses,
      hostMac: hostMac,
      clashTunnel: clashTunnel,
      owner: owner,
      sessionToken: sessionToken,
      deadline: deadline,
    );
    return status(deadline: deadline);
  }

  /// Stops only helpers installed by this Manager. USB Function teardown is
  /// always owned by UsbOrchestrator's Core transaction.
  Future<void> detachCoreNetwork({required DateTime deadline}) =>
      _stopRuntime(deadline);

  @override
  Future<void> start({
    required String ifname,
    required String deviceMac,
    required String hostMac,
    required String phoneIp,
    required String computerIp,
    required bool dhcpEnabled,
    required bool useClash,
    required String owner,
    required String sessionToken,
    required DateTime deadline,
  }) async {
    await attachCoreNetwork(
      ifname: ifname,
      deviceMac: deviceMac,
      hostMac: hostMac,
      mode: useClash ? NcmEgressMode.clash : NcmEgressMode.direct,
      addresses: NcmIpConfiguration(
        phoneIp: phoneIp,
        computerIp: computerIp,
        dhcpEnabled: dhcpEnabled,
      ),
      owner: owner,
      sessionToken: sessionToken,
      deadline: deadline,
    );
  }

  @override
  Future<void> stop({required DateTime deadline}) =>
      detachCoreNetwork(deadline: deadline);

  @override
  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot) async {
    final runtime = await status();
    return RuntimeStatus(
      phase: runtime.enabled ? RuntimePhase.ready : RuntimePhase.stopped,
      lastError: runtime.error,
    );
  }

  Future<Map<String, String>> _readRuntimeState({DateTime? deadline}) async {
    final raw = await _root
        .runRootCommand(
          'if [ -r ${shellQuote(_statePath)} ]; then cat ${shellQuote(_statePath)}; fi',
          timeout: boundedTimeout(const Duration(seconds: 10), deadline),
        )
        .timeout(boundedTimeout(const Duration(seconds: 12), deadline));
    final values = <String, String>{};
    for (final line in raw.split('\n')) {
      final divider = line.indexOf('=');
      if (divider <= 0) continue;
      values[line.substring(0, divider)] = line.substring(divider + 1);
    }
    return values;
  }

  Future<void> _waitForNetd(DateTime deadline) async {
    String? previous;
    var stableSamples = 0;
    for (var attempt = 0; attempt < 8; attempt++) {
      ensureDeadline(deadline);
      final rules = await _root
          .runRootCommand(
            '(iptables -S 2>/dev/null || iptables-legacy -S 2>/dev/null || true)',
            timeout: boundedTimeout(const Duration(seconds: 10), deadline),
          )
          .timeout(boundedTimeout(const Duration(seconds: 12), deadline));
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
    required DateTime deadline,
    String owner = 'legacy-manager',
    String sessionToken = 'legacy',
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
      ensureDeadline(deadline);
      final routes = await _root
          .runRootCommand(
            'ip -4 route show',
            timeout: boundedTimeout(const Duration(seconds: 10), deadline),
          )
          .timeout(boundedTimeout(const Duration(seconds: 12), deadline));
      if (!_hasForeignSubnetRoute(routes, subnet, ifname)) break;
      if (attempt == 4) throw StateError('ncm_subnet_conflict');
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final phoneIp = selected.phoneIp;
    final computerIp = selected.computerIp;
    final qIf = shellQuote(ifname);
    final qPhoneIp = shellQuote(phoneIp);
    final qComputerIp = shellQuote(computerIp);
    final qHostMac = shellQuote(hostMac);
    final qDhcp = selected.dhcpEnabled ? 'true' : 'false';
    final qMode = shellQuote(mode == NcmEgressMode.clash ? 'clash' : 'direct');
    final qTunnel = shellQuote(clashTunnel ?? '');
    final qOwner = shellQuote(owner);
    final qSessionToken = shellQuote(sessionToken);
    final qScript = shellQuote(_runtimeScript);
    await _scriptInstaller.ensureInstalled().timeout(
          boundedTimeout(const Duration(seconds: 15), deadline),
        );
    await _root
        .runRootCommand(
          '$qScript start --ifname $qIf --phone-ip $qPhoneIp '
          '--computer-ip $qComputerIp --host-mac $qHostMac --dhcp $qDhcp '
          '--mode $qMode --tunnel $qTunnel --owner $qOwner --session-token $qSessionToken',
          timeout: boundedTimeout(const Duration(seconds: 30), deadline),
        )
        .timeout(boundedTimeout(const Duration(seconds: 33), deadline));
  }

  Future<void> _stopRuntime(DateTime deadline) async {
    await _scriptInstaller.ensureInstalled().timeout(
          boundedTimeout(const Duration(seconds: 15), deadline),
        );
    await _root
        .runRootCommand(
          '${shellQuote(_runtimeScript)} stop',
          timeout: boundedTimeout(const Duration(seconds: 15), deadline),
        )
        .timeout(boundedTimeout(const Duration(seconds: 18), deadline));
  }

  Future<String?> _resolveInterface(
    String reported,
    String deviceMac, {
    required DateTime deadline,
  }) async {
    final qReported = shellQuote(reported);
    final qDeviceMac = shellQuote(deviceMac.toLowerCase());
    final output = await _root
        .runRootCommand(
          '''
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
''',
          timeout: boundedTimeout(const Duration(seconds: 10), deadline),
        )
        .timeout(boundedTimeout(const Duration(seconds: 12), deadline));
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
