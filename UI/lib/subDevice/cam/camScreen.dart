// ignore_for_file: file_names

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../storage/services/document_picker_service.dart';
import '../../uvc/services/uvc_service.dart';
import '../devicePage.dart';
import 'components.dart';

/// UVC 页面：总开关只负责启停能力，实际选择来源才会启动推流。
class CamScreen extends StatefulWidget {
  const CamScreen({super.key, this.service});

  final UvcService? service;

  @override
  State<CamScreen> createState() => _CamScreenState();
}

class _CamScreenState extends State<CamScreen> {
  late final UvcService _service = widget.service ?? UvcService();
  bool _enabled = false;
  bool _busy = false;
  UvcSource? _selectedSource;
  bool _waitingForFile = false;
  String? _fileName;
  String? _error;
  int _rotationAngle = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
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
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!enabled) await _service.stop();
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        if (!enabled) {
          _selectedSource = null;
          _waitingForFile = false;
          _fileName = null;
          _rotationAngle = 0;
        }
      });
    } catch (error) {
      if (mounted) setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectSource(UvcSource source) async {
    if (source == UvcSource.file) {
      setState(() {
        _waitingForFile = true;
        _error = null;
      });
      return;
    }
    setState(() => _waitingForFile = false);
    await _start(source);
  }

  Future<void> _pickAndStartFile() async {
    final file = await DocumentPickerService.pickVideo();
    if (file == null || !mounted) return;
    if (!file.name.toLowerCase().endsWith('.mp4')) {
      setState(() => _error = context.l10n.text('mp4FileRequired'));
      return;
    }
    setState(() => _fileName = file.name);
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
          _selectedSource = source;
          _waitingForFile = false;
          _rotationAngle = 0;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _selectedSource = null;
          _waitingForFile = source == UvcSource.file;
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
            onSourceChanged: _selectSource,
          ),
          if (_selectedSource != null) ...[
            const SizedBox(height: 12),
            CamRotateCard(
              rotationAngle: _rotationAngle,
              enabled: !_busy,
              onRotate: _rotate90,
            ),
          ],
          if (_waitingForFile) ...[
            const SizedBox(height: 12),
            CamFileSourceSection(
              fileName: _fileName,
              enabled: !_busy,
              onPickFile: _pickAndStartFile,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ],
    ),
  );
}
