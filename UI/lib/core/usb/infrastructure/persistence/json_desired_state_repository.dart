import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import '../../application/ports/desired_state_repository.dart';
import '../../domain/usb_desired_state.dart';

/// Persists the one Manager-owned Desired State document. Writes use a flushed
/// sibling file followed by rename, so a process death cannot leave a partial
/// JSON document as the next state source.
class JsonDesiredStateRepository implements DesiredStateRepository {
  JsonDesiredStateRepository(
    this._directory, {
    String Function()? newInstanceId,
  }) : _newInstanceId = newInstanceId ?? _defaultInstanceId;

  static const _stateFileName = 'desired_usb_state.json';
  static const _metadataFileName = 'manager_metadata.json';

  final Directory _directory;
  final String Function() _newInstanceId;

  static Future<JsonDesiredStateRepository> open({
    String Function()? newInstanceId,
  }) async {
    final support = await getApplicationSupportDirectory();
    return JsonDesiredStateRepository(
      Directory('${support.path}${Platform.pathSeparator}hyperusb'),
      newInstanceId: newInstanceId,
    );
  }

  @override
  Future<DesiredUsbState> load() async {
    await _directory.create(recursive: true);
    final stateFile = File(
      '${_directory.path}${Platform.pathSeparator}$_stateFileName',
    );
    if (!await stateFile.exists()) {
      final state = DesiredUsbState.initial(
        managerInstanceId: await _loadOrCreateManagerInstanceId(),
      );
      await save(state);
      return state;
    }

    final decoded = jsonDecode(await stateFile.readAsString());
    if (decoded is! Map) {
      throw const FormatException(
        'desired_usb_state must contain a JSON object',
      );
    }
    final state = DesiredUsbState.fromJson(Map<String, Object?>.from(decoded));
    if (state.schemaVersion != DesiredUsbState.currentSchemaVersion) {
      throw FormatException(
        'Unsupported desired_usb_state schema ${state.schemaVersion}',
      );
    }
    return state;
  }

  @override
  Future<void> save(DesiredUsbState state) async {
    if (state.schemaVersion != DesiredUsbState.currentSchemaVersion) {
      throw ArgumentError.value(state.schemaVersion, 'schemaVersion');
    }
    await _directory.create(recursive: true);
    await _atomicWrite(
      File('${_directory.path}${Platform.pathSeparator}$_stateFileName'),
      jsonEncode(state.toJson()),
    );
  }

  Future<String> _loadOrCreateManagerInstanceId() async {
    final metadata = File(
      '${_directory.path}${Platform.pathSeparator}$_metadataFileName',
    );
    if (await metadata.exists()) {
      final value = jsonDecode(await metadata.readAsString());
      if (value is Map && value['managerInstanceId'] is String) {
        final id = value['managerInstanceId'] as String;
        if (id.isNotEmpty) return id;
      }
      throw const FormatException(
        'manager_metadata is missing managerInstanceId',
      );
    }
    final id = _newInstanceId();
    await _atomicWrite(
      metadata,
      jsonEncode({
        'schemaVersion': DesiredUsbState.currentSchemaVersion,
        'managerInstanceId': id,
      }),
    );
    return id;
  }

  Future<void> _atomicWrite(File destination, String contents) async {
    final temporary = File('${destination.path}.new');
    await temporary.writeAsString(contents, flush: true);
    await temporary.rename(destination.path);
  }

  static String _defaultInstanceId() {
    final random = Random.secure();
    final entropy = List<int>.generate(16, (_) => random.nextInt(256));
    final suffix = entropy
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    return 'manager-$suffix';
  }
}
