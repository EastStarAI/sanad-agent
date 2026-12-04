// Plan 463 / Issue #463 — no user-visible literal may bypass the catalog.
//
// Localization was enforced by convention only: a widget could add a
// hard-coded English string and every check stayed green. This guard freezes
// today's debt per file and only allows it to shrink, in the same shape as
// `file_size_ratchet_guard_test.dart`.
//
// A failure means one of three things:
//   1. A new UI sink literal was added — move the text into `app_en.arb` and
//      `app_ar.arb`, then use `AppLocalizations.of(context)!.<key>`.
//   2. A file's count grew — the same fix, and the number never goes up.
//   3. The number does not match the file any more — you localized something;
//      lower it (or delete the entry when it reaches zero). Lowering is the
//      point of the ratchet, so the recorded number is always the real one.
//
// Intentional English (code blocks, inline code, terminal output, tabular
// elapsed times, protocol tokens) belongs in `intentionalEnglish` in
// `client/tool/l10n_literals.dart`, with a reason, instead of here.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/l10n_inventory.dart';
import '../../tool/l10n_literals.dart';

/// Per-file literal counts that are still allowed while the debt is paid down.
///
/// Numbers only go down. A file whose count reaches zero loses its entry, and
/// a file that is not listed may not contain a single scanned literal.
const Map<String, int> allowlistedFiles = <String, int>{};

void main() {
  final packageRoot = _findPackageRoot();
  final report = scanClientLib(packageRoot);
  final counts = report.countsByFile;

  test('no user-visible literal exists outside the recorded baseline', () {
    final offenders = <String>[];
    for (final entry in counts.entries) {
      final recorded = allowlistedFiles[entry.key];
      if (recorded == null) {
        offenders.add(
          '${entry.key} — ${entry.value} scanned literal(s), no allowlist '
          'entry:',
        );
        for (final hit in report.hitsFor(entry.key)) {
          offenders.add('    :${hit.line} ${hit.sink} ${hit.source}');
        }
        continue;
      }
      if (entry.value > recorded) {
        offenders.add(
          '${entry.key} — ${entry.value} literals, allowlisted at $recorded',
        );
        for (final hit in report.hitsFor(entry.key)) {
          offenders.add('    :${hit.line} ${hit.sink} ${hit.source}');
        }
      }
    }
    expect(offenders, isEmpty, reason: _failureMessage(offenders));
  });

  test('the recorded baseline only moves down', () {
    final drifted = <String>[];
    for (final entry in allowlistedFiles.entries) {
      final measured = counts[entry.key];
      if (measured == null) {
        drifted.add(
          '${entry.key} — the file no longer contributes a scanned literal; '
          'delete its entry',
        );
        continue;
      }
      if (measured < entry.value) {
        drifted.add(
          '${entry.key} — allowlisted at ${entry.value}, now $measured; lower '
          'the number so the ratchet cannot be reused',
        );
      }
    }
    expect(drifted, isEmpty, reason: _failureMessage(drifted));
  });

  test('a newly added hard-coded Text literal is detected', () {
    final hits = scanSource(
      'lib/fixture.dart',
      "Widget buildLabel() => const Text('New thing');\n",
    );
    expect(hits, hasLength(1));
    expect(hits.single.text, 'New thing');
    expect(hits.single.sink, 'Text');
  });

  test('literals outside UI sinks are not counted', () {
    final hits = scanSource(
      'lib/fixture.dart',
      'void report() {\n'
      "  debugPrint('Cardinality is stable');\n"
      "  throw StateError('Unexpected shape');\n"
      "  const key = Key('stable_id');\n"
      '}\n',
    );
    expect(hits, isEmpty);
  });

  test('the committed inventory matches the scan', () {
    final document = File(inventoryDocumentPath);
    expect(
      document.existsSync(),
      isTrue,
      reason: 'Run `fvm dart run tool/l10n_inventory.dart --write`.',
    );
    expect(
      document.readAsStringSync(),
      renderInventoryDocument(report),
      reason:
          'The inventory document is generated. Run '
          '`fvm dart run tool/l10n_inventory.dart --write` from `client/` and '
          'commit the result; never edit it by hand.',
    );
  });
}

String _failureMessage(List<String> offenders) {
  if (offenders.isEmpty) return '';

  final buffer = StringBuffer()
    ..writeln('Localization guard failed for ${offenders.length} item(s):');
  for (final offender in offenders) {
    buffer.writeln('  - $offender');
  }
  buffer
    ..writeln('')
    ..writeln(
      'Move the text into `client/lib/l10n/app_en.arb` and '
      '`app_ar.arb`, then read it through '
      '`AppLocalizations.of(context)!.<key>`. Do not raise a recorded number.',
    )
    ..writeln(
      'Text that must stay English belongs in `intentionalEnglish` in '
      '`client/tool/l10n_literals.dart` with a reason.',
    );
  return buffer.toString();
}

Directory _findPackageRoot() {
  var directory = Directory.current;
  for (var depth = 0; depth < 4; depth++) {
    final hasPubspec = File('${directory.path}/pubspec.yaml').existsSync();
    final hasLib = Directory('${directory.path}/lib').existsSync();
    if (hasPubspec && hasLib) return directory;

    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }

  fail(
    'Could not locate the Client package root from ${Directory.current.path}. '
    'Run this guard from the Client package root.',
  );
}
