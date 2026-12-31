/// Verification and staging of the native dictation runtime.
///
/// `tool/ensure_native_stt.dart` is the CLI around this library. Keeping the
/// rules here means the same checks run in a developer checkout, in PR CI, and
/// in Agent release staging, and that they can be exercised without building
/// whisper.cpp or opening a dylib.
///
/// Two evidence classes are deliberately separate:
///
///   * a **fresh build from the pinned whisper.cpp source tag** is proven by the
///     required files existing with the right machine architecture (and, on
///     macOS, a deployment target no newer than the shipped Client's floor).
///     Its bytes are new, so pinned per-file hashes are advisory there;
///   * a **published binary download** is proven by the pinned `_archive`
///     sha256 and the pinned per-file hashes. A download without a pinned
///     archive hash fails closed.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sanad_stt_sherpa/sanad_stt_sherpa.dart';

import 'package:sanad_agent/infrastructure/stt/stt_native_platform.dart';

/// Manifest file name inside the agent's `native/` directory.
const String sttRuntimeManifestFileName = 'checksums.json';

/// Marker for the artifact entries that only declare provenance.
const String sttManifestStatusKey = '_status';
const String sttManifestArchiveKey = '_archive';

/// Shim exports the FFI bindings look up: the four core calls plus the Silero
/// VAD surface. A shim built before an export entered `sanad_whisper.c` lacks
/// it while passing presence and architecture, so this list defines "current".
const List<String> sttRequiredShimExports = [
  'sanad_whisper_load', 'sanad_whisper_free',
  'sanad_whisper_audio_ctx', 'sanad_whisper_run',
  'sanad_whisper_vad_load', 'sanad_whisper_vad_free',
  'sanad_whisper_vad_reset', 'sanad_whisper_vad_detect',
];

/// Required exports absent from [bytes]. Export names are plain strings in
/// Mach-O, ELF and PE images, so a byte scan needs no binutils and never loads
/// the library into this process.
List<String> sttMissingShimExports(List<int> bytes) {
  final text = latin1.decode(bytes);
  return [
    for (final name in sttRequiredShimExports)
      if (!text.contains(name)) name,
  ];
}

/// How trustworthy the recorded hashes of one platform artifact are.
enum SttRuntimePinState {
  /// Per-file hashes exist and are authoritative for a published artifact.
  pinned,

  /// Hashes were derived from one local build; no producing pipeline exists
  /// yet, so they are not independently reproducible from CI.
  locallyBuilt,

  /// No per-file hashes are recorded. The artifact is produced by the staging
  /// build and its hashes stay pending an authorized producer run.
  unpinned,

  /// The manifest has no entry for the platform at all.
  missing,
}

/// `agent/native/checksums.json`, with provenance.
class SttRuntimeManifest {
  SttRuntimeManifest({
    required this.whisperCppVersion,
    required this.artifacts,
  });

  factory SttRuntimeManifest.fromJson(Object? json) {
    if (json is! Map) {
      return SttRuntimeManifest(whisperCppVersion: '', artifacts: const {});
    }
    final version = json['whisper_cpp_version'];
    final rawArtifacts = json['artifacts'];
    final artifacts = <String, Map<String, Object?>>{};
    if (rawArtifacts is Map) {
      for (final entry in rawArtifacts.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || value is! Map) continue;
        final fields = <String, Object?>{};
        for (final field in value.entries) {
          final fieldKey = field.key;
          if (fieldKey is String) fields[fieldKey] = field.value;
        }
        artifacts[key] = fields;
      }
    }
    return SttRuntimeManifest(
      whisperCppVersion: version is String ? version : '',
      artifacts: artifacts,
    );
  }

  /// Loads the manifest, treating a missing or unreadable file as empty.
  factory SttRuntimeManifest.load(File file) {
    if (!file.existsSync()) {
      return SttRuntimeManifest(whisperCppVersion: '', artifacts: const {});
    }
    try {
      return SttRuntimeManifest.fromJson(jsonDecode(file.readAsStringSync()));
    } on FormatException {
      return SttRuntimeManifest(whisperCppVersion: '', artifacts: const {});
    }
  }

  final String whisperCppVersion;
  final Map<String, Map<String, Object?>> artifacts;

  Map<String, Object?>? entryFor(SttNativeTarget target) =>
      artifacts[target.tag];

  /// Pin state declared by the platform entry.
  SttRuntimePinState pinStateFor(SttNativeTarget target) {
    final entry = entryFor(target);
    if (entry == null) return SttRuntimePinState.missing;
    return switch (entry[sttManifestStatusKey]) {
      'unpinned' => SttRuntimePinState.unpinned,
      'locally-built' => SttRuntimePinState.locallyBuilt,
      _ => SttRuntimePinState.pinned,
    };
  }

  /// Pinned archive hash for the download path, or null when unpinned.
  String? archiveHashFor(SttNativeTarget target) {
    final value = entryFor(target)?[sttManifestArchiveKey];
    return value is String && value.length == 64 ? value : null;
  }
}

