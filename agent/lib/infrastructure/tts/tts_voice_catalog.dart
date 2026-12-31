/// Pinned Egyptian voice package catalog: one row per device target.
///
/// The package is the built GPL-3.0 helper (`tools/tts_egyptian/`); the Agent
/// installs it under `Sanad Home/models/tts/eghelper/<version>/<target>/`.
/// Until a target is hosted its address and digest stay empty, which is the
/// `not_hosted` state: nothing is fetched and nothing is installed.
library;

import '../stt/stt_native_platform.dart';

/// One platform target of the Egyptian voice package.
class TtsVoicePackage {
  const TtsVoicePackage({
    required this.target,
    required this.version,
    required this.packedBytes,
    required this.unpackedBytes,
    required this.executables,
    this.url = '',
    this.sha256 = '',
  });

  /// Catalog id of the package; one package carries both voices.
  static const String id = 'eghelper';

  /// Canonical target tag: `macos-arm64`, `windows-x64`, …
  final String target;

  /// Helper protocol 1 package version.
  final String version;

  /// Pinned archive address, or empty until the package is hosted.
  final String url;

  /// Pinned SHA-256 of the archive, or empty until the package is hosted.
  final String sha256;

  /// Archive length in bytes; 0 until that target's first build measured it.
  final int packedBytes;

  /// Unpacked length in bytes, charged beside [packedBytes] against free
  /// space; 0 until that target's first build measured it.
  final int unpackedBytes;

  /// Members that must keep the executable bit after extraction, relative to
  /// the package folders; the helper executable comes first.
  final List<String> executables;

  /// True only when both the address and the digest are pinned.
  bool get hosted => url.isNotEmpty && sha256.isNotEmpty;

  /// Archive name: `eghelper-<version>-<target>.tar.gz`, per the build job.
  String get archiveName => '$id-$version-$target.tar.gz';
}

/// Every target the Agent ships, in release-matrix order. Windows arm64 has no
/// row because the Agent ships no Windows arm64 build.
const List<TtsVoicePackage> kTtsVoiceCatalog = <TtsVoicePackage>[
  TtsVoicePackage(
    target: 'macos-arm64',
    version: '1.0.0',
    // Measured on the trial build: 423 files + 4 symlinks unpacked, zip -1.
    packedBytes: 97278246,
    unpackedBytes: 209701039,
    executables: ['eghelper', '_internal/espeak/src/espeak-ng'],
  ),
  TtsVoicePackage(
    target: 'macos-x64',
    version: '1.0.0',
    packedBytes: 0,
    unpackedBytes: 0,
    executables: ['eghelper', '_internal/espeak/src/espeak-ng'],
  ),
  TtsVoicePackage(
    target: 'windows-x64',
    version: '1.0.0',
    packedBytes: 0,
    unpackedBytes: 0,
    executables: ['eghelper.exe'],
  ),
  TtsVoicePackage(
    target: 'linux-x64',
    version: '1.0.0',
    packedBytes: 0,
    unpackedBytes: 0,
    executables: ['eghelper', '_internal/espeak/src/espeak-ng'],
  ),
  TtsVoicePackage(
    target: 'linux-arm64',
    version: '1.0.0',
    packedBytes: 0,
    unpackedBytes: 0,
    executables: ['eghelper', '_internal/espeak/src/espeak-ng'],
  ),
];

/// The catalog row for [target], or null when the Agent ships no package for
/// it (`unsupported_platform`).
TtsVoicePackage? ttsVoicePackageFor(String target) {
  for (final package in kTtsVoiceCatalog) {
    if (package.target == target) return package;
  }
  return null;
}

/// The row for the running device, or null on a target with no package.
TtsVoicePackage? currentTtsVoicePackage() {
  final target = SttNativeTarget.tryCurrent()?.tag;
  return target == null ? null : ttsVoicePackageFor(target);
}

/// Folder an installed package lives in, and the one the helper is started
/// from when `tts.egyptian_helper_dir` is absent:
/// `<sanadHome>/models/tts/eghelper/<version>/<target>`.
String ttsVoiceHelperDir(String sanadHome, TtsVoicePackage package) =>
    '$sanadHome/models/tts/eghelper/${package.version}/${package.target}';
