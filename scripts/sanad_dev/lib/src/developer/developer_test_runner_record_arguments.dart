part of '../../sanad_dev_cli.dart';

/// Bounded test arguments for a run record: package-relative paths only,
/// never environment values, at most [sharedTestRunnerRecordTestsLimit] chars.
String sharedTestRunnerRecordTests({
  required String packageDirectory,
  required List<String> arguments,
}) {
  String canonical(String path) {
    final absolute = p.normalize(p.absolute(path));
    try {
      return Directory(absolute).resolveSymbolicLinksSync();
    } on FileSystemException {
      try {
        final parent = Directory(
          p.dirname(absolute),
        ).resolveSymbolicLinksSync();
        return p.join(parent, p.basename(absolute));
      } on FileSystemException {
        return absolute;
      }
    }
  }

  final packagePath = canonical(packageDirectory);
  final parts = <String>[];
  for (final argument in arguments) {
    if (argument.startsWith('-')) {
      parts.add(argument);
      continue;
    }
    if (p.isAbsolute(argument)) {
      final relative = p.relative(
        canonical(argument),
        from: packagePath,
      );
      parts.add(
        relative.isEmpty
            ? '.'
            : relative.startsWith('..')
                ? p.basename(canonical(argument))
                : relative,
      );
    } else {
      parts.add(argument);
    }
  }
  final joined = parts.join(' ');
  return joined.length <= sharedTestRunnerRecordTestsLimit
      ? joined
      : joined.substring(0, sharedTestRunnerRecordTestsLimit);
}