/// Result of checking one directory against a target and the manifest.
class SttRuntimeVerification {
  const SttRuntimeVerification({
    required this.target,
    required this.directory,
    required this.pinState,
    required this.problems,
    required this.warnings,
    required this.missing,
    required this.unpinned,
    required this.hashes,
    this.runPaths = const {},
  });

  final SttNativeTarget target;
  final String directory;
  final SttRuntimePinState pinState;

  /// Hard failures. [ok] is false whenever this is not empty.
  final List<String> problems;

  /// Conditions that do not block a local or staged build but must be stated.
  final List<String> warnings;

  /// Required library names that are absent.
  final List<String> missing;

  /// Required libraries whose bytes have no pinned hash.
  final List<String> unpinned;

  /// sha256 of every library that was read, keyed by file name.
  final Map<String, String> hashes;

  /// ELF search paths recorded by each library, keyed by manifest name.
  ///
  /// Populated for Linux targets only: it is the evidence `--verify` prints for
  /// the relocatability rule, and it is empty on macOS and Windows, whose
  /// loaders resolve siblings by install name and by search path respectively.
  final Map<String, List<String>> runPaths;

  bool get ok => problems.isEmpty;

  /// True when this build is byte-identical to a published, pinned artifact.
  ///
  /// A failed pin comparison is reported as a warning on a fresh build, so the
  /// state must look at the comparison too: claiming "pinned" while every file
  /// differs would be exactly the kind of unproven claim this gate exists to
  /// prevent.
  bool get pinned =>
      pinState == SttRuntimePinState.pinned &&
      unpinned.isEmpty &&
      !warnings.any((warning) => warning.startsWith('checksum_differs_from_pinned'));
}

/// Checks the runtime directory against [target] and [manifest].
///
/// [nativeRoot] is the agent's `native/` directory and [directoryPath]
/// overrides the checked directory (a build staging directory, for example).
/// Only the canonical architecture-qualified directory is checked by default:
/// staging and verification must never accept the bounded Apple Silicon legacy
/// alias as a build output.
///
/// The sherpa-onnx libraries are verified when they are present under `sherpa/`
/// and ignored when they are not: a developer checkout keeps them in the pub
/// cache, while `stageSttRuntime` refuses to produce a payload without them.
Future<SttRuntimeVerification> verifySttRuntime({
  required Directory nativeRoot,
  required SttNativeTarget target,
  required SttRuntimeManifest manifest,
  bool requireManifestEntry = true,
  bool requirePinnedHashes = false,
  bool comparePinnedHashes = true,
  String? directoryPath,
}) async {
  final directory =
      directoryPath ?? '${nativeRoot.path}/${target.nativeDirectory}';
  final entry = manifest.entryFor(target);
  final pinState = manifest.pinStateFor(target);
  final problems = <String>[];
  final warnings = <String>[];
  final missing = <String>[];
  final unpinned = <String>[];
  final hashes = <String, String>{};
  final runPaths = <String, List<String>>{};

  if (entry == null && requireManifestEntry) {
    problems.add('manifest_entry_missing:${target.tag}');
  }

  /// The whisper libraries and the sherpa libraries are verified the same way;
  /// only their directory and their manifest key differ.
  ///
  /// [requireOriginRunPath] is true for the libraries this repository builds. A
  /// shipped engine library is third-party bytes that cannot be relinked here,
  /// so a missing `$ORIGIN` is reported for it instead of failing a build this
  /// change cannot fix.
  void verifyLibrary(
    String path,
    String manifestKey, {
    bool requireOriginRunPath = true,
  }) {
    final file = File(path);
    if (!file.existsSync()) {
      missing.add(manifestKey);
      problems.add('missing_library:$manifestKey');
      return;
    }
    // The whole file is read so the macOS deployment target and the ELF search
    // path can be checked as well; native libraries are a few megabytes at
    // most.
    final info = inspectNativeLibraryFile(path);
    if (!info.isRecognized) {
      problems.add('unrecognized_native_binary:$manifestKey');
      return;
    }
    if (!info.supports(target.cpu)) {
      problems.add('architecture_mismatch:$manifestKey');
    }
    // glibc resolves a library's DT_NEEDED through that library's own RUNPATH,
    // so a shim-only `$ORIGIN` still leaves `libwhisper.so.1`'s `libggml*.so.0`
    // unresolved outside the build tree. That is what failed the first arm64
    // install, and a hash cannot catch it: only the recorded search path can.
    if (target.os == SttNativeOs.linux) {
      final recorded = elfRunPathsOfFile(path);
      if (recorded == null) {
        if (requireOriginRunPath) {
          problems.add('runpath_unreadable:$manifestKey');
        } else {
          warnings.add('runpath_unreadable:$manifestKey');
        }
      } else {
        runPaths[manifestKey] = recorded;
        if (!recorded.contains(elfOriginRunPath)) {
          if (requireOriginRunPath) {
            problems.add('origin_runpath_missing:$manifestKey');
          } else {
            warnings.add('origin_runpath_missing:$manifestKey');
          }
        }
      }
    }
    final minimum = info.minimumMacOsVersion;
    final ceiling = target.macosDeploymentTarget;
    if (ceiling != null) {
      if (minimum == null) {
        warnings.add('deployment_target_unknown:$manifestKey');
      } else if (compareVersions(minimum, ceiling) > 0) {
        problems.add(
          'deployment_target_too_high:$manifestKey:$minimum>$ceiling',
        );
      }
    }
    // A pre-VAD shim is present and architecture-valid; only its export
    // names betray it.
    if (manifestKey == target.shimFileName) {
      for (final name in sttMissingShimExports(file.readAsBytesSync())) {
        problems.add('missing_shim_export:$name');
      }
    }
    final digest = sha256OfFileSync(file);
    hashes[manifestKey] = digest;
    final want = entry?[manifestKey];
    if (want is! String || want.length != 64) {
      unpinned.add(manifestKey);
      // A strict gate that accepts a missing pin is not strict. The download
      // path sets [requirePinnedHashes], so an entry without per-file hashes
      // must fail there instead of degrading to a warning.
      if (requirePinnedHashes) {
        problems.add('pinned_hash_missing:$manifestKey');
      }
      return;
    }
    if (comparePinnedHashes && digest != want) {
      if (requirePinnedHashes) {
        problems.add('checksum_mismatch:$manifestKey');
      } else {
        warnings.add('checksum_differs_from_pinned:$manifestKey');
      }
    }
  }

  for (final name in target.requiredLibraries) {
    verifyLibrary('$directory/$name', name);
  }

  // A build that links the sherpa engine must ship its libraries; a build
  // without it ships none, and its archive simply has no `sherpa/` subtree.
  if (sherpaEngineAvailable) {
    final sherpaRoot = '$directory/${target.sherpaNativeSubdirectory}';
    for (final relative in target.sherpaLibraries) {
      final key = '${target.sherpaNativeSubdirectory}/$relative';
      if (!File('$sherpaRoot/$relative').existsSync()) {
        // A source checkout legitimately has no packaged copy; staging is the
        // gate that refuses to ship a payload without one.
        continue;
      }
      verifyLibrary('$sherpaRoot/$relative', key, requireOriginRunPath: false);
    }
  }

  if (requirePinnedHashes &&
      pinState == SttRuntimePinState.unpinned &&
      unpinned.isNotEmpty) {
    // Name the state explicitly: a known-unpinned entry can never pass the
    // download layer as a pinned artifact.
    problems.add('pin_state_unpinned:${target.tag}');
  }

  if (unpinned.isNotEmpty) {
    warnings.add('unpinned_hashes:${unpinned.length}');
  }

  return SttRuntimeVerification(
    target: target,
    directory: directory,
    pinState: pinState,
    problems: List.unmodifiable(problems),
    warnings: List.unmodifiable(warnings),
    missing: List.unmodifiable(missing),
    unpinned: List.unmodifiable(unpinned),
    hashes: Map.unmodifiable(hashes),
    runPaths: Map.unmodifiable(runPaths),
  );
}

