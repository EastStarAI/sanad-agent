/// Pinned Egyptian voice package catalog: one row per device target.
///
/// The package is the built GPL-3.0 helper (`tools/tts_egyptian/`); the Agent
/// installs it under `Sanad Home/models/tts/eghelper/<version>/<target>/`.
/// Published in the `sanad-egyptian-voice` repository's GitHub release
/// `v1.0.0`. A row without an address or digest would be the `not_hosted`
/// state: nothing is fetched and nothing is installed.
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

  /// Pinned archive address.
  final String url;

  /// Pinned SHA-256 of the archive.
  final String sha256;

  /// Archive length in bytes, measured on the published archive.
  final int packedBytes;

  /// Unpacked length in bytes (sum of regular file sizes), charged beside
  /// [packedBytes] against free space.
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
    url:
        'https://github.com/SanadAgent/sanad-egyptian-voice/releases/'
        'download/v1.0.0/eghelper-1.0.0-macos-arm64.tar.gz',
    sha256: '3158a5ec0088eea20a7e885d72134e717d66e7caf1dbaa3cc971ed6ec000fc17',
    packedBytes: 90713249,
    unpackedBytes: 226637076,
    executables: ['eghelper', '_internal/espeak/src/espeak-ng'],
  ),
  TtsVoicePackage(
    target: 'macos-x64',
    version: '1.0.0',
    url:
        'https://github.com/SanadAgent/sanad-egyptian-voice/releases/'
        'download/v1.0.0/eghelper-1.0.0-macos-x64.tar.gz',
    sha256: '322c3891aee62f25ec7f3717bbf677d893fef8a93b6ea74ee44f87d6546cad52',
    packedBytes: 92577293,
    unpackedBytes: 231982347,
    executables: ['eghelper', '_internal/espeak/src/espeak-ng'],
  ),
  TtsVoicePackage(
    target: 'windows-x64',
    version: '1.0.0',
    url:
        'https://github.com/SanadAgent/sanad-egyptian-voice/releases/'
        'download/v1.0.0/eghelper-1.0.0-windows-x64.tar.gz',
    sha256: '08ff0525b62c128e6ee2ebfe1b9e153f3f700c3ab5cd4d867fdfb1ff43ca29e4',
    packedBytes: 87798635,
    unpackedBytes: 204052249,
    executables: ['eghelper.exe'],
  ),
  TtsVoicePackage(
    target: 'linux-x64',
    version: '1.0.0',
    url:
        'https://github.com/SanadAgent/sanad-egyptian-voice/releases/'
        'download/v1.0.0/eghelper-1.0.0-linux-x64.tar.gz',
    sha256: '2b2cf637f3f34b2f01722193ff5686bc79197076ddf7291b2a071b7d234a152f',
    packedBytes: 147567125,
    unpackedBytes: 435568248,
    executables: ['eghelper', '_internal/espeak/src/espeak-ng'],
  ),
  TtsVoicePackage(
    target: 'linux-arm64',
    version: '1.0.0',
    url:
        'https://github.com/SanadAgent/sanad-egyptian-voice/releases/'
        'download/v1.0.0/eghelper-1.0.0-linux-arm64.tar.gz',
    sha256: 'b467b64f7fc1f24fdfa6a9e18bd4311eb50d81c74c0a12b8dc7e5cca5db60391',
    packedBytes: 119373970,
    unpackedBytes: 289585831,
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
