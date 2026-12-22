part of '../../sanad_dev_cli.dart';

/// Ensures a Flutter package's generated localizations match its own sources.
///
/// Only a package with an `l10n.yaml` needs it. Nothing is generated when the
/// base output and every ARB locale output exist and are at least as new as the
/// newest input (`l10n.yaml` or an ARB); otherwise `fvm flutter gen-l10n` runs
/// in this package directory, so only this checkout's sources are used and
/// never another worktree's generated copy.
///
/// A failed generation, or one that leaves an expected file missing, is a
/// state error carrying the command's bounded output tail: a Client test must
/// fail fast instead of compiling for minutes after a queue wait on a file the
/// runner could have produced. Returns nothing because the caller has no
/// decision to make.
Future<void> _ensureFlutterTestLocalizations({
  required String packageDirectory,
  required String fvm,
}) async {
  final configFile = File(p.join(packageDirectory, 'l10n.yaml'));
  if (!await configFile.exists()) return;
  final String config;
  try {
    config = await configFile.readAsString();
  } on FileSystemException catch (error) {
    throw SharedTestRunnerException(
      'Could not read ${configFile.path}: ${error.message}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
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

  final arbDirectory = _localizationPath(
    packageDirectory,
    option('arb-dir') ?? 'lib/l10n',
  );
  final outputDirectory = _localizationPath(
    packageDirectory,
    option('output-dir') ?? option('arb-dir') ?? 'lib/l10n',
  );
  if (arbDirectory == null || outputDirectory == null) {
    throw SharedTestRunnerException(
      'l10n.yaml paths must stay inside $packageDirectory',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  final outputStem = p.basenameWithoutExtension(
    option('output-localization-file') ?? 'app_localizations.dart',
  );

  final inputs = <File>[configFile];
  final locales = <String>{};
  final arbDir = Directory(arbDirectory);
  if (await arbDir.exists()) {
    await for (final entity in arbDir.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.arb')) continue;
      inputs.add(entity);
      // app_en.arb is the `en` locale output; a multi-part locale keeps its
      // full suffix (app_en_US.arb -> en_US).
      locales.add(p.basenameWithoutExtension(entity.path).split('_').skip(1).join('_'));
    }
  }
  final expected = <File>[
    File(p.join(outputDirectory, '$outputStem.dart')),
    for (final locale in locales)
      File(p.join(outputDirectory, '${outputStem}_$locale.dart')),
  ];
  var newestInput = DateTime.fromMillisecondsSinceEpoch(0);
  for (final input in inputs) {
    final modified = (await input.stat()).modified;
    if (modified.isAfter(newestInput)) newestInput = modified;
  }
  var stale = false;
  for (final output in expected) {
    if (!await output.exists() ||
        (await output.stat()).modified.isBefore(newestInput)) {
      stale = true;
      break;
    }
  }
  if (!stale) return;

  final result = await Process.run(
    fvm,
    ['flutter', 'gen-l10n'],
    workingDirectory: packageDirectory,
  );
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
  for (final output in expected) {
    if (!await output.exists()) {
      throw SharedTestRunnerException(
        'Localization generation left ${output.path} missing',
        exitStatus: sharedTestRunnerStateErrorExit,
      );
    }
  }
}

/// [path] resolved under [packageDirectory], or null when it escapes it.
///
/// The generated files are compiled as this package's own sources, so a
/// configured absolute or traversing path is refused instead of silently
/// reading another checkout.
String? _localizationPath(String packageDirectory, String path) {
  final root = p.normalize(p.absolute(packageDirectory));
  final resolved = p.isAbsolute(path)
      ? p.normalize(path)
      : p.normalize(p.join(root, path));
  return p.isWithin(root, resolved) ? resolved : null;
}