/// What the real loader answers for one packaged runtime directory.
class SttLoaderResolution {
  const SttLoaderResolution({
    required this.target,
    required this.directory,
    required this.unresolved,
    required this.evidence,
    this.skipped = false,
  });

  final SttNativeTarget target;
  final String directory;

  /// Shipped library names the loader could not resolve.
  final List<String> unresolved;

  /// One `native_stt_ldd_<name>=…` line per probed library, for the CI log.
  final List<String> evidence;

  /// True when this host cannot answer: not Linux, or no `ldd` to ask.
  final bool skipped;

  bool get ok => unresolved.isEmpty;
}

/// Resolves every shipped library through the real loader, from another folder.
///
/// A recorded `$ORIGIN` is necessary but not sufficient: the loader is the only
/// thing that proves the sibling actually resolves, and it must be asked from a
/// working directory other than the library folder — that is exactly how the
/// first arm64 install failed (`libggml.so.0 => not found` from `/tmp` while a
/// listing of the folder looked complete). A hash cannot answer this question
/// either, because both sides of the defect are correct bytes.
///
/// Only `linux` targets are probed, and only on Linux: macOS resolves siblings
/// by install name through the load chain, and Windows resolves them from the
/// process search path, which the loader preload owns. A missing `ldd` is
/// reported as [SttLoaderResolution.skipped] rather than as a pass.
Future<SttLoaderResolution> checkLoaderResolution({
  required SttNativeTarget target,
  required String directory,
  String? workingDirectory,
}) async {
  final evidence = <String>[];
  if (target.os != SttNativeOs.linux || !Platform.isLinux) {
    return SttLoaderResolution(
      target: target,
      directory: directory,
      unresolved: const [],
      evidence: const [],
      skipped: true,
    );
  }
  final cwd = workingDirectory ?? Directory.systemTemp.path;
  final unresolved = <String>[];
  final systemMissing = <String>{};
  for (final name in target.requiredLibraries) {
    final path = File('$directory/$name');
    if (!path.existsSync()) {
      unresolved.add(name);
      evidence.add('native_stt_ldd_$name=missing');
      continue;
    }
    final ProcessResult result;
    try {
      result = await Process.run(
        'ldd',
        [path.absolute.path],
        workingDirectory: cwd,
      );
    } on ProcessException {
      return SttLoaderResolution(
        target: target,
        directory: directory,
        unresolved: const [],
        evidence: const ['native_stt_ldd=unavailable'],
        skipped: true,
      );
    }
    final missingNames = _unresolvedLibraries('${result.stdout}');
    final shipped = [
      for (final missingName in missingNames)
        if (target.requiredLibraries.contains(missingName)) missingName,
    ];
    systemMissing.addAll(
      missingNames.where((missingName) => !shipped.contains(missingName)),
    );
    if (shipped.isEmpty) {
      evidence.add('native_stt_ldd_$name=ok');
    } else {
      unresolved.addAll(
        shipped.where((shippedName) => !unresolved.contains(shippedName)),
      );
      evidence.add('native_stt_ldd_$name=not_found:${shipped.join('+')}');
    }
  }
  if (systemMissing.isNotEmpty) {
    // Informational only: the runner's own image is not the user's image, and a
    // missing system library is not something this payload can ship.
    evidence.add('native_stt_ldd_system_missing=${systemMissing.join('+')}');
  }
  return SttLoaderResolution(
    target: target,
    directory: directory,
    unresolved: List.unmodifiable(unresolved),
    evidence: List.unmodifiable(evidence),
  );
}

