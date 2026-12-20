part of '../../sanad_dev_cli.dart';

/// Command form selected by `sanad-dev test` argument parsing.
enum SharedTestRunnerCommandKind { usage, settings, run }

class SharedTestRunnerArguments {
  const SharedTestRunnerArguments({
    required this.kind,
    this.printOnly = false,
    this.queueOn,
    this.limit,
    this.testArguments = const [],
    this.help = false,
  });

  final SharedTestRunnerCommandKind kind;
  final bool printOnly;
  final bool? queueOn;
  final int? limit;
  final List<String> testArguments;
  final bool help;
}

/// Parses the two command forms of `sanad-dev test`.
///
/// A settings command (`--queue [on|off]`, `--limit N`) changes or prints
/// machine settings and exits. A test command (`[--] <test args...>`) reads
/// those settings and never changes or overrides them; runner options before
/// `--` are rejected on a test invocation and `--` passes everything after it
/// verbatim.
SharedTestRunnerArguments parseSharedTestRunnerArguments(List<String> args) {
  if (args.length == 1 && (args.first == '-h' || args.first == '--help')) {
    return const SharedTestRunnerArguments(
      kind: SharedTestRunnerCommandKind.usage,
      help: true,
    );
  }
  var printQueue = false;
  bool? queueOn;
  int? limit;
  var hasSettingsOption = false;
  final testArguments = <String>[];
  var afterSeparator = false;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (afterSeparator) {
      testArguments.add(arg);
      continue;
    }
    if (arg == '--') {
      afterSeparator = true;
      continue;
    }
    if (arg == '--queue' || arg.startsWith('--queue=')) {
      hasSettingsOption = true;
      String? value;
      if (arg.startsWith('--queue=')) {
        value = arg.substring('--queue='.length);
      } else if (i + 1 < args.length &&
          (args[i + 1] == 'on' || args[i + 1] == 'off')) {
        value = args[++i];
      }
      if (value == null) {
        printQueue = true;
      } else if (value == 'on' || value == 'off') {
        queueOn = value == 'on';
      } else {
        throw const SharedTestRunnerException(
          '--queue accepts on or off.',
          exitStatus: sharedTestRunnerUsageExit,
        );
      }
      continue;
    }
    if (arg == '--limit' || arg.startsWith('--limit=')) {
      hasSettingsOption = true;
      String? value;
      if (arg.startsWith('--limit=')) {
        value = arg.substring('--limit='.length);
      } else if (i + 1 < args.length) {
        value = args[++i];
      }
      final parsed = int.tryParse(value ?? '');
      if (parsed == null || parsed < 1) {
        throw const SharedTestRunnerException(
          '--limit requires a positive integer.',
          exitStatus: sharedTestRunnerUsageExit,
        );
      }
      limit = parsed;
      continue;
    }
    testArguments.add(arg);
  }
  if (hasSettingsOption) {
    if (testArguments.isNotEmpty) {
      throw const SharedTestRunnerException(
        'Runner options (--queue, --limit) are settings only and cannot be '
        'combined with test arguments or override a stored limit; put -- '
        'before test arguments that look like runner options.',
        exitStatus: sharedTestRunnerUsageExit,
      );
    }
    if (printQueue && (queueOn != null || limit != null)) {
      throw const SharedTestRunnerException(
        'Bare --queue prints the settings and cannot be combined with other '
        'settings changes.',
        exitStatus: sharedTestRunnerUsageExit,
      );
    }
    return SharedTestRunnerArguments(
      kind: SharedTestRunnerCommandKind.settings,
      printOnly: printQueue && queueOn == null && limit == null,
      queueOn: queueOn,
      limit: limit,
    );
  }
  if (testArguments.isEmpty) {
    throw const SharedTestRunnerException(
      'sanad-dev test requires test arguments; run sanad-dev test --help.',
      exitStatus: sharedTestRunnerUsageExit,
    );
  }
  return SharedTestRunnerArguments(
    kind: SharedTestRunnerCommandKind.run,
    testArguments: List<String>.unmodifiable(testArguments),
  );
}

