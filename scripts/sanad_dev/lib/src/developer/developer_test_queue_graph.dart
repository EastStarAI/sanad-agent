part of '../../sanad_dev_cli.dart';

/// Graphify release the queue accepts; T19 pins the same exact line.
const testQueueGraphifyVersionLine = 'graphify 0.9.131';

/// Upper bound for one queue graph refresh across every child phase.
const testQueueGraphRebuildTimeout = Duration(minutes: 5);

/// Serializes graph rebuilds across queue workers and worktrees.
const testQueueGraphRebuildLockName = 'graph-rebuild.lock';

/// Reads `built_at_commit` from the tail of [graphPath] without parsing the
/// whole graph; null when the file or the field is missing.
Future<String?> readGraphBuiltAtCommit(String graphPath) async {
  final file = File(graphPath);
  if (!await file.exists()) return null;
  const window = 64 * 1024;
  final length = await file.length();
  if (length == 0) return null;
  final start = length > window ? length - window : 0;
  final handle = await file.open();
  try {
    await handle.setPosition(start);
    final bytes = await handle.read(length - start);
    final text = utf8.decode(bytes, allowMalformed: true);
    String? stamp;
    for (final match in RegExp(
      r'"built_at_commit"\s*:\s*"([^"]*)"',
    ).allMatches(text)) {
      stamp = match.group(1);
    }
    return stamp;
  } finally {
    await handle.close();
  }
}

/// Rewrites T19's single `built_at_commit` value.
///
/// The patch is byte-accurate: the tail is searched as bytes for the ASCII
/// field name, the existing value must equal [from] byte for byte, and the
/// bytes after the closing quote must keep the JSON structure intact. Both
/// commits are full hashes, so only those bytes change; the patched file is
/// written beside the original and renamed over it. Returns false when the
/// patch could not be applied or verified.
Future<bool> updateGraphBuiltAtCommit({
  required String graphPath,
  required String from,
  required String to,
}) async {
  if (from.length != to.length || from.isEmpty) return false;
  final file = File(graphPath);
  if (!await file.exists()) return false;
  final bytes = await file.readAsBytes();
  if (bytes.isEmpty) return false;
  final needle = ascii.encode('"built_at_commit"');
  final field = _lastIndexOfBytes(bytes, needle);
  if (field < 0) return false;
  var index = field + needle.length;
  bool skipSpace() {
    while (index < bytes.length && _isJsonSpace(bytes[index])) {
      index++;
    }
    return index < bytes.length;
  }

  if (!skipSpace() || bytes[index] != _jsonColon) return false;
  index++;
  if (!skipSpace() || bytes[index] != _jsonQuote) return false;
  final valueStart = index + 1;
  final valueEnd = valueStart + from.length;
  if (valueEnd >= bytes.length || bytes[valueEnd] != _jsonQuote) return false;
  if (!_bytesEqual(bytes, valueStart, ascii.encode(from))) return false;
  var after = valueEnd + 1;
  while (after < bytes.length && _isJsonSpace(bytes[after])) {
    after++;
  }
  if (after < bytes.length &&
      bytes[after] != _jsonComma &&
      bytes[after] != _jsonCloseBrace) {
    return false;
  }
  final patched = Uint8List.fromList(bytes);
  patched.setRange(valueStart, valueEnd, ascii.encode(to));
  final temp = File('$graphPath.patching');
  try {
    await temp.writeAsBytes(patched, flush: true);
    await temp.rename(graphPath);
  } on FileSystemException {
    try {
      await temp.delete();
    } on FileSystemException {
      // Scratch copy already gone.
    }
    return false;
  }
  return await readGraphBuiltAtCommit(graphPath) == to;
}

const _jsonColon = 0x3a;
const _jsonComma = 0x2c;
const _jsonQuote = 0x22;
const _jsonCloseBrace = 0x7d;

bool _isJsonSpace(int byte) =>
    byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d;

int _lastIndexOfBytes(List<int> haystack, List<int> needle) {
  for (var start = haystack.length - needle.length; start >= 0; start--) {
    var matched = true;
    for (var offset = 0; offset < needle.length; offset++) {
      if (haystack[start + offset] != needle[offset]) {
        matched = false;
        break;
      }
    }
    if (matched) return start;
  }
  return -1;
}

