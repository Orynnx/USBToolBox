import 'dart:async';
import 'package:flutter/material.dart';

import '../../core/usb/application/usb_orchestrator.dart';
import '../../core/usb/domain/usb_intent.dart';
import '../../core/usb/domain/usb_feature_config.dart' as usb_domain;
import '../../core/usb/domain/usb_system_state.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../home/device_page.dart';
import 'models/serial_message.dart';
import 'models/serial_mode.dart';
import 'services/serial_service.dart';
import 'widgets/serial_mode_selector.dart';
import 'widgets/serial_terminal.dart';

class SerialScreen extends StatefulWidget {
  const SerialScreen({super.key, this.service, this.usb});

  final SerialService? service;
  final UsbOrchestrator? usb;

  @override
  State<SerialScreen> createState() => _SerialScreenState();
}

class _SerialScreenState extends State<SerialScreen> {
  late final SerialService _service;
  late SerialServiceStatus _status;
  late List<SerialMessage> _messages;
  late final StreamSubscription<SerialServiceStatus> _statusSubscription;
  late final StreamSubscription<List<SerialMessage>> _messageSubscription;
  StreamSubscription<UsbSystemState>? _usbSubscription;
  bool _processing = false;
  @override
  void initState() {
    super.initState();
    _service =
        widget.service ??
        (throw StateError('Serial runtime is not configured'));
    _status = _service.currentStatus;
    _messages = _service.currentMessages;
    _statusSubscription = _service.status.listen((status) {
      if (mounted) setState(() => _status = status);
    });
    _messageSubscription = _service.messages.listen((messages) {
      if (mounted) setState(() => _messages = messages);
    });
    final usb = widget.usb;
    if (usb != null) {
      _applyUsbState(usb.current);
      _usbSubscription = usb.states.listen(_applyUsbState);
    } else {
      _service.initialize().catchError((_) {
        // A mode transition reports its own actionable error. Startup remains
        // non-blocking so an inactive CDC function can still be enabled by User.
      });
    }
  }

  @override
  void dispose() {
    _statusSubscription.cancel();
    _messageSubscription.cancel();
    _usbSubscription?.cancel();
    super.dispose();
  }

  Future<void> _setMode(SerialMode mode) async {
    if (_processing) return;
    setState(() => _processing = true);
    try {
      final usb = widget.usb;
      if (usb == null) {
        throw StateError('USB control plane is not configured');
      } else {
        await usb.dispatch(
          SetSerialMode(usb_domain.SerialMode.values.byName(mode.name)),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${context.l10n.text('serialSwitchFailed')}: $error'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  void _applyUsbState(UsbSystemState state) {
    if (!state.desired.serial.enabled) {
      _service.markCoreUnavailable();
    }
  }

  Future<void> _send(String text) async {
    try {
      await _service.send(text);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${context.l10n.text('serialSendFailed')}: $error'),
          ),
        );
      }
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * .48;
    return DeviceScaffold(
      title: context.l10n.text('usbSerial'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SerialModeSelector(
            current: _status.mode,
            processing: _processing,
            onChanged: _setMode,
          ),
          const SizedBox(height: 18),
          AnimatedSwitcher(
            duration: appThemeManager.disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 180),
            child: SerialTerminal(
              key: ValueKey(_status.mode),
              messages: _messages,
              inputEnabled: _status.ready && !_processing,
              showShellWarning: _status.mode == SerialMode.shell,
              onSubmit: _send,
              height: height,
            ),
          ),
        ],
      ),
    );
  }
}
