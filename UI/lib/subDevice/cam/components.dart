// ignore_for_file: file_names

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../uvc/services/uvc_service.dart';
import '../devicePage.dart';

/// 页面唯一的开关：关闭时完全移除 Core UVC Function，开启后等待用户选择来源。
class UvcCapabilityCard extends StatelessWidget {
  const UvcCapabilityCard({
    super.key,
    required this.enabled,
    required this.busy,
    required this.onChanged,
  });

  final bool enabled;
  final bool busy;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DeviceCard(
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: enabled
                  ? colors.primaryContainer
                  : colors.surfaceContainerHighest,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.videocam_rounded,
              color: enabled ? colors.primary : colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.text('usbWebcam'),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  context.l10n.text('uvcCapabilityDesc'),
                  style: TextStyle(
                    fontSize: 12.5,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Switch(value: enabled, onChanged: busy ? null : onChanged),
        ],
      ),
    );
  }
}

/// 使用 Material Card、ListTile 和 PopupMenuButton 选择来源，符合 Android 原生交互。
class CamSourceSelector extends StatelessWidget {
  const CamSourceSelector({
    super.key,
    required this.selectedSource,
    required this.onSourceChanged,
    required this.enabled,
  });

  final UvcSource? selectedSource;
  final ValueChanged<UvcSource> onSourceChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: colors.surfaceContainerLow,
      child: ListTile(
        leading: Icon(Icons.video_library_outlined, color: colors.primary),
        title: Text(context.l10n.text('selectVideoSource')),
        trailing: PopupMenuButton<UvcSource>(
          enabled: enabled && selectedSource == null,
          tooltip: context.l10n.text('selectVideoSource'),
          onSelected: onSourceChanged,
          itemBuilder: (context) => [
            PopupMenuItem(
              value: UvcSource.back,
              child: Text(context.l10n.text('back')),
            ),
            PopupMenuItem(
              value: UvcSource.front,
              child: Text(context.l10n.text('front')),
            ),
            PopupMenuItem(
              value: UvcSource.screen,
              child: Text(context.l10n.text('screen')),
            ),
            PopupMenuItem(
              value: UvcSource.file,
              child: Text(context.l10n.text('videoFile')),
            ),
          ],
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_sourceLabel(context)),
              const Icon(Icons.expand_more_rounded),
            ],
          ),
        ),
      ),
    );
  }

  String _sourceLabel(BuildContext context) => switch (selectedSource) {
    UvcSource.back => context.l10n.text('back'),
    UvcSource.front => context.l10n.text('front'),
    UvcSource.screen => context.l10n.text('screen'),
    UvcSource.file => context.l10n.text('videoFile'),
    null => context.l10n.text('select'),
  };
}

/// 旋转会立即作用于 Producer 输出，但仍保持固定的 1280x720 UVC 描述符。
class CamRotateCard extends StatelessWidget {
  const CamRotateCard({
    super.key,
    required this.rotationAngle,
    required this.onRotate,
    required this.enabled,
  });

  final int rotationAngle;
  final VoidCallback onRotate;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Card(
    elevation: 0,
    child: ListTile(
      leading: const Icon(Icons.screen_rotation_rounded),
      title: Text(context.l10n.text('rotateCamera')),
      subtitle: Text(context.l10n.text('rotateCameraDesc')),
      trailing: FilledButton.tonalIcon(
        onPressed: enabled ? onRotate : null,
        icon: const Icon(Icons.rotate_right_rounded),
        label: Text('$rotationAngle°'),
      ),
    ),
  );
}

/// 文件来源仅在用户点选“视频文件”后出现；确认有效文件后才开始推流。
class CamFileSourceSection extends StatelessWidget {
  const CamFileSourceSection({
    super.key,
    required this.fileName,
    required this.onPickFile,
    required this.enabled,
  });

  final String? fileName;
  final VoidCallback onPickFile;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: colors.surfaceContainerLow,
      child: ListTile(
        leading: Icon(Icons.movie_outlined, color: colors.primary),
        title: Text(fileName ?? context.l10n.text('noVideoFileSelected')),
        subtitle: Text(context.l10n.text('videoFileDescription')),
        trailing: IconButton(
          tooltip: context.l10n.text('selectFile'),
          onPressed: enabled ? onPickFile : null,
          icon: const Icon(Icons.folder_open_rounded),
        ),
      ),
    );
  }
}
