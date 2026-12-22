part of '../../sanad_dev_cli.dart';

const testQueueFallbackNativeTestEntries = <String>[
  'test/stt/native_runtime_smoke_test.dart',
  'test/stt/sherpa_runtime_smoke_test.dart',
  'test/stt/stt_digest_test.dart',
  'test/stt/stt_digest_cost_test.dart',
  'test/stt/stt_download_pipeline_test.dart',
  'test/stt/stt_pipeline_cost_test.dart',
];

/// Native-lane test entries; a missing manifest still plans the default suite.
List<String> testQueueNativeTestEntries(String? laneInputsText) {
  if (laneInputsText == null) {
    return [...testQueueFallbackNativeTestEntries];
  }
  final inputs = parseTestQueueLaneInputs(laneInputsText);
  return testQueueLaneTestEntries(inputs, 'native-stt', 'agent/');
}

String? testQueueNativeTargetTag() {
  final os = Platform.isMacOS
      ? 'macos'
      : Platform.isLinux
      ? 'linux'
      : null;
  if (os == null) return null;
  final abi = Abi.current().toString().toLowerCase();
  final cpu = abi.contains('arm64')
      ? 'arm64'
      : abi.contains('x64')
      ? 'x64'
      : null;
  if (cpu == null) return null;
  return '$os-$cpu';
}

String testQueueSherpaFirstLibrary() {
  if (Platform.isMacOS) {
    return 'sherpa_onnx_macos/sherpa-onnx.xcframework/macos-arm64_x86_64/'
        'libsherpa-onnx-c-api.dylib';
  }
  return 'libsherpa-onnx-c-api.so';
}

class TestQueueNativePrerequisites {
  const TestQueueNativePrerequisites({
    required this.whisperLibraryPath,
    required this.sherpaDirectory,
  });

  final String? whisperLibraryPath;
  final String? sherpaDirectory;

  bool get complete => whisperLibraryPath != null && sherpaDirectory != null;
}

TestQueueNativePrerequisites discoverTestQueueNativePrerequisites(
  String candidateRoot,
  String primaryRoot, {
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  final tag = testQueueNativeTargetTag();
  final whisperOverride = env['SANAD_WHISPER_LIB'];
  String? whisperLibraryPath =
      whisperOverride != null &&
          whisperOverride.isNotEmpty &&
          File(whisperOverride).existsSync()
      ? whisperOverride
      : null;
  if (tag == null) {
    return TestQueueNativePrerequisites(
      whisperLibraryPath: whisperLibraryPath,
      sherpaDirectory: null,
    );
  }
  final os = tag.split('-').first;
  final cpu = tag.split('-').last;
  final shim = os == 'macos'
      ? 'libsanad_whisper.dylib'
      : 'libsanad_whisper.so';
  final directories = [tag, if (os == 'macos' && cpu == 'arm64') 'macos'];
  final roots = [candidateRoot, primaryRoot];
  if (whisperLibraryPath == null) {
    for (final root in roots) {
      for (final directory in directories) {
        final path = p.join(root, 'agent', 'native', directory, shim);
        if (File(path).existsSync()) {
          whisperLibraryPath = path;
          break;
        }
      }
      if (whisperLibraryPath != null) break;
    }
  }
  final sherpaLibrary = testQueueSherpaFirstLibrary();
  String? sherpaDirectory;
  final staged = env['SANAD_STT_RUNTIME_DIR']?.trim();
  if (staged != null && staged.isNotEmpty) {
    for (final directory in [staged, p.join(staged, 'sherpa')]) {
      if (File(p.join(directory, sherpaLibrary)).existsSync()) {
        sherpaDirectory = directory;
        break;
      }
    }
  }
  if (sherpaDirectory == null) {
    for (final root in roots) {
      for (final directory in directories) {
        for (final base in [
          p.join(root, 'agent', 'native', directory),
          p.join(root, 'dist', 'native', directory),
          p.join(root, 'dist-native', 'native', directory),
        ]) {
          final candidate = p.join(base, 'sherpa');
          if (File(p.join(candidate, sherpaLibrary)).existsSync()) {
            sherpaDirectory = candidate;
            break;
          }
        }
        if (sherpaDirectory != null) break;
      }
      if (sherpaDirectory != null) break;
    }
  }
  return TestQueueNativePrerequisites(
    whisperLibraryPath: whisperLibraryPath,
    sherpaDirectory: sherpaDirectory,
  );
}