/// Library names `ldd` printed as `=> not found`.
List<String> _unresolvedLibraries(String output) {
  final names = <String>[];
  final pattern = RegExp(r'^\s*(\S+) => not found\s*$', multiLine: true);
  for (final match in pattern.allMatches(output)) {
    final name = match.group(1);
    if (name != null && !names.contains(name)) names.add(name);
  }
  return names;
}

/// One instruction family a portable build must never contain.
///
/// The patterns describe **operand shapes**, not only mnemonics, because the
/// families that trap do not need an exotic mnemonic to reach a binary: SVE and
/// SVE2 appear as `z` vector or `p` predicate operands on ordinary instructions
/// (`fadd z0.s, p0/m, z0.s, z0.s`, `ld1w { z0.s }, p0/z, [x1]`), so a mnemonic
/// list alone would miss the very instruction that faulted.
class SttForbiddenInstruction {
  const SttForbiddenInstruction(this.family, this.pattern);

  /// Family reported beside the mnemonic (`sve`, `i8mm`, `bf16`, `avx512`).
  /// SVE2 is reported as `sve`: both extensions are excluded by the same rule,
  /// and a payload that needs either is equally non-portable.
  final String family;

  /// Shape only this family can produce.
  final RegExp pattern;
}

/// One detected instruction that the declared baseline cannot execute.
class SttForbiddenMatch {
  const SttForbiddenMatch(this.family, this.mnemonic);

  final String family;
  final String mnemonic;

  /// Evidence value printed by `--verify`.
  String get evidenceValue => 'forbidden:$mnemonic';

  /// Detail a failure message shows.
  String get detail => '$family:$mnemonic';
}

/// Above the arm64 portfolio baseline (`armv8.2-a+dotprod+fp16`).
///
/// `sdot`/`udot` are deliberately absent: they *are* the dotprod baseline, and
/// forbidding them would reject the portable build this repository ships.
final List<SttForbiddenInstruction> _aarch64Forbidden = [
  SttForbiddenInstruction(
    'sve',
    // The predicate-producing and predicate-consuming instructions, including
    // the SVE2.1 scalar branches that carry no z/p operand at all.
    RegExp(
      r'\b(?:ptrue|whilelt|whilelo|whilele|whilels|wrffr|setffr|rdffr|ctermeq|ctermne)\b',
    ),
  ),
  // SVE/SVE2 scalable vector registers z0-z31 with their element shape.
  SttForbiddenInstruction('sve', RegExp(r'\bz(?:3[01]|[12][0-9]|[0-9])\b')),
  // SVE predicate registers p0-p15, governing or zeroing form.
  SttForbiddenInstruction(
    'sve',
    RegExp(r'\bp(?:1[0-5]|[0-9])(?:/[zm])?\b'),
  ),
  // I8MM 8-bit matrix multiply-accumulate and its mixed-sign dot products.
  SttForbiddenInstruction(
    'i8mm',
    RegExp(r'\b(?:smmla|ummla|usmmla|usdot|sudot)\b'),
  ),
  // BFloat16 arithmetic and conversion.
  SttForbiddenInstruction(
    'bf16',
    RegExp(r'\bbf(?:mmla|dot|cvt(?:n2?|l)?)\b'),
  ),
];

/// Above the x64 baseline ggml's non-native default enables (AVX2 + FMA + F16C).
///
/// AVX-512 is off in that configuration, and its registers are unmistakable in
/// a disassembly: `%zmm*` for 512-bit vectors and `%k*` for the opmask
/// registers, with `{z}` zeroing and `{1toN}` broadcast decorators on top.
final List<SttForbiddenInstruction> _x64Forbidden = [
  SttForbiddenInstruction('avx512', RegExp(r'%zmm(?:3[01]|[12][0-9]|[0-9])\b')),
  SttForbiddenInstruction('avx512', RegExp(r'%k[0-7]\b')),
  SttForbiddenInstruction('avx512', RegExp(r'\{z\}')),
  SttForbiddenInstruction('avx512', RegExp(r'\{1to(?:[248]|16|32)\}')),
];

