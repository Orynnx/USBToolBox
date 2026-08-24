import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/usb/usb_runtime_coordinator.dart';
import '../../l10n/app_localizations.dart';
import '../home/device_page.dart';
import 'models/ncm_configuration.dart';
import 'services/ncm_service.dart';
import 'widgets/net_components.dart';

/// NCM USB Ethernet and its privileged DHCP/tunnel lifecycle.
class NetScreen extends StatefulWidget {
  const NetScreen({super.key, this.service});

  final NcmService? service;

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
  StreamSubscription<UsbRuntimeSnapshot>? _runtimeSubscription;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? NcmService.instance;
    if (widget.service == null) {
      _runtimeSubscription = UsbRuntimeCoordinator.shared.snapshots.listen(
        _applyRuntimeSnapshot,
      );
    }
    _load();
  }

  @override
  void dispose() {
    _runtimeSubscription?.cancel();
    super.dispose();
  }

  void _applyRuntimeSnapshot(UsbRuntimeSnapshot snapshot) {
    if (!mounted) return;
    if (!snapshot.connected || !snapshot.network.enabled) {
      if (_status.enabled || snapshot.coreRestarted) {
        setState(() => _status = const NcmServiceStatus.disabled());
      }
      return;
    }
    if (!_status.enabled && !_loading && !_operating) {
      unawaited(_refreshRuntimeStatus());
    }
  }

  Future<void> _refreshRuntimeStatus() async {
    try {
      final status = await _service.status();
      if (mounted) setState(() => _status = status);
    } catch (_) {}
  }

  Future<void> _load() async {
    developer.log('Loading NCM page state', name: 'HyperUSB.NCM');
    try {
      final preferences = await SharedPreferences.getInstance();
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
        _phoneIp =
            status.phoneIp ?? preferences.getString('ncm.phone_ip') ?? _phoneIp;
        _computerIp =
            status.computerIp ??
            preferences.getString('ncm.computer_ip') ??
            _computerIp;
        _dhcpEnabled =
            status.dhcpEnabled ??
            preferences.getBool('ncm.dhcp_enabled') ??
            _dhcpEnabled;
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
      if (enabled) {
        final status = await _service.enable(
          deviceMac: normalizeMac(_androidMac),
          hostMac: normalizeMac(_usbMac),
          mode: _useClash ? NcmEgressMode.clash : NcmEgressMode.direct,
          addresses: NcmIpConfiguration(
            phoneIp: _phoneIp,
            computerIp: _computerIp,
            dhcpEnabled: _dhcpEnabled,
          ),
        );
        if (mounted) setState(() => _status = status);
        developer.log('NCM enable completed', name: 'HyperUSB.NCM');
      } else {
        await _service.disable();
        if (mounted) {
          setState(() => _status = const NcmServiceStatus.disabled());
        }
        developer.log('NCM disable completed', name: 'HyperUSB.NCM');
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
    _persistIpSettings();
  }

  Future<void> _persistIpSettings() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('ncm.phone_ip', _phoneIp);
    await preferences.setString('ncm.computer_ip', _computerIp);
    await preferences.setBool('ncm.dhcp_enabled', _dhcpEnabled);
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
