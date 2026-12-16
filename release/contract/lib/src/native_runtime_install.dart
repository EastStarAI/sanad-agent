import 'dart:io';

/// Cross-component contract for the packaged native dictation runtime.
///
/// The `agent-runtime` archive is an optional companion of the Agent payload: a
/// failure to download, verify, or extract it disables **dictation only**. The
/// Agent still installs, updates, and runs, because a user who never dictates
/// must not lose the product to a transient artifact or attestation failure.
///
/// Trust strictness is unchanged: nothing here relaxes verification, and an
/// unverified library is never extracted or loaded. What changes is who pays for
/// a failure — dictation readiness instead of the Agent install.
///
/// The failing component records exactly one machine-readable cause beside the
/// runtime (`<exe dir>/native/.runtime-install-failed`). The daemon reports
/// [readinessReason] while that marker exists, the Client localizes it, and any
/// later successful runtime install clears it. The file is one plain line so the
/// POSIX and PowerShell installers can write it without a JSON writer.
///
/// A bounded single-line diagnostic lives beside it in
/// [failureDetailFileName]. Older readers keep reading the one-line marker, while
/// the newer components preserve the human-readable rejection message that used
/// to be dropped. Both files are removed together on a successful install.
class NativeRuntimeInstall {
  const NativeRuntimeInstall._();

  /// Marker file name inside the native root (`<exe dir>/native`).
  static const String failureMarkerName = '.runtime-install-failed';

  /// Bounded single-line diagnostic sidecar beside the cause marker.
  static const String failureDetailFileName = '.runtime-install-failed.detail';

  /// Upper bound on a stored diagnostic line, matching the update result bound.
  static const int maxDetailLength = 1000;

  /// The single readiness reason the daemon reports for a failed runtime
  /// install. It is a stable machine code: the precise cause stays in
  /// [failureMarkerName] and the Agent log, and the Client owns the sentence.
  static const String readinessReason = 'native_runtime_install_failed';

  /// A download that never produced a complete archive.
  static const String downloadFailed = 'runtime_download_failed';

  /// Size or SHA-256 did not match the manifest.
  static const String checksumFailed = 'runtime_checksum_failed';

  /// The declared platform trust policy rejected the archive.
  static const String trustFailed = 'runtime_trust_failed';

  /// The archive members were refused before extraction.
  static const String layoutRejected = 'runtime_layout_rejected';

  /// The host archive tool could not list or extract the archive, or produced
  /// no runtime root. Distinct from [layoutRejected], which names a member
  /// layout violation only.
  static const String extractFailed = 'runtime_extract_failed';

  /// The verified directory could not be swapped into place.
  static const String replaceFailed = 'runtime_replace_failed';

  /// A generic install failure (used by the shell installers, which report the
  /// precise cause in their own output).
  static const String installFailed = 'runtime_install_failed';

  /// Every cause this contract accepts. Anything else is treated as unknown and
  /// is never surfaced as a readiness reason.
  static const List<String> causes = <String>[
    downloadFailed,
    checksumFailed,
    trustFailed,
    layoutRejected,
    extractFailed,
    replaceFailed,
    installFailed,
  ];

  static bool isKnownCause(String cause) => causes.contains(cause);

  static File markerFile(Directory nativeRoot) =>
      File('${nativeRoot.path}/$failureMarkerName');

  static File detailFile(Directory nativeRoot) =>
      File('${nativeRoot.path}/$failureDetailFileName');

  /// The recorded cause, or null when no failure is recorded or the marker is
  /// not a known code.
  static String? read(Directory nativeRoot) {
    try {
      final file = markerFile(nativeRoot);
      if (!file.existsSync()) return null;
      final value = file.readAsStringSync().trim();
      return isKnownCause(value) ? value : null;
    } on Object {
      return null;
    }
  }

  /// The recorded diagnostic, or null when none is present.
  static String? readDetail(Directory nativeRoot) {
    try {
      final file = detailFile(nativeRoot);
      if (!file.existsSync()) return null;
      final value = file.readAsStringSync().trim();
      return value.isEmpty ? null : value;
    } on Object {
      return null;
    }
  }

  /// Records [cause] for the next readiness report, with an optional bounded
  /// single-line [detail] diagnostic.
  ///
  /// Best effort on purpose: a marker that cannot be written must never turn a
  /// dictation problem into an install failure. A null or blank [detail] removes
  /// any stale sidecar so it cannot be paired with the new cause.
  static Future<void> record(
    Directory nativeRoot,
    String cause, {
    String? detail,
  }) async {
    try {
      await nativeRoot.create(recursive: true);
      await markerFile(nativeRoot).writeAsString('$cause\n', flush: true);
      final sanitized = _sanitizeDetail(detail);
      final sidecar = detailFile(nativeRoot);
      if (sanitized == null) {
        if (sidecar.existsSync()) await sidecar.delete();
      } else {
        await sidecar.writeAsString('$sanitized\n', flush: true);
      }
    } on Object {
      // Reporting only.
    }
  }

  /// Clears a previous failure after a successful install, or when the release
  /// publishes no runtime at all (that is `native_runtime_missing`, not a
  /// failure).
  static Future<void> clear(Directory nativeRoot) async {
    try {
      final marker = markerFile(nativeRoot);
      if (marker.existsSync()) await marker.delete();
      final detail = detailFile(nativeRoot);
      if (detail.existsSync()) await detail.delete();
    } on Object {
      // Reporting only.
    }
  }

  static String? _sanitizeDetail(String? detail) {
    if (detail == null) return null;
    final collapsed = detail
        .replaceAll(RegExp(r'[\x00-\x1F\x7F]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (collapsed.isEmpty) return null;
    return collapsed.length <= maxDetailLength
        ? collapsed
        : collapsed.substring(0, maxDetailLength);
  }
}