/// The raw-byte column `objdump` prints between the offset and the instruction
/// (`62 f1 7c 48 10 04 0f `). It is hex pairs separated by spaces, which no
/// mnemonic column is.
final RegExp _rawBytesColumn = RegExp(r'^[0-9a-f]{2}(?: [0-9a-f]{2})+ ?$');

/// The instruction text of one `objdump -d` line, or null for a line that is
/// not an instruction.
///
/// `objdump` writes `offset<TAB>[raw bytes<TAB>]instruction`, and it separates
/// the mnemonic from its operands with a tab too — so the instruction is
/// everything after the offset and the optional byte column, not the last
/// field. Dropping only the offset and the bytes keeps the mnemonic, and a
/// symbol header (`0000 <name>:`) carries no tab at all, which is what keeps a
/// mangled name that happens to contain `z0` or `k1` from being read as an
/// instruction.
String? _disassembledInstruction(String line) {
  final parts = line.split('\t');
  if (parts.length < 2) return null;
  final keep = parts.length >= 3 && _rawBytesColumn.hasMatch(parts[1])
      ? parts.sublist(2)
      : parts.sublist(1);
  final text = keep.join('\t').trim();
  return text.isEmpty ? null : text;
}

String _mnemonicOf(String instruction) =>
    instruction.split(RegExp(r'[\s,]')).first.trim();

SttForbiddenMatch? _firstForbidden(
  String disassembly,
  List<SttForbiddenInstruction> rules,
) {
  for (final line in const LineSplitter().convert(disassembly)) {
    final instruction = _disassembledInstruction(line);
    if (instruction == null) continue;
    for (final rule in rules) {
      if (rule.pattern.hasMatch(instruction)) {
        return SttForbiddenMatch(rule.family, _mnemonicOf(instruction));
      }
    }
  }
  return null;
}

/// First arm64 instruction in [disassembly] that `armv8.2-a+dotprod+fp16`
/// cannot execute, or null when the listing is inside that baseline.
SttForbiddenMatch? firstForbiddenAarch64Instruction(String disassembly) =>
    _firstForbidden(disassembly, _aarch64Forbidden);

/// First x64 instruction in [disassembly] above the AVX2/FMA/F16C baseline, or
/// null when the listing contains no AVX-512.
SttForbiddenMatch? firstForbiddenX64Instruction(String disassembly) =>
    _firstForbidden(disassembly, _x64Forbidden);

/// First instruction [cpu]'s declared baseline cannot execute.
SttForbiddenMatch? firstForbiddenInstruction(
  SttNativeCpu cpu,
  String disassembly,
) =>
    switch (cpu) {
      SttNativeCpu.arm64 => firstForbiddenAarch64Instruction(disassembly),
      SttNativeCpu.x64 => firstForbiddenX64Instruction(disassembly),
    };

/// What the disassembler says one staged runtime requires from the CPU.
class SttInstructionSetCheck {
  const SttInstructionSetCheck({
    required this.target,
    required this.forbidden,
    required this.evidence,
    this.problems = const [],
    this.skipped = false,
  });

  final SttNativeTarget target;

  /// Manifest name → `family:mnemonic` for every library above the baseline.
  final Map<String, String> forbidden;

  /// One `native_stt_isa_<name>=…` line per probed library, for the CI log.
  final List<String> evidence;

  /// Conditions that make the check itself impossible (a required but absent
  /// disassembler, an unreadable binary).
  final List<String> problems;

  /// True when this host cannot answer: not Linux, or no `objdump` to ask.
  final bool skipped;

  bool get ok => forbidden.isEmpty && problems.isEmpty;
}

/// Thrown when this host cannot disassemble anything at all.
///
/// Separating "no tool" from "this binary failed to disassemble" keeps a guard
/// that could not run (a skip, stated) apart from a guard that ran and failed
/// (a defect).
class SttDisassemblyUnavailable implements Exception {
  const SttDisassemblyUnavailable(this.reason);

  /// `host` when this machine is not Linux, `objdump` when the tool is absent.
  final String reason;

  @override
  String toString() => 'SttDisassemblyUnavailable($reason)';
}

/// Returns the disassembly of one library file, or throws
/// [SttDisassemblyUnavailable] when this host cannot answer.
typedef SttDisassembler = Future<String> Function(String path);

