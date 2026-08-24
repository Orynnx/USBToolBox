import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';

import '../../core/usb/application/usb_orchestrator.dart';
import '../../core/usb/domain/usb_feature_config.dart' as usb_domain;
import '../../core/usb/domain/usb_intent.dart';
import '../../core/usb/domain/usb_system_state.dart';
import '../../l10n/app_localizations.dart';
import '../home/device_page.dart';
import 'services/ncm_service.dart';
import 'widgets/net_components.dart';

/// NCM USB Ethernet and its privileged DHCP/tunnel lifecycle.
class NetScreen extends StatefulWidget {
  const NetScreen({super.key, this.service, this.usb});

  final NcmService? service;
  final UsbOrchestrator? usb;

  @override
  State<NetScreen> createState() => _NetScreenState();
}

class _NetScreenState extends State<NetScreen> {
  late final NcmService _service;
  NcmServiceStatus _status = const NcmServiceStatus.disabled();
  String _androidMac = '02:42:AC:11:00:02';
  String _usbMac = '02:42:AC:11:00:03';
  String _phoneIp = '192.168.42.129';
  String _computerIp = '192.168.42.2';
  bool _dhcpEnabled = true;
  bool _useClash = false;
  bool _clashAvailable = false;
  bool _loading = true;
  bool _operating = false;
  String? _error;
  StreamSubscription<UsbSystemState>? _usbSubscription;

  @override
  void initState() {
    super.initState();
    _service =
        widget.service ?? (throw StateError('NCM runtime is not configured'));
    final usb = widget.usb;
    if (usb != null) {
      _applyUsbState(usb.current);
      _usbSubscription = usb.states.listen(_applyUsbState);
    }
    _load();
  }

