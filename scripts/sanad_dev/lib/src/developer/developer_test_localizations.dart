part of '../../sanad_dev_cli.dart';

/// Ensures a Flutter package's generated localizations match its own sources.
///
/// Only a package with an `l10n.yaml` needs it. Nothing is generated when
/// every generated output exists and is at least as new as every input
/// (`l10n.yaml` and the ARB files); otherwise `fvm flutter gen-l10n` runs in
/// this package directory, so only the current checkout's sources are used and
/// never another worktree's generated copy. Returns true when it generated.
///
/// A failed generation is a state error carrying the command's bounded output
/// tail: a Client test must fail fast instead of compiling for minutes after
/// a queue wait on a file the runner could have produced.
Future<bool> ensureFlutterTestLocalizations({
  required String packageDirectory,
  required String fvm,
  Future<ProcessResult> Function(List<String> command, String workingDirectory)?
  runProcess,
}) async {
  final configFile = File(p.join(packageDirectory, 'l10n.yaml'));
  if (!await configFile.exists()) return false;
  final String config;
  try {
    config = await configFile.readAsString();
  } on FileSystemException {
    return false;
  }
  // Flat `key: value` lines only; Flutter's l10n.yaml has no nesting here.
  String? option(String key) {
    final match = RegExp(
      '^\\s*$key\\s*:\\s*(.+?)\\s*\$',
      multiLine: true,
    ).firstMatch(config);
    final value = match?.group(1);
    if (value == null) return null;
    return value.replaceAll(RegExp(r'''^["']|["']$'''), '');
  }

  final arbDirectory = p.join(
    packageDirectory,
    option('arb-dir') ?? 'lib/l10n',
  );
  final outputDirectory = p.join(
    packageDirectory,
    option('output-dir') ?? option('arb-dir') ?? 'lib/l10n',
  );
  final outputStem = p.basenameWithoutExtension(
    option('output-localization-file') ?? 'app_localizations.dart',
  );

  final inputs = <File>[configFile];
  final arbDir = Directory(arbDirectory);
  if (await arbDir.exists()) {
    await for (final entity in arbDir.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.arb')) inputs.add(entity);
    }
  }
  final outputs = <File>[];
  final outputDir = Directory(outputDirectory);
  if (await outputDir.exists()) {
    await for (final entity in outputDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name == '$outputStem.dart' ||
          (name.startsWith('${outputStem}_') && name.endsWith('.dart'))) {
        outputs.add(entity);
      }
    }
  }

  var stale = outputs.isEmpty;
  if (!stale) {
    var newestInput = DateTime.fromMillisecondsSinceEpoch(0);
    for (final input in inputs) {
      final modified = (await input.stat()).modified;
      if (modified.isAfter(newestInput)) newestInput = modified;
    }
    for (final output in outputs) {
      if ((await output.stat()).modified.isBefore(newestInput)) {
        stale = true;
        break;
      }
    }
  }
  if (!stale) return false;

  final execute =
      runProcess ??
      (List<String> command, String workingDirectory) => Process.run(
        command.first,
        command.sublist(1),
        workingDirectory: workingDirectory,
      );
  final result = await execute([fvm, 'flutter', 'gen-l10n'], packageDirectory);
  if (result.exitCode != 0) {
    final lines = '${result.stdout}\n${result.stderr}'
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    final tail = lines.length <= 3
        ? lines.join(' | ')
        : lines.sublist(lines.length - 3).join(' | ');
    throw SharedTestRunnerException(
      'Localization generation failed (fvm flutter gen-l10n exit '
      '${result.exitCode}) in $packageDirectory: $tail',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  return true;
}