/// Disassembles [path] with the host `objdump`.
///
/// Linux is the only platform this repository may assume a disassembler on:
/// macOS ships none, and Windows ships none that reads an arm64 ELF. That is
/// why the gate is Linux-only rather than dishonest about the other targets,
/// whose payloads are pinned by the builder contract instead.
Future<String> _objdumpDisassembly(String path) async {
  if (!Platform.isLinux) {
    throw const SttDisassemblyUnavailable('host');
  }
  try {
    final probe = await Process.run('objdump', ['--version']);
    if (probe.exitCode != 0) {
      throw const SttDisassemblyUnavailable('objdump');
    }
    final result = await Process.run('objdump', ['-d', path]);
    if (result.exitCode != 0) {
      throw FormatException('objdump exited ${result.exitCode} for $path');
    }
    return '${result.stdout}';
  } on ProcessException {
    throw const SttDisassemblyUnavailable('objdump');
  }
}

/// Disassembles every shipped library and reports instructions above the
/// baseline the target declares.
///
/// A hash, an architecture header and `ldd` all pass on a `-march=native` build
/// that dies with `SIGILL` on any older CPU: v1.0.22 shipped exactly that, and
/// the fault (`ggml_cpu_init+0x238`, `ILL_ILLOPC`) was in a kernel that the
/// runner's own CPU could execute. Only the instructions themselves answer this
/// question, so the payload is disassembled instead of trusted.
///
/// [disassembler] is the host tool, injectable so the rules can be exercised
/// with a fixture listing on a host that cannot build the target. A missing
/// disassembler is [SttInstructionSetCheck.skipped] — unless the calling lane
/// declares itself the proof lane ([requireDisassembler]), in which case it is
/// a hard problem: a guard that silently skips in CI is not a guard.
Future<SttInstructionSetCheck> checkInstructionSets({
  required SttNativeTarget target,
  required String directory,
  bool requireDisassembler = false,
  SttDisassembler disassembler = _objdumpDisassembly,
}) async {
  if (target.os != SttNativeOs.linux) {
    return SttInstructionSetCheck(
      target: target,
      forbidden: const {},
      evidence: const [],
      skipped: true,
    );
  }

  final evidence = <String>[];
  final forbidden = <String, String>{};
  final problems = <String>[];
  try {
    for (final name in target.requiredLibraries) {
      final file = File('$directory/$name');
      if (!file.existsSync()) {
        evidence.add('native_stt_isa_$name=missing');
        continue;
      }
      final String listing;
      try {
        listing = await disassembler(file.absolute.path);
      } on FormatException {
        problems.add('isa_disassembly_failed:$name');
        evidence.add('native_stt_isa_$name=unreadable');
        continue;
      }
      final match = firstForbiddenInstruction(target.cpu, listing);
      if (match == null) {
        evidence.add('native_stt_isa_$name=ok');
      } else {
        forbidden[name] = match.detail;
        evidence.add('native_stt_isa_$name=${match.evidenceValue}');
      }
    }
  } on SttDisassemblyUnavailable {
    if (requireDisassembler) {
      return SttInstructionSetCheck(
        target: target,
        forbidden: Map.unmodifiable(forbidden),
        evidence: List.unmodifiable(evidence),
        problems: const ['isa_guard_unavailable:objdump'],
      );
    }
    return SttInstructionSetCheck(
      target: target,
      forbidden: Map.unmodifiable(forbidden),
      evidence: List.unmodifiable(evidence),
      skipped: true,
    );
  }
  return SttInstructionSetCheck(
    target: target,
    forbidden: Map.unmodifiable(forbidden),
    evidence: List.unmodifiable(evidence),
    problems: List.unmodifiable(problems),
  );
}

/// One staged runtime directory ready to ship beside a packaged Agent.
class SttRuntimeStage {
  const SttRuntimeStage({
    required this.target,
    required this.directory,
    required this.hashes,
    required this.whisperCppVersion,
  });

  final SttNativeTarget target;

  /// `<stageRoot>/native/<tag>`.
  final String directory;
  final Map<String, String> hashes;
  final String whisperCppVersion;
}

/// Copies exactly the required libraries into `<stageRoot>/native/<tag>/`.
///
/// The copy is an allowlist, never a directory copy: model files and build
/// leftovers (`*.bin`, `ggml-model-*`, markers, logs) can never be bundled with
/// the Agent. An unverified or foreign-architecture runtime is refused.
///
/// The whisper libraries come from `agent/native/<tag>/`; the sherpa-onnx
/// libraries come from the engine package's own resolution (the pub cache), which
/// is why [sherpaSource] is asked for rather than guessed. They are copied into
/// `native/<tag>/sherpa/` with their loader-relative paths preserved.
Future<SttRuntimeStage> stageSttRuntime({
  required Directory nativeRoot,
  required SttNativeTarget target,
  required Directory stageRoot,
  required SttRuntimeManifest manifest,
  required SttRuntimeVerification verification,
  String? sherpaSource,
}) async {
  if (!verification.ok) {
    throw SttRuntimeStageException(
      'refusing to stage an unverified runtime: '
      '${verification.problems.join(', ')}',
    );
  }
  final source = Directory('${nativeRoot.path}/${target.nativeDirectory}');
  final destination = Directory('${stageRoot.path}/native/${target.nativeDirectory}');
  if (destination.existsSync()) destination.deleteSync(recursive: true);
  destination.createSync(recursive: true);
  final hashes = <String, String>{};
  for (final name in target.requiredLibraries) {
    final from = File('${source.path}/$name');
    final to = File('${destination.path}/$name');
    await from.copy(to.path);
    hashes[name] = verification.hashes[name] ?? await sha256OfFile(to);
  }
  if (sherpaEngineAvailable) {
    if (sherpaSource == null || sherpaSource.isEmpty) {
      throw const SttRuntimeStageException(
        'the sherpa engine is part of this build but its libraries were not '
        'found; a packaged runtime must ship them',
      );
    }
    for (final relative in target.sherpaLibraries) {
      final from = File('$sherpaSource/$relative');
      if (!from.existsSync()) {
        throw SttRuntimeStageException(
          'the sherpa engine is missing $relative in $sherpaSource',
        );
      }
      final key = '${target.sherpaNativeSubdirectory}/$relative';
      final to = File(
        '${destination.path}/${target.sherpaNativeSubdirectory}/$relative',
      );
      await to.parent.create(recursive: true);
      await from.copy(to.path);
      hashes[key] = verification.hashes[key] ?? await sha256OfFile(to);
    }
  }
  return SttRuntimeStage(
    target: target,
    directory: destination.path,
    hashes: Map.unmodifiable(hashes),
    whisperCppVersion: manifest.whisperCppVersion,
  );
}