  @override
  void dispose() {
    _usbSubscription?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    developer.log('Loading NCM page state', name: 'HyperUSB.NCM');
    final usb = widget.usb;
    if (usb != null) {
      try {
        final clash = await _service.activeClashTunnel();
        if (!mounted) return;
        setState(() {
          _clashAvailable = clash != null;
          _loading = false;
        });
        _applyUsbState(usb.current);
      } catch (error) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = error.toString();
          });
        }
      }
      return;
    }
    try {
      final values = await Future.wait<Object?>([
        _service.status(),
        _service.activeClashTunnel(),
      ]);
      final status = values[0] as NcmServiceStatus;
      if (!mounted) return;
      setState(() {
        _status = status;
        _clashAvailable = values[1] is String;
        _useClash =
            status.mode == NcmEgressMode.clash ||
            (!status.enabled && _clashAvailable);
        _androidMac = status.deviceMac?.toUpperCase() ?? _androidMac;
        _usbMac = status.hostMac?.toUpperCase() ?? _usbMac;
        _phoneIp = status.phoneIp ?? _phoneIp;
        _computerIp = status.computerIp ?? _computerIp;
        _dhcpEnabled = status.dhcpEnabled ?? _dhcpEnabled;
        _error = status.error;
      });
      developer.log(
        'NCM page ready: enabled=${status.enabled}, clashAvailable=$_clashAvailable',
        name: 'HyperUSB.NCM',
      );
    } catch (error) {
      developer.log('NCM page load failed', name: 'HyperUSB.NCM', error: error);
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggle(bool enabled) async {
    developer.log(
      'NCM master switch requested: enabled=$enabled, operating=$_operating',
      name: 'HyperUSB.NCM',
    );
    if (_operating) return;
    setState(() {
      _operating = true;
      _error = null;
    });
    try {
      final usb = widget.usb;
      if (usb != null) {
        await _toggleThroughOrchestrator(usb, enabled);
      } else {
        throw StateError('USB control plane is not configured');
      }
    } catch (error) {
      developer.log(
        'NCM master switch failed',
        name: 'HyperUSB.NCM',
        error: error,
      );
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _operating = false);
    }
  }

  Future<void> _toggleThroughOrchestrator(
    UsbOrchestrator usb,
    bool enabled,
  ) async {
    if (!enabled) {
      await usb.dispatch(const SetNcmEnabled(false));
      if (mounted) setState(() => _status = const NcmServiceStatus.disabled());
      return;
    }
    final config = usb_domain.NcmDesiredConfig(
      enabled: true,
      deviceMac: normalizeMac(_androidMac),
      hostMac: normalizeMac(_usbMac),
      phoneIp: _phoneIp,
      computerIp: _computerIp,
      dhcpEnabled: _dhcpEnabled,
      egressMode: _useClash
          ? usb_domain.NcmEgressMode.clash
          : usb_domain.NcmEgressMode.direct,
    );
    await usb.dispatch(UpdateNcmConfig(config));
  }

  void _applyUsbState(UsbSystemState state) {
    if (!mounted || _operating) return;
    final desired = state.desired.ncm;
    final ifname = state.applied?.endpoints.ncmIfname;
    final ready = state.runtimes.ncm.phase == RuntimePhase.ready;
    setState(() {
      _status = desired.enabled && ready
          ? NcmServiceStatus(
              enabled: true,
              ifname: ifname,
              deviceMac: desired.deviceMac,
              hostMac: desired.hostMac,
              phoneIp: desired.phoneIp,
              computerIp: desired.computerIp,
              dhcpEnabled: desired.dhcpEnabled,
              mode: desired.egressMode == usb_domain.NcmEgressMode.clash
                  ? NcmEgressMode.clash
                  : NcmEgressMode.direct,
              error: state.runtimes.ncm.lastError,
            )
          : const NcmServiceStatus.disabled();
      _androidMac = desired.deviceMac?.toUpperCase() ?? _androidMac;
      _usbMac = desired.hostMac?.toUpperCase() ?? _usbMac;
      _phoneIp = desired.phoneIp;
      _computerIp = desired.computerIp;
      _dhcpEnabled = desired.dhcpEnabled;
      _useClash = desired.egressMode == usb_domain.NcmEgressMode.clash;
      _error = state.runtimes.ncm.lastError;
    });
  }

  void _refreshAndroidMac() {
    if (_status.enabled || _operating) return;
    setState(() => _androidMac = generateRandomMac());
  }

  void _refreshUsbMac() {
    if (_status.enabled || _operating) return;
    setState(() => _usbMac = generateRandomMac());
  }

  void _openEditMacDialog({required bool isAndroid}) {
    if (_status.enabled || _operating) return;
    final l10n = context.l10n;
    MacEditDialog.show(
      context,
      title: isAndroid
          ? '${l10n.text('editMacTitle')} (${l10n.text('androidMacAddress')})'
          : '${l10n.text('editMacTitle')} (${l10n.text('usbMacAddress')})',
      initialValue: isAndroid ? _androidMac : _usbMac,
      onSave: (value) => setState(() {
        if (isAndroid) {
          _androidMac = value;
        } else {
          _usbMac = value;
        }
      }),
    );
  }

  void _openEditIpDialog({
    required String title,
    required String value,
    required ValueChanged<String> onSave,
  }) {
    if (_status.enabled || _operating || _loading) return;
    IpEditDialog.show(
      context,
      targetDescription: title,
      initialValue: value,
      onSave: onSave,
    );
  }

  void _updateIpSettings({
    String? phoneIp,
    String? computerIp,
    bool? dhcpEnabled,
  }) {
    setState(() {
      _phoneIp = phoneIp ?? _phoneIp;
      _computerIp = computerIp ?? _computerIp;
      _dhcpEnabled = dhcpEnabled ?? _dhcpEnabled;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final switchLocked = _operating || _loading;
    final settingsLocked = _status.enabled || switchLocked;
    return DeviceScaffold(
      title: l10n.text('virtualNetwork'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NetMasterCard(
            enabled: _status.enabled,
            onChanged: switchLocked ? null : _toggle,
          ),
          const SizedBox(height: 14),
          DeviceSection(l10n.text('networkSettings')),
          NetMacSettingsCard(
            androidMac: _androidMac,
            usbMac: _usbMac,
            onEditAndroidMac: () => _openEditMacDialog(isAndroid: true),
            onEditUsbMac: () => _openEditMacDialog(isAndroid: false),
            onRefreshAndroidMac: _refreshAndroidMac,
            onRefreshUsbMac: _refreshUsbMac,
          ),
          const SizedBox(height: 14),
          DeviceSection(l10n.text('ipAddressSettings')),
          NetIpSettingsCard(
            phoneIp: _phoneIp,
            computerIp: _computerIp,
            dhcpEnabled: _dhcpEnabled,
            enabled: !settingsLocked,
            onToggleDhcp: (value) => _updateIpSettings(dhcpEnabled: value),
            onEditPhoneIp: () => _openEditIpDialog(
              title: l10n.text('phoneIpAddress'),
              value: _phoneIp,
              onSave: (value) => _updateIpSettings(phoneIp: value),
            ),
            onEditComputerIp: () => _openEditIpDialog(
              title: l10n.text('computerIpAddress'),
              value: _computerIp,
              onSave: (value) => _updateIpSettings(computerIp: value),
            ),
          ),
          const SizedBox(height: 14),
          NetClashCard(
            enabled: _useClash,
            available: _clashAvailable,
            locked: settingsLocked,
            onChanged: (value) => setState(() => _useClash = value),
          ),
          if (_status.enabled) ...[
            const SizedBox(height: 14),
            NetRuntimeStatusCard(
              ifname: _status.ifname,
              subnet: _status.subnet,
              phoneIp: _status.phoneIp,
              computerIp: _status.computerIp,
              dhcpEnabled: _status.dhcpEnabled ?? false,
              egress: _status.egress,
              clash: _status.mode == NcmEgressMode.clash,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 14),
            DeviceCard(
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
