/// Projection of the durable native-dictation preparation log.
///
/// The acquisition tool runs as a detached child, so the log it appends to is the
/// only surviving artifact of an attempt a user started. This library reads the
/// newest terminal verdict out of it — with one bounded tail read and no watcher,
/// no state file, and no timer — so readiness can report what the attempt actually
/// did instead of forgetting it.
///
/// The keys and the log name stay in `stt_native_platform.dart`, which the tool
/// imports as well, so the writer and this reader cannot disagree.
library;

import 'dart:convert';
import 'dart:io';

import 'stt_native_platform.dart';

/// The terminal verdict of the most recent acquisition attempt.
///
/// Every field is the raw value the tool printed, never a sentence: readiness
/// reports [sttPreparationFailedReason] and the log keeps the detail.
class SttPreparationOutcome {
  const SttPreparationOutcome({this.stage, this.result, this.failure});

  /// The stage that produced the verdict, when the attempt printed one.
  final String? stage;

  /// `ready`, `failed`, `busy`, or `stale_kept`.
  final String? result;

  /// The typed cause, only when [result] is `failed`.
  final String? failure;

  bool get failed => result == sttPreparationFailedResult;

  @override
  String toString() =>
      'SttPreparationOutcome(stage=$stage, result=$result, failure=$failure)';
}

/// Root directories that may hold the durable preparation log, in probe order.
///
/// The tool writes its log in the native root of the checkout or install it runs
/// in, which is not always the directory this process picks for its own runtime:
/// a source run executes a Dart VM from the SDK, so `native/` beside the Agent's
/// working directory is where the attempt lands while `<exe dir>/native/` is
/// where a released Agent keeps its runtime. Readiness probes the same roots the
/// preparing marker already uses, so an attempt can never be visible to one and
/// invisible to the other.
List<Directory> sttPreparationLogRoots({
  String? executableDirectory,
  String? workingDirectory,
}) {
  final executable =
      executableDirectory ?? File(Platform.resolvedExecutable).parent.path;
  final working = workingDirectory ?? Directory.current.path;
  return [
    for (final path in <String>{
      '$executable/native',
      '$executable/../native',
      '$working/native',
      '$working/agent/native',
    })
      Directory(path),
  ];
}

/// The newest terminal verdict recorded in [nativeRoot]'s durable log, or null.
///
/// A projection, not a state file: the log every writer already appends to *is*
/// the record, so reading it adds no second source of truth and no watcher. Only
/// the newest verdict is returned, because it is the only one that describes what
/// the last attempt did; a `ready` verdict means the disk fact decides again.
SttPreparationOutcome? sttPreparationOutcome(
  Directory nativeRoot, {
  int tailBytes = sttPreparationOutcomeTailBytes,
}) {
  final file = File('${nativeRoot.path}/$sttPreparationLogFileName');
  RandomAccessFile? handle;
  try {
    if (!file.existsSync()) return null;
    final length = file.lengthSync();
    if (length == 0) return null;
    final window = tailBytes < length ? tailBytes : length;
    handle = file.openSync();
    handle.setPositionSync(length - window);
    final text = utf8.decode(
      handle.readSync(window),
      allowMalformed: true,
    );
    final lines = text.split('\n');
    // A window that starts mid-file starts mid-line, and a fragment can never be
    // read as a key: dropping it is what keeps a truncated read honest.
    if (window < length) lines.removeAt(0);
    return _parsePreparationOutcome(lines);
  } on FileSystemException {
    return null;
  } finally {
    handle?.closeSync();
  }
}

/// Parses the newest verdict out of [lines], tolerating both key orders.
///
/// `busy` is written result-first while a terminal attempt is written
/// stage-first, so the stage is searched on both sides of the result instead of
/// assuming one layout.
SttPreparationOutcome? _parsePreparationOutcome(List<String> lines) {
  String? result;
  int? index;
  for (var i = lines.length - 1; i >= 0; i--) {
    final value = _preparationValue(lines[i], sttPreparationResultKey);
    if (value != null) {
      result = value;
      index = i;
      break;
    }
  }
  if (index == null || result == null) return null;
  String? stage;
  for (var i = index - 1; i >= 0 && i >= index - 4; i--) {
    stage = _preparationValue(lines[i], sttPreparationStageKey);
    if (stage != null) break;
  }
  for (var i = index + 1; stage == null && i < lines.length && i <= index + 4; i++) {
    stage = _preparationValue(lines[i], sttPreparationStageKey);
  }
  String? failure;
  for (var i = index + 1; i < lines.length && i <= index + 4; i++) {
    failure = _preparationValue(lines[i], sttPreparationFailureKey);
    if (failure != null) break;
  }
  for (var i = index - 1; failure == null && i >= 0 && i >= index - 4; i--) {
    failure = _preparationValue(lines[i], sttPreparationFailureKey);
  }
  return SttPreparationOutcome(
    stage: stage,
    result: result,
    failure: failure,
  );
}

/// The value of one `key=value` line, or null when the line is not that key.
String? _preparationValue(String line, String key) {
  final trimmed = line.trim();
  if (!trimmed.startsWith('$key=')) return null;
  final value = trimmed.substring(key.length + 1).trim();
  return value.isEmpty ? null : value;
}