bool _bytesEqual(List<int> bytes, int start, List<int> expected) {
  if (start + expected.length > bytes.length) return false;
  for (var offset = 0; offset < expected.length; offset++) {
    if (bytes[start + offset] != expected[offset]) return false;
  }
  return true;
}

/// True when [relativePath] can change the code-only graph Graphify builds.
///
/// Mirrors the pinned detector's code extensions and package manifests, and
/// treats an unknown extension or extensionless path conservatively as code so
/// certification never passes over an uninspected change.
bool testQueueGraphPathAffectsCodeGraph(String relativePath) {
  final base = p.basename(relativePath).toLowerCase();
  if (testQueueGraphifyPackageManifests.contains(base)) return true;
  final ext = p.extension(base);
  if (ext.isEmpty) return true;
  if (testQueueGraphifyCodeExtensions.contains(ext)) return true;
  if (testQueueGraphifyDocExtensions.contains(ext)) return false;
  if (testQueueGraphifyAssetExtensions.contains(ext)) return false;
  return true;
}

/// Pinned Graphify 0.9.131 code extensions (from `graphify/detect.py`).
const testQueueGraphifyCodeExtensions = <String>{
  '.py',
  '.ts',
  '.tsx',
  '.mts',
  '.cts',
  '.js',
  '.jsx',
  '.mjs',
  '.cjs',
  '.ejs',
  '.ets',
  '.go',
  '.rs',
  '.vb',
  '.liquid',
  '.css',
  '.cbl',
  '.cob',
  '.cobol',
  '.cpy',
  '.java',
  '.groovy',
  '.gradle',
  '.cpp',
  '.cc',
  '.cxx',
  '.c',
  '.h',
  '.hpp',
  '.cu',
  '.cuh',
  '.metal',
  '.ino',
  '.rb',
  '.rake',
  '.swift',
  '.kt',
  '.kts',
  '.cs',
  '.scala',
  '.php',
  '.lua',
  '.luau',
  '.toc',
  '.zig',
  '.ps1',
  '.psm1',
  '.psd1',
  '.ex',
  '.exs',
  '.m',
  '.mm',
  '.ml',
  '.mli',
  '.jl',
  '.vue',
  '.svelte',
  '.astro',
  '.dart',
  '.v',
  '.sv',
  '.svh',
  '.vh',
  '.sql',
  '.r',
  '.f',
  '.F',
  '.f90',
  '.F90',
  '.f95',
  '.F95',
  '.f03',
  '.F03',
  '.f08',
  '.F08',
  '.pas',
  '.pp',
  '.dpr',
  '.dpk',
  '.lpr',
  '.inc',
  '.dfm',
  '.lfm',
  '.lpk',
  '.sh',
  '.bash',
  '.json',
  '.yaml',
  '.yml',
  '.tf',
  '.tfvars',
  '.hcl',
  '.dm',
  '.dme',
  '.dmi',
  '.dmm',
  '.dmf',
  '.sln',
  '.slnx',
  '.csproj',
  '.fsproj',
  '.vbproj',
  '.xaml',
  '.razor',
  '.cshtml',
  '.cls',
  '.trigger',
  '.lisp',
  '.cl',
  '.lsp',
  '.asd',
  '.robot',
  '.resource',
  '.sol',
  '.erl',
  '.hrl',
  '.escript',
};

/// Pinned Graphify package manifests treated as code.
const testQueueGraphifyPackageManifests = <String>{
  'apm.yml',
  'apm.yaml',
  'pyproject.toml',
  'cargo.toml',
  'go.mod',
  'pom.xml',
};

/// Pinned Graphify document extensions (not part of a code-only graph).
const testQueueGraphifyDocExtensions = <String>{
  '.md',
  '.mdx',
  '.qmd',
  '.skill',
  '.txt',
  '.rst',
  '.html',
  '.j2',
  '.jinja',
  '.jinja2',
  '.tpl',
};

/// Pinned Graphify non-code asset extensions.
const testQueueGraphifyAssetExtensions = <String>{
  '.pdf',
  '.docx',
  '.xlsx',
  '.png',
  '.jpg',
  '.jpeg',
  '.gif',
  '.webp',
  '.svg',
  '.mp4',
  '.mov',
  '.webm',
  '.mkv',
  '.avi',
  '.m4v',
  '.mp3',
  '.wav',
  '.m4a',
  '.ogg',
};