/// Package command selected for the caller directory.
class SharedTestRunnerPackage {
  const SharedTestRunnerPackage({
    required this.directory,
    required this.kind,
    required this.flutter,
  });

  final String directory;
  final String kind;
  final bool flutter;

  List<String> commandFor(Iterable<String> testArguments) => [
    flutter ? 'flutter' : 'dart',
    'test',
    ...testArguments,
  ];
}

/// Resolves `client/` to Flutter and the listed Dart packages to `dart test`.
SharedTestRunnerPackage resolveSharedTestRunnerPackage({
  required String callerDirectory,
  required String workspaceRoot,
  bool? isWindows,
}) {
  if (isWindows ?? Platform.isWindows) {
    throw const SharedTestRunnerException(
      'sanad-dev test is POSIX-only and is not supported on Windows.',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
  String canonical(String path) {
    final absolute = p.normalize(p.absolute(path));
    try {
      return Directory(absolute).resolveSymbolicLinksSync();
    } on Object {
      return absolute;
    }
  }

  final caller = canonical(callerDirectory);
  final root = canonical(workspaceRoot);
  if (!p.equals(caller, root) && !p.isWithin(root, caller)) {
    throw const SharedTestRunnerException(
      'sanad-dev test must run inside the workspace Git repository.',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
  String? packageDirectory;
  var current = caller;
  while (true) {
    if (File(p.join(current, 'pubspec.yaml')).existsSync()) {
      packageDirectory = current;
      break;
    }
    if (p.equals(current, root)) break;
    final parent = p.dirname(current);
    if (p.equals(parent, current)) break;
    current = parent;
  }
  if (packageDirectory == null) {
    throw const SharedTestRunnerException(
      'sanad-dev test could not find a supported package (client, agent, '
      'scripts/sanad_dev, scripts/workflow_guards, release/contract, '
      'shared/*) above the caller directory.',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
  final relative = p
      .relative(packageDirectory, from: root)
      .split(Platform.pathSeparator)
      .join('/');
  final segments = relative.split('/');
  if (relative == 'client') {
    return SharedTestRunnerPackage(
      directory: packageDirectory,
      kind: 'flutter',
      flutter: true,
    );
  }
  const dartPackages = {
    'agent',
    'scripts/sanad_dev',
    'scripts/workflow_guards',
    'release/contract',
  };
  final isShared = segments.length == 2 && segments.first == 'shared';
  if (dartPackages.contains(relative) || isShared) {
    return SharedTestRunnerPackage(
      directory: packageDirectory,
      kind: 'dart',
      flutter: false,
    );
  }
  throw SharedTestRunnerException(
    'sanad-dev test does not support the package "$relative".',
    exitStatus: sharedTestRunnerUnsupportedExit,
  );
}

/// Resolves the FVM entry point: weak-when-inherited from the wrapper, else
/// `fvm` if it is executable on `PATH`.
String? resolveSharedTestRunnerFvm({
  required Map<String, String> environment,
  required bool Function(String path) isExecutable,
}) {
  final inherited = environment[nativeSttFvmEnvironmentVariable]?.trim();
  if (inherited != null && inherited.isNotEmpty) {
    if (inherited.contains(Platform.pathSeparator) &&
        !isExecutable(inherited)) {
      return null;
    }
    return inherited;
  }
  final pathValue = environment['PATH'] ?? '';
  for (final entry in pathValue.split(':')) {
    if (entry.isEmpty) continue;
    final candidate = p.join(entry, 'fvm');
    if (isExecutable(candidate)) return candidate;
  }
  return null;
}

bool _sharedTestRunnerIsExecutable(String path) {
  try {
    final stat = FileStat.statSync(path);
    if (stat.type != FileSystemEntityType.file) return false;
    return (stat.mode & 0x49) != 0;
  } on Object {
    return false;
  }
}

