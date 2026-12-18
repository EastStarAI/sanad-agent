part of '../../sanad_dev_cli.dart';

String printTestQueueUsage() => '''
Usage: sanad-dev test-queue <command> [options]

Commands:
  enqueue --branch <ref> [--lanes auto|<lane,...>]
          [--backup-remote <name>] [--tmp-root <dir>]
                                                         Queue a branch for full-suite testing.
  status [--brief|--json]                           Show queued and completed jobs.
  run [--backup-remote <name>] [--tmp-root <dir>]   Drain the FIFO queue (worker).
  log <id>                                          Print a job log.

POSIX-only (macOS/Linux). Lanes: ${testQueueLaneOrder.join(', ')}
State lives under <git-common-dir>/sanad-test-queue/.
''';