/// Outcome of inspecting `<worktree>/graphify-out` without following links.
class TestQueueGraphOutputTree {
  const TestQueueGraphOutputTree({
    this.hasGraph = false,
    this.refusal,
    this.markerOutside = false,
  });

  final bool hasGraph;
  final String? refusal;
  final bool markerOutside;

  bool get safe => refusal == null && !markerOutside;
}

/// Validates the complete output tree, under the rebuild lock, before invoking
/// Graphify. Any symlink, non-regular entry, redirected marker, missing
/// manifest, or partial bootstrap destination refuses the refresh.
Future<TestQueueGraphOutputTree> inspectTestQueueGraphOutputTree(
  String worktree,
) async {
  final graphDir = p.join(worktree, 'graphify-out');
  final dirType = FileSystemEntity.typeSync(graphDir, followLinks: false);
  if (dirType == FileSystemEntityType.notFound) {
    return const TestQueueGraphOutputTree();
  }
  if (dirType == FileSystemEntityType.link) {
    return const TestQueueGraphOutputTree(
      refusal: 'graphify-out is a symbolic link',
    );
  }
  if (dirType != FileSystemEntityType.directory) {
    return const TestQueueGraphOutputTree(
      refusal: 'graphify-out is not a real directory',
    );
  }
  final worktreeReal = await Directory(worktree).resolveSymbolicLinks();
  final stack = <String>[graphDir];
  var hasGraph = false;
  var hasManifest = false;
  while (stack.isNotEmpty) {
    final current = stack.removeLast();
    final List<FileSystemEntity> entries;
    try {
      entries = await Directory(current).list(followLinks: false).toList();
    } on FileSystemException catch (error) {
      return TestQueueGraphOutputTree(
        refusal: 'graphify-out cannot be listed: ${error.osError?.message}',
      );
    }
    if (entries.isEmpty && current == graphDir) continue;
    for (final entity in entries) {
      final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
      if (type == FileSystemEntityType.link) {
        final rel = p.relative(entity.path, from: graphDir);
        return TestQueueGraphOutputTree(
          refusal: 'graphify-out/$rel is a symbolic link',
        );
      }
      if (type == FileSystemEntityType.directory) {
        stack.add(entity.path);
        continue;
      }
      if (type != FileSystemEntityType.file) {
        final rel = p.relative(entity.path, from: graphDir);
        return TestQueueGraphOutputTree(
          refusal: 'graphify-out/$rel is not a regular file or directory',
        );
      }
      final top = p.dirname(p.normalize(entity.path)) == p.normalize(graphDir);
      if (top) {
        final name = p.basename(entity.path);
        if (name == 'graph.json') hasGraph = true;
        if (name == 'manifest.json') hasManifest = true;
        if (name == '.graphify_root') {
          final outside = await _graphRootMarkerOutside(
            File(entity.path),
            worktreeReal,
          );
          if (outside) {
            return const TestQueueGraphOutputTree(markerOutside: true);
          }
        }
        if (name == 'graph.json' || name == 'manifest.json') {
          final resolved = await File(entity.path).resolveSymbolicLinks();
          if (!p.isWithin(worktreeReal, resolved)) {
            return const TestQueueGraphOutputTree(
              refusal: 'graphify-out metadata resolves outside the checkout',
            );
          }
        }
      }
    }
  }
  if (hasGraph && !hasManifest) {
    return const TestQueueGraphOutputTree(
      hasGraph: true,
      refusal: 'graphify-out has graph.json but no manifest.json',
    );
  }
  if (!hasGraph) {
    final existing = await Directory(
      graphDir,
    ).list(followLinks: false).toList();
    if (existing.isNotEmpty) {
      return const TestQueueGraphOutputTree(
        refusal:
            'partial bootstrap destination: graphify-out exists without '
            'graph.json',
      );
    }
  }
  return TestQueueGraphOutputTree(hasGraph: hasGraph);
}

