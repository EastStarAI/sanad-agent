// Offline conversation-search benchmark for Issue 479.
//
// Every command writes only inside the operator's `--out` directory and prints
// aggregate numbers. Paths, query terms, titles, snippets, row content, and
// session ids are never printed, logged, or written to a results file.
//
//   fvm dart run tool/search_479_bench.dart prepare --out <dir>   < <db-copy-path>
//   fvm dart run tool/search_479_bench.dart arm     --out <dir> --arm baseline
//   fvm dart run tool/search_479_bench.dart arm     --out <dir> --arm candidate
//   fvm dart run tool/search_479_bench.dart run     --out <dir> --arm baseline
//   fvm dart run tool/search_479_bench.dart run     --out <dir> --arm candidate
//   fvm dart run tool/search_479_bench.dart write   --out <dir> --arm baseline
//   fvm dart run tool/search_479_bench.dart write   --out <dir> --arm candidate
//   fvm dart run tool/search_479_bench.dart compare --out <dir>
//
// Full procedure and acceptance gates: docs/qa_maintenance/search_479_benchmark.md

import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/evolution/search/search_projection_backfill.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:path/path.dart' as p;

import 'search_479/bench_runner.dart';
import 'search_479/bench_safety.dart';

Future<void> main(List<String> arguments) async {
  final command = arguments.isEmpty ? 'help' : arguments.first;
  final options = _parseOptions(arguments.skip(1).toList(growable: false));
  final repositoryRoot = p.canonicalize(
    Platform.environment['SANAD_BENCH_REPO_ROOT'] ?? Directory.current.path,
  );
  try {
    switch (command) {
      case 'prepare':
        final out = _requireOption(options, 'out');
        final runner = BenchRunner(
          repositoryRoot: repositoryRoot,
          outputDirectory: BenchSafety.requireOutputDirectory(
            out,
            repositoryRoot: repositoryRoot,
          ).path,
        );
        _printJson(runner.prepare(sourcePath: BenchSafety.readPathFromStdin()));
        return;
      case 'arm':
        final out = _requireOption(options, 'out');
        final runner = _runner(options, out, repositoryRoot);
        _printJson(
          await runner.arm(
            arm: _requireArm(options),
            midBackfill: options.containsKey('mid-backfill'),
            backfillChunkSize:
                int.tryParse(options['chunk'] ?? '') ??
                SearchProjectionBackfill.defaultChunkSize,
          ),
        );
        return;
      case 'run':
        final out = _requireOption(options, 'out');
        if (options.containsKey('write-inserts')) {
          throw const BenchSafetyException(
            '--write-inserts is not a comparator; use the write command, which '
            'measures the pinned pre-479 funnel on a WAL copy with foreign '
            'keys on',
          );
        }
        final runner = _runner(options, out, repositoryRoot);
        _printJson(
          await runner.run(
            arm: _requireArm(options),
            limit: int.tryParse(options['limit'] ?? '') ?? 20,
            repeat: int.tryParse(options['repeat'] ?? '') ?? 10,
            warmup: int.tryParse(options['warmup'] ?? '') ?? 3,
            termsPath: options['terms'],
            concurrencyReads:
                int.tryParse(options['concurrency-reads'] ?? '') ?? 0,
          ),
        );
        return;
      case 'write':
        final out = _requireOption(options, 'out');
        final runner = _runner(options, out, repositoryRoot);
        _printJson(
          runner.measureWrites(
            arm: _requireArm(options),
            messages: int.tryParse(options['messages'] ?? '') ?? 50,
            warmup: int.tryParse(options['warmup'] ?? '') ?? 3,
          ),
        );
        return;
      case 'profile':
        final out = _requireOption(options, 'out');
        final runner = _runner(options, out, repositoryRoot);
        _printJson(
          await runner.profile(
            arm: _requireArm(options),
            termsPath: options['terms'],
            limit: int.tryParse(options['limit'] ?? '') ?? 20,
            repeats: int.tryParse(options['repeat'] ?? '') ?? 1,
          ),
        );
        return;
      case 'prewarm':
        final out = _requireOption(options, 'out');
        final runner = _runner(options, out, repositoryRoot);
        _printJson(
          await runner.prewarm(
            arm: options['arm'] ?? 'baseline',
            sliceMessages: int.tryParse(options['slice-messages'] ?? '') ?? 200,
          ),
        );
        return;
      case 'compare':
        final out = _requireOption(options, 'out');
        final runner = _runner(options, out, repositoryRoot);
        _printJson(runner.compare());
        return;
      case 'help':
      case '--help':
      case '-h':
        stdout.writeln(_usage);
        return;
      default:
        stderr.writeln('unknown command: $command');
        stderr.writeln(_usage);
        exitCode = 64;
        return;
    }
  } on BenchSafetyException catch (error) {
    stderr.writeln(error.toString());
    exitCode = 65;
  } on Object catch (error) {
    stderr.writeln('bench failed: ${error.runtimeType}');
    if (Platform.environment['SANAD_BENCH_DEBUG'] == '1') {
      // Message only: never the statement, bindings, or a file path.
      stderr.writeln(
        error is SqliteException ? error.message : error.runtimeType,
      );
    }
    exitCode = 70;
  }
}

