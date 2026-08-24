import 'dart:io';

export '../../../daemon/core_client.dart'
    show CoreErrorCode, CoreException, CoreImageProbe;

abstract interface class ShellPort {
  Future<String> runRootCommand(String command, {Duration timeout});
  Future<Process> startRootProcess(String command);
}

abstract interface class CorePort {
  Future<dynamic> getStatusV2();
  Future<String> startHidBatchV2({
    required String coreInstanceId,
    required int generation,
    required List<String> strokes,
    required int intervalMs,
  });
  Future<dynamic> getHidJobStatusV2(String jobId);
  Future<dynamic> cancelHidJobV2(String jobId);
  Future<dynamic> probeImageV2(String path);
}

abstract interface class DeploymentPort {
  Future<void> ensureReady();
}

String shellQuote(String value) => "'${value.replaceAll("'", "'\\\"'\\\"'")}'";