/// True when an existing `.graphify_root` marker points outside [worktreeReal].
Future<bool> _graphRootMarkerOutside(File marker, String worktreeReal) async {
  String text;
  try {
    text = (await marker.readAsString()).trim();
  } on FileSystemException {
    return true;
  }
  if (text.isEmpty) return false;
  final target = p.isAbsolute(text)
      ? p.normalize(text)
      : p.normalize(p.join(worktreeReal, text));
  return !(target == worktreeReal || p.isWithin(worktreeReal, target));
}

class _GraphGitResult {
  const _GraphGitResult(this.exitCode, this.stdout);

  final int exitCode;
  final String stdout;
}

Future<_GraphGitResult> _runGraphGit(
  String directory,
  List<String> arguments,
  Map<String, String> environment, {
  Duration? timeout,
}) async {
  if (timeout != null && timeout == Duration.zero) {
    return const _GraphGitResult(-1, 'refresh deadline expired');
  }
  final Process process;
  try {
    process = await Process.start(
      '/usr/bin/git',
      ['-C', directory, ...arguments],
      environment: environment,
      includeParentEnvironment: false,
    );
  } on ProcessException catch (error) {
    return _GraphGitResult(-1, error.message);
  }
  final stdoutText = StringBuffer();
  final drained = Future.wait([
    process.stdout.transform(utf8.decoder).forEach(stdoutText.write),
    process.stderr.transform(utf8.decoder).drain<void>(),
  ]);
  final exit = timeout == null
      ? process.exitCode
      : process.exitCode.timeout(
          timeout,
          onTimeout: () async {
            process.kill(ProcessSignal.sigkill);
            return process.exitCode;
          },
        );
  final exitCode = await exit;
  try {
    await drained.timeout(const Duration(seconds: 2));
  } on TimeoutException {
    // A descendant may still hold the pipes; the exit status is already known.
  }
  return _GraphGitResult(exitCode, stdoutText.toString().trim());
}

/// Revalidates, under the rebuild lock and immediately before invoking the
/// tool, that [worktree] is still this queue repository's checkout of
/// [targetBranch] at [targetSha]. Returns a refusal reason or null.
Future<String?> revalidateTestQueueGraphCheckout({
  required TestQueueContext context,
  required String worktree,
  required String targetBranch,
  required String targetSha,
  required Map<String, String> environment,
  Duration? timeout,
}) async {
  Future<_GraphGitResult> git(List<String> arguments) =>
      _runGraphGit(worktree, arguments, environment, timeout: timeout);
  final toplevel = await git(['rev-parse', '--show-toplevel']);
  if (toplevel.exitCode != 0 ||
      !p.equals(p.normalize(toplevel.stdout), p.normalize(worktree))) {
    return 'worktree is no longer the repository root';
  }
  final common = await git([
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ]);
  if (common.exitCode != 0 ||
      !p.equals(p.normalize(common.stdout), p.normalize(context.commonDir))) {
    return 'checkout does not belong to this queue repository';
  }
  final branch = await git(['symbolic-ref', '-q', '--short', 'HEAD']);
  if (branch.exitCode != 0 || branch.stdout != targetBranch) {
    return 'checkout is not on target branch $targetBranch';
  }
  final head = await git(['rev-parse', 'HEAD']);
  if (head.exitCode != 0 || head.stdout != targetSha) {
    return 'checkout HEAD is not the landed commit $targetSha';
  }
  return null;
}

/// Shared deadline over every child phase of one graph refresh.
class _GraphRefreshDeadline {
  _GraphRefreshDeadline(Duration total) : _end = DateTime.now().add(total);

  final DateTime _end;

  bool get expired => !DateTime.now().isBefore(_end);

  Duration get remaining {
    final left = _end.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }
}

/// Keeps child diagnostics single-line, printable, and bounded.
String testQueueGraphSafeDiagnostic(String raw, {int limit = 300}) {
  final printable = raw.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ');
  final collapsed = printable.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (collapsed.length <= limit) return collapsed;
  return '...${collapsed.substring(collapsed.length - limit)}';
}