/// Validates `--out` for every command, not only for `prepare`.
///
/// Every command here reads or writes evidence inside that directory, so a
/// repository path, another worktree, a Sanad Home, or the user's home directory
/// itself is refused before anything is opened.
BenchRunner _runner(
  Map<String, String> options,
  String out,
  String repositoryRoot,
) {
  final directory = BenchSafety.requireOutputDirectory(
    out,
    repositoryRoot: repositoryRoot,
    requireExists: true,
  );
  return BenchRunner(
    repositoryRoot: repositoryRoot,
    outputDirectory: directory.path,
    force: options.containsKey('force'),
  );
}

Map<String, String> _parseOptions(List<String> arguments) {
  final options = <String, String>{};
  for (var index = 0; index < arguments.length; index++) {
    final argument = arguments[index];
    if (!argument.startsWith('--')) continue;
    final key = argument.substring(2);
    if (index + 1 < arguments.length &&
        !arguments[index + 1].startsWith('--')) {
      options[key] = arguments[index + 1];
      index++;
    } else {
      options[key] = 'true';
    }
  }
  return options;
}

String _requireOption(Map<String, String> options, String key) {
  final value = options[key];
  if (value == null || value.isEmpty) {
    throw BenchSafetyException('missing --$key');
  }
  return value;
}

String _requireArm(Map<String, String> options) {
  final arm = _requireOption(options, 'arm');
  if (arm != 'baseline' && arm != 'candidate' && arm != 'partial') {
    throw const BenchSafetyException(
      '--arm must be baseline, candidate, or partial',
    );
  }
  return arm;
}

void _printJson(Map<String, Object?> document) {
  const encoder = JsonEncoder.withIndent('  ');
  stdout.writeln(encoder.convert(document));
}

const String _usage = '''
Offline conversation-search benchmark (Issue 479).

  prepare --out <dir>            read the database copy path from stdin and make
                                 one pristine snapshot plus its manifest
  arm     --out <dir> --arm <a>  materialise an arm copy: baseline (pinned
                                 pre-479 read path), candidate (shipped read
                                 path, fully projected), or partial (shipped
                                 read path after exactly one backfill chunk,
                                 so it holds projected and unprojected
                                 sessions) [--chunk 20]
  run     --out <dir> --arm <a>  measure the read workload; --terms is required
                                 [--limit 20] [--repeat 10] [--warmup 3]
                                 [--concurrency-reads 200]
  write   --out <dir> --arm <a>  measure the message-write funnel on a
                                 disposable byte copy of one arm, with
                                 production's storage settings (WAL, foreign
                                 keys on, busy_timeout 5000) and the same
                                 pinned target and workload as the other arm
                                 [--messages 50] [--warmup 3]
  profile --out <dir> --arm <a>  phase breakdown of one search (projection
                                 query, incomplete-session scan, message reads,
                                 decode/classify/match, merge) plus the wall of
                                 building the projection on a copy of the same
                                 snapshot and a search after that build
                                 --terms <file> required [--limit 20] [--repeat 1]
  prewarm --out <dir>            measure the shipped prewarm on a scratch copy
                                 with production storage functions: per-transaction
                                 mean/max, and concurrent short read/write latency
                                 [--arm baseline] [--slice-messages 200]
  compare --out <dir>            print the machine verdict for the gates this
                                 tool can decide

Every command validates --out: it must be absolute, outside this repository and
its worktrees, outside every Sanad Home, and not the user home directory itself.
An existing arm or results file is never replaced without --force, so measuring
the partial arm cannot destroy the completed candidate evidence.

The tool refuses a symlinked path, a path inside this repository or any of its
worktrees, a path inside a Sanad Home, and a database that carries a live
-wal/-shm/-journal sibling. Its output never contains a path, a query term, a
title, a snippet, row content, or a session id.
''';