/// Builds the deterministic stage manifest written next to the staged runtime.
///
/// The document carries only values derived from produced bytes: no timestamp,
/// no build host, sorted keys. It is a workflow artifact that a human reviews
/// before any value is copied into `agent/native/checksums.json`.
Map<String, Object?> buildStageManifest({
  required SttRuntimeStage stage,
  required SttRuntimeVerification verification,
  required Map<String, Object?>? archive,
}) {
  final files = <String, Object?>{};
  final names = stage.hashes.keys.toList()..sort();
  for (final name in names) {
    files[name] = {
      'sha256': stage.hashes[name],
      'size': File('${stage.directory}/$name').lengthSync(),
    };
  }
  return {
    'schema': 1,
    'target': stage.target.tag,
    'native_directory': stage.target.nativeDirectory,
    'whisper_cpp_version': stage.whisperCppVersion,
    'pin_state': verification.pinState.name,
    'pinned': verification.pinned,
    'files': files,
    'archive': ?archive,
  };
}

/// Writes [manifest] as canonical, newline-terminated JSON.
///
/// Key order comes from the insertion order [buildStageManifest] fixes, so the
/// document is byte-stable across runs.
Future<File> writeStageManifest({
  required Directory stageRoot,
  required SttNativeTarget target,
  required Map<String, Object?> manifest,
}) async {
  final file = File('${stageRoot.path}/stt-runtime-${target.tag}.json');
  await file.parent.create(recursive: true);
  await file.writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
    flush: true,
  );
  return file;
}

/// Thrown when staging refuses an unverified runtime.
class SttRuntimeStageException implements Exception {
  const SttRuntimeStageException(this.message);

  final String message;

  @override
  String toString() => 'SttRuntimeStageException: $message';
}

/// Streaming sha256 of [file].
Future<String> sha256OfFile(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}

/// sha256 of [file], read in one pass.
///
/// Used inside the verification closure, where an await would force the whole
/// check to be async per file for no benefit: the largest library here is tens
/// of megabytes.
String sha256OfFileSync(File file) =>
    sha256.convert(file.readAsBytesSync()).toString();

/// Compares dotted versions such as `12.0` and `10.15.7`.
int compareVersions(String a, String b) {
  final left = a.split('.').map(_versionPart).toList(growable: false);
  final right = b.split('.').map(_versionPart).toList(growable: false);
  final length = left.length > right.length ? left.length : right.length;
  for (var index = 0; index < length; index++) {
    final l = index < left.length ? left[index] : 0;
    final r = index < right.length ? right[index] : 0;
    if (l != r) return l < r ? -1 : 1;
  }
  return 0;
}

int _versionPart(String value) => int.tryParse(value) ?? 0;

/// Arguments the tool hands to `tool/build_whispercpp.sh`.
///
/// The script takes the **tag-style** architecture (`x64` / `arm64`) and maps it
/// to the CMake spelling itself, so this must never forward
/// [SttNativeTarget.cmakeArchitecture]: passing `x86_64` used to fail the
/// script's own architecture check and left Intel unable to build at all. The
/// deployment target is macOS-only, so Linux and Windows get exactly four
/// arguments.
List<String> sttPosixBuilderArguments({
  required SttNativeTarget target,
  required String whisperSource,
  required String outputDirectory,
}) {
  return <String>[
    'tool/build_whispercpp.sh',
    whisperSource,
    outputDirectory,
    target.cpuName,
    if (target.macosDeploymentTarget != null) target.macosDeploymentTarget!,
  ];
}

/// Arguments the tool hands to `tool/build_whispercpp.ps1`.
///
/// `-Arch` takes the same tag-style value (`x64` / `arm64`) the POSIX script
/// takes, and the script validates it against the host CPU.
List<String> sttWindowsBuilderArguments({
  required SttNativeTarget target,
  required String whisperSource,
  required String outputDirectory,
}) {
  return <String>[
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    'tool/build_whispercpp.ps1',
    whisperSource,
    outputDirectory,
    '-Arch',
    target.cpuName,
  ];
}