/// Refreshes the code graph of the checkout the queue fast-forwarded, at
/// [targetSha], best-effort.
///
/// Never throws to the landing path. One shared deadline covers the resolver,
/// the version probe, and the rebuild; every child phase runs in its own
/// process group with a minimal environment, is killed and reaped before the
/// lock releases, and logs only bounded safe diagnostics. The graph stays
/// code-only in `graphify-out/` with T19's single `built_at_commit` field.
Future<void> rebuildTestQueueGraph({
  required TestQueueContext context,
  required TestQueueJob job,
  required String targetWorktree,
  required String targetSha,
  required void Function(String message) log,
  Duration timeout = testQueueGraphRebuildTimeout,
  Duration reapTimeout = const Duration(seconds: 3),
}) async {
  void warn(String message) => log('Graph rebuild warning: $message');
  final worktree = p.normalize(targetWorktree);
  final deadline = _GraphRefreshDeadline(timeout);
  final lockFile = File(
    p.join(context.stateDir, testQueueGraphRebuildLockName),
  );
  final lock = await TestQueueOsLock.tryAcquire(lockFile);
  if (lock == null) {
    log('Graph rebuild skipped: another rebuild holds the queue graph lock.');
    return;
  }
  var runDirReady = false;
  try {
    // A record left by a dead worker owns its group and scratch directory:
    // terminate that group before the record or the run directory is reused.
    await cleanupAbandonedTestQueueGraphGroup(context);
    final runDir = Directory(context.graphRebuildRunDir);
    final home = Directory(p.join(runDir.path, 'home'))
      ..createSync(recursive: true);
    final tmp = Directory(p.join(runDir.path, 'tmp'))
      ..createSync(recursive: true);
    final cache = Directory(p.join(runDir.path, 'cache'))
      ..createSync(recursive: true);
    final environment = testQueueGraphChildEnvironment(
      home: home.path,
      tmpDir: tmp.path,
      cacheDir: cache.path,
      workingDirectory: worktree,
    );
    runDirReady = true;
    final refusal = await revalidateTestQueueGraphCheckout(
      context: context,
      worktree: worktree,
      targetBranch: job.targetBranch,
      targetSha: targetSha,
      environment: environment,
      timeout: deadline.remaining,
    );
    if (refusal != null) {
      log('Graph rebuild skipped: ${context.shortPath(worktree)} $refusal.');
      return;
    }
    final tree = await inspectTestQueueGraphOutputTree(worktree);
    if (!tree.safe) {
      final reason =
          tree.refusal ?? '.graphify_root points outside the checkout';
      log(
        'Graph rebuild skipped: ${context.shortPath(worktree)} graph check '
        'refused ($reason).',
      );
      return;
    }
    final graphPath = p.join(worktree, 'graphify-out', 'graph.json');
    final existingStamp = await readGraphBuiltAtCommit(graphPath);
    if (existingStamp == targetSha) {
      log('Code graph already current at $targetSha; nothing to rebuild.');
      return;
    }
    if (deadline.expired) {
      warn('timed out after ${timeout.inSeconds}s before any child ran.');
      return;
    }
    final pgidFile = context.graphRebuildPgidFile;
    final toolsRoot = await resolveTestQueueGraphifyToolsRoot(
      context.primaryRoot,
      pgidFile: pgidFile,
      environment: environment,
      timeout: deadline.remaining,
      reapTimeout: reapTimeout,
      log: warn,
    );
    if (toolsRoot == null) {
      log(
        'Graph rebuild skipped: could not resolve the shared Sanad tools root.',
      );
      return;
    }
    if (deadline.expired) {
      warn('timed out after ${timeout.inSeconds}s after resolving tools.');
      return;
    }
    final binary = await resolveTestQueueGraphifyBinary(
      toolsRoot,
      pgidFile: pgidFile,
      environment: environment,
      timeout: deadline.remaining,
      reapTimeout: reapTimeout,
      log: warn,
    );
    if (binary == null) {
      log(
        'Graph rebuild skipped: pinned $testQueueGraphifyVersionLine is not '
        'installed at $toolsRoot; see the graphify wrapper install recipe.',
      );
      return;
    }
    if (deadline.expired) {
      warn('timed out after ${timeout.inSeconds}s before the rebuild.');
      return;
    }
    // The lock only serializes queue rebuilds; another process can still move
    // this checkout while the resolver and version probe run. Recheck the
    // identity and the output tree right before the tool writes.
    final lateRefusal = await revalidateTestQueueGraphCheckout(
      context: context,
      worktree: worktree,
      targetBranch: job.targetBranch,
      targetSha: targetSha,
      environment: environment,
      timeout: deadline.remaining,
    );
    if (lateRefusal != null) {
      log(
        'Graph rebuild skipped: ${context.shortPath(worktree)} $lateRefusal.',
      );
      return;
    }
    final lateTree = await inspectTestQueueGraphOutputTree(worktree);
    if (!lateTree.safe) {
      final reason =
          lateTree.refusal ?? '.graphify_root points outside the checkout';
      log(
        'Graph rebuild skipped: ${context.shortPath(worktree)} graph check '
        'refused ($reason).',
      );
      return;
    }
    final hasGraph = tree.hasGraph;
    final arguments = hasGraph
        ? const ['update', '.']
        : const ['extract', '.', '--code-only'];
    log(
      'Rebuilding code graph (${hasGraph ? 'incremental update' : 'code-only '
                'bootstrap'}) for $targetSha in ${context.shortPath(worktree)} '
      'from the checkout root...',
    );
    final run = await runTestQueueGraphChildGroup(
      executable: binary,
      arguments: arguments,
      workingDirectory: worktree,
      environment: environment,
      timeout: deadline.remaining,
      pgidFile: pgidFile,
      reapTimeout: reapTimeout,
    );
    if (run.timedOut) {
      warn('timed out after ${timeout.inSeconds}s; the landing is unaffected.');
      return;
    }
    if (run.exitCode != 0) {
      final detail = testQueueGraphSafeDiagnostic(run.combined);
      warn(
        'graphify exited ${run.exitCode}; the landing is unaffected'
        '${detail.isEmpty ? '' : ': $detail'}.',
      );
      return;
    }
    final stamp = await readGraphBuiltAtCommit(graphPath);
    if (stamp == targetSha) {
      log('Code graph rebuilt at $targetSha.');
    } else if (existingStamp != null &&
        stamp == existingStamp &&
        await _certifyUnchangedCodeGraph(
          worktree: worktree,
          previousStamp: existingStamp,
          targetSha: targetSha,
          graphPath: graphPath,
          environment: environment,
          timeout: deadline.remaining,
        )) {
      log(
        'Code graph unchanged for the landed code-only diff; certified '
        'built_at_commit $targetSha.',
      );
    } else {
      warn(
        'updated graph is stamped ${stamp ?? '(missing)'} instead of '
        '$targetSha; treat it as stale.',
      );
    }
  } on Object catch (error) {
    warn(testQueueGraphSafeDiagnostic(error.toString()));
  } finally {
    try {
      final pgid = await testQueueReadRecordedPgid(
        context.graphRebuildPgidFile,
      );
      if (pgid != null && await testQueueProcessGroupAlive(pgid)) {
        await terminateTestQueueProcessGroup(pgid, reapTimeout: reapTimeout);
      }
    } on Object {
      // Best-effort cleanup; the worker also sweeps found groups on start.
    }
    if (runDirReady) {
      try {
        await Directory(context.graphRebuildRunDir).delete(recursive: true);
      } on FileSystemException {
        // Scratch cleanup is best-effort.
      }
    }
    await lock.release();
  }
}

