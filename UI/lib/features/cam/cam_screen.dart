import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/usb/usb_runtime_coordinator.dart';
import '../../l10n/app_localizations.dart';
import '../disk/services/document_picker_service.dart';
import '../home/device_page.dart';
import 'services/uvc_service.dart';
import 'widgets/cam_components.dart';

/// UVC 页面：开关只有在 Core Function 与 Producer 都启动后才显示为开启。
class CamScreen extends StatefulWidget {
  const CamScreen({super.key, this.service});

  final UvcService? service;

  @override
  State<CamScreen> createState() => _CamScreenState();
}

class _CamScreenState extends State<CamScreen> {
  late final UvcService _service = widget.service ?? UvcService.instance;
  bool _enabled = false;
  bool _busy = false;
  UvcSource? _selectedSource;
  String? _error;
  int _rotationAngle = 0;
  StreamSubscription<UsbRuntimeSnapshot>? _runtimeSubscription;

  @override
  void initState() {
    super.initState();
    if (widget.service == null) {
      _runtimeSubscription = UsbRuntimeCoordinator.shared.snapshots.listen((
        snapshot,
      ) {
        if (!mounted || (snapshot.connected && !snapshot.coreRestarted)) {
          return;
        }
        setState(() {
          _enabled = false;
          _selectedSource = null;
          _rotationAngle = 0;
        });
      });
    }
    _refresh();
  }

  @override
  void dispose() {
    _runtimeSubscription?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final status = await _service.refresh();
      if (!mounted) return;
      setState(() {
        // 已存在的真实 UVC 会话必须反映为开启且锁定来源。
        _enabled = status.running;
        _selectedSource = status.source;
        _rotationAngle = status.rotation;
      });
    } catch (_) {
      // Widget 测试环境没有 Android MethodChannel，保持默认关闭状态。
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    if (enabled) {
      final source = await _chooseSource();
      if (!mounted || source == null) return;
      if (source == UvcSource.file) {
        await _pickAndStartFile();
      } else {
        await _start(source);
      }
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _service.stop();
      if (!mounted) return;
      setState(() {
        _enabled = false;
        _selectedSource = null;
        _rotationAngle = 0;
      });
    } catch (error) {
      if (mounted) setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<UvcSource?> _chooseSource() => showModalBottomSheet<UvcSource>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(
              context.l10n.text('selectVideoSource'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          for (final item in <(UvcSource, IconData, String)>[
            (UvcSource.back, Icons.camera_rear_outlined, 'back'),
            (UvcSource.front, Icons.camera_front_outlined, 'front'),
            (UvcSource.screen, Icons.screen_share_outlined, 'screen'),
            (UvcSource.file, Icons.video_file_outlined, 'videoFile'),
          ])
            ListTile(
              leading: Icon(item.$2),
              title: Text(context.l10n.text(item.$3)),
              onTap: () => Navigator.pop(context, item.$1),
            ),
        ],
      ),
    ),
  );

  Future<void> _pickAndStartFile() async {
    final file = await DocumentPickerService.pickVideo();
    if (file == null || !mounted) return;
    if (!file.name.toLowerCase().endsWith('.mp4')) {
      setState(() => _error = context.l10n.text('mp4FileRequired'));
      return;
    }
    await _start(UvcSource.file, videoUri: file.uri);
  }

  Future<void> _start(UvcSource source, {String? videoUri}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _service.start(source, videoUri: videoUri);
      if (mounted) {
        setState(() {
          _enabled = true;
          _selectedSource = source;
          _rotationAngle = 0;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _enabled = false;
          _selectedSource = null;
          _error = _friendlyError(error);
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rotate90() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final status = await _service.setRotation((_rotationAngle + 90) % 360);
      if (mounted) setState(() => _rotationAngle = status.rotation);
    } catch (error) {
      if (mounted) setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _friendlyError(Object error) {
    final value = '$error';
    if (value.contains('camera_permission_denied')) {
      return context.l10n.text('cameraPermissionDenied');
    }
    if (value.contains('screen_capture_permission_denied')) {
      return context.l10n.text('screenPermissionDenied');
    }
    if (value.contains('video_file_required')) {
      return context.l10n.text('videoFileRequired');
    }
    return value;
  }

  @override
  Widget build(BuildContext context) => DeviceScaffold(
    title: context.l10n.text('usbWebcam'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UvcCapabilityCard(
          enabled: _enabled,
          busy: _busy,
          onChanged: _setEnabled,
        ),
        if (_enabled) ...[
          const SizedBox(height: 14),
          CamSourceSelector(
            selectedSource: _selectedSource,
            enabled: !_busy,
            onSourceChanged: (source) => unawaited(_start(source)),
          ),
          if (_selectedSource != null) ...[
            const SizedBox(height: 12),
            CamRotateCard(
              rotationAngle: _rotationAngle,
              enabled: !_busy,
              onRotate: _rotate90,
            ),
          ],
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    ),
  );
}