/// The `GGML_NATIVE` value a target's CMake cache must record.
///
/// Both builders configure `-DGGML_NATIVE=OFF` because MSVC has no portable
/// ggml mode on ARM at all: ggml aborts that configure with "use clang for
/// `GGML_CPU_ARM_ARCH`". `windows-arm64` is therefore the single target that
/// keeps ggml's native default, and no lane produces it.
String sttRequiredGgmlNative(SttNativeTarget target) =>
    target.os == SttNativeOs.windows && target.cpu == SttNativeCpu.arm64
    ? 'ON'
    : 'OFF';

/// Why [cache] does not record the portable `GGML_NATIVE` baseline, or null
/// when it does.
///
/// The builder passes `-DGGML_NATIVE=...` to CMake, so the value CMake writes
/// back is the only proof that the flag reached ggml's configure. A
/// PowerShell argument-parsing defect shipped v1.0.23 with the **literal**
/// `GGML_NATIVE:BOOL=$ggmlNative` recorded in `CMakeCache.txt`: CMake read the
/// non-empty string as truthy, ggml re-entered its native path, and the
/// published `ggml-cpu.dll` required AVX-512 on a target whose declared floor is
/// AVX2. The same check therefore rejects a missing line, a literal value, and
/// any spelling other than the required one, before anything is staged or
/// published.
///
/// Pure over the cache text so the rule is testable on a host that cannot build
/// the target at all; the builder script enforces the same contract immediately
/// so a direct invocation fails there too.
String? sttGgmlNativeCacheProblem({
  required SttNativeTarget target,
  required String cache,
}) {
  final required = sttRequiredGgmlNative(target);
  final pattern = RegExp(r'^GGML_NATIVE:BOOL=(.*)$', multiLine: true);
  final match = pattern.firstMatch(cache);
  if (match == null) {
    return 'CMakeCache.txt does not record GGML_NATIVE at all';
  }
  final recorded = match.group(1)!.trim();
  if (recorded == required) return null;
  if (recorded == r'$ggmlNative') {
    return 'CMakeCache.txt records the literal \$ggmlNative instead of $required: '
        'the flag never reached ggml';
  }
  return 'CMakeCache.txt records GGML_NATIVE=$recorded, but ${target.tag} '
      'requires exactly $required';
}

/// One archive download request for the binary-only fallback.
class SttArchiveRequest {
  const SttArchiveRequest({
    required this.url,
    required this.fileName,
    required this.sha256,
  });

  final String url;
  final String fileName;

  /// Pinned `_archive` hash the downloaded bytes must match.
  final String sha256;
}

/// Resolves exactly one archive URL and file name for the download fallback.
///
/// The published artifact carries the **release** version
/// (`sanad-agent-runtime-<release>-<platform>-<arch>.tar.gz`), which the tool
/// cannot infer from the whisper.cpp version, so a caller passes either the
/// published asset URL (preferred) or an explicit name beside a base URL. The
/// whisper-version default stays only for a locally produced archive.
///
/// Returns null when the request cannot be formed safely: no pinned `_archive`
/// hash, no location, a name that is not a plain `*.tar.gz` file, or a URL that
/// is not HTTPS. A null result is a hard failure at the call site — there is no
/// unverified or cleartext fallback.
SttArchiveRequest? sttArchiveRequest({
  required SttNativeTarget target,
  required SttRuntimeManifest manifest,
  required String whisperVersion,
  String? baseUrl,
  String? archiveName,
  String? archiveUrl,
}) {
  final pin = manifest.archiveHashFor(target);
  if (pin == null) return null;
  final explicitUrl = archiveUrl?.trim() ?? '';
  final location = baseUrl?.trim() ?? '';
  final String fileName;
  final String url;
  if (explicitUrl.isNotEmpty) {
    final parsed = Uri.tryParse(explicitUrl);
    if (parsed == null || !parsed.hasScheme || parsed.pathSegments.isEmpty) {
      return null;
    }
    fileName = parsed.pathSegments.last;
    url = explicitUrl;
  } else {
    final explicitName = archiveName?.trim() ?? '';
    fileName = explicitName.isNotEmpty
        ? explicitName
        : 'sanad-stt-${target.tag}-v$whisperVersion.tar.gz';
    if (location.isEmpty) return null;
    url = '${location.replaceAll(RegExp(r'/$'), '')}/$fileName';
  }
  if (!fileName.endsWith('.tar.gz') || fileName.contains('/')) return null;
  // A product binary is only ever fetched over HTTPS with a pinned hash. Local
  // `file://` fixtures belong to the injected installer harness, which has its
  // own explicit test-only seam, not to the product download path.
  final resolved = Uri.tryParse(url);
  if (resolved == null ||
      resolved.scheme != 'https' ||
      resolved.host.isEmpty) {
    return null;
  }
  return SttArchiveRequest(url: url, fileName: fileName, sha256: pin);
}