/// Certifies [targetSha] on a graph the pinned command left stamped at the
/// previous commit, but only when that stamp is the landed commit's first
/// parent and the code-only diff between them is empty.
Future<bool> _certifyUnchangedCodeGraph({
  required String worktree,
  required String previousStamp,
  required String targetSha,
  required String graphPath,
  required Map<String, String> environment,
  Duration? timeout,
}) async {
  Future<_GraphGitResult> git(List<String> arguments) =>
      _runGraphGit(worktree, arguments, environment, timeout: timeout);
  final ancestor = await git([
    'merge-base',
    '--is-ancestor',
    previousStamp,
    targetSha,
  ]);
  if (ancestor.exitCode != 0) return false;
  final firstParent = await git([
    'rev-parse',
    '--verify',
    '--quiet',
    '$targetSha^1',
  ]);
  if (firstParent.exitCode != 0 || firstParent.stdout != previousStamp) {
    return false;
  }
  final diff = await git(['diff', '--name-only', previousStamp, targetSha]);
  if (diff.exitCode != 0) return false;
  for (final path in diff.stdout.split('\n')) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) continue;
    if (testQueueGraphPathAffectsCodeGraph(trimmed)) return false;
  }
  final status = await git(['status', '--porcelain', '--untracked-files=no']);
  if (status.exitCode != 0) return false;
  for (final line in status.stdout.split('\n')) {
    if (line.length < 4) continue;
    var path = line.substring(3).trim();
    if (path.contains(' -> ')) path = path.split(' -> ').last.trim();
    if (path.startsWith('"') && path.endsWith('"') && path.length > 2) {
      path = path.substring(1, path.length - 1);
    }
    if (path == 'graphify-out' || path.startsWith('graphify-out/')) continue;
    if (testQueueGraphPathAffectsCodeGraph(path)) return false;
  }
  return updateGraphBuiltAtCommit(
    graphPath: graphPath,
    from: previousStamp,
    to: targetSha,
  );
}

/// T19's shared tools root for the pinned Graphify install, resolved through
/// the shared shell resolver with the child environment allowlist and the
/// refresh deadline.
Future<String?> resolveTestQueueGraphifyToolsRoot(
  String primaryRoot, {
  required String pgidFile,
  required Map<String, String> environment,
  required Duration timeout,
  required Duration reapTimeout,
  required void Function(String message) log,
}) async {
  final resolver = File(
    p.join(
      primaryRoot,
      '.agents',
      'skills',
      'sanad-reference-grounding',
      'scripts',
      'resolve_sanad_root.sh',
    ),
  );
  if (!await resolver.exists()) return null;
  final run = await runTestQueueGraphChildGroup(
    executable: '/bin/bash',
    arguments: [resolver.path],
    workingDirectory: primaryRoot,
    environment: environment,
    timeout: timeout,
    pgidFile: pgidFile,
    reapTimeout: reapTimeout,
  );
  if (run.timedOut || run.exitCode != 0 || run.leftBehindGroup != null) {
    return null;
  }
  final root = run.stdout.trim();
  if (root.isEmpty) return null;
  return p.join(root, 'refrence_projects', '.tools');
}

/// The pinned executable only after its own `--version` prints the exact line.
Future<String?> resolveTestQueueGraphifyBinary(
  String toolsRoot, {
  required String pgidFile,
  required Map<String, String> environment,
  required Duration timeout,
  required Duration reapTimeout,
  required void Function(String message) log,
}) async {
  final binary = p.join(toolsRoot, 'graphify-venv', 'bin', 'graphify');
  if (!await File(binary).exists()) return null;
  final run = await runTestQueueGraphChildGroup(
    executable: binary,
    arguments: const ['--version'],
    workingDirectory: toolsRoot,
    environment: environment,
    timeout: timeout,
    pgidFile: pgidFile,
    reapTimeout: reapTimeout,
  );
  if (run.timedOut || run.exitCode != 0 || run.leftBehindGroup != null) {
    return null;
  }
  if (run.stdout.trim() != testQueueGraphifyVersionLine) return null;
  return binary;
}

/// Post-advance hook: rebuilds only the checkout recorded by a successful
/// fast-forward. Never throws; a problem is a job-log warning only.
Future<void> rebuildTestQueueGraphAfterAdvance({
  required TestQueueContext context,
  required TestQueueJob job,
  required void Function(String message) log,
  Duration timeout = testQueueGraphRebuildTimeout,
}) async {
  try {
    final recorded = job.targetFastForwardWorktree;
    if (recorded == null || recorded.trim().isEmpty) {
      log(
        'Graph rebuild skipped: the advance was ref-only; no checked-out '
        'worktree was fast-forwarded.',
      );
      return;
    }
    final sha = job.candidate;
    if (sha == null || sha.isEmpty) {
      log('Graph rebuild skipped: the landed commit is unknown.');
      return;
    }
    await rebuildTestQueueGraph(
      context: context,
      job: job,
      targetWorktree: recorded,
      targetSha: sha,
      log: log,
      timeout: timeout,
    );
  } on Object catch (error) {
    log(
      'Graph rebuild warning: ${testQueueGraphSafeDiagnostic(error.toString())}',
    );
  }
}
