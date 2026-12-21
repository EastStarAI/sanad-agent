/// Regenerates the remaining-UI-strings inventory from the guard's own scan.
///
/// Plan 463 / Issue #463. The allowlist in
/// `test/guards/no_hardcoded_ui_strings_guard_test.dart` is the source of truth;
/// this tool renders the committed document from the same data so the document
/// cannot disagree with the code again.
///
/// Usage (from `client/`):
///
/// ```bash
/// fvm dart run tool/l10n_inventory.dart --tsv      # worksheet, tab separated
/// fvm dart run tool/l10n_inventory.dart --counts   # per-file literal counts
/// fvm dart run tool/l10n_inventory.dart --write    # regenerate the inventory doc
/// ```
library;

import 'dart:io';

import 'l10n_literals.dart';

/// Repository-relative path of the generated inventory document.
const String inventoryDocumentPath =
    '../docs/qa_maintenance/task95-remaining-ui-strings.md';

void main(List<String> args) {
  final packageRoot = Directory.current;
  final report = scanClientLib(packageRoot);

  if (args.contains('--tsv')) {
    for (final hit in report.hits) {
      stdout.writeln(
        '${hit.path}\t${hit.line}\t${hit.sink}\t${hit.source}',
      );
    }
    stderr.writeln('${report.hits.length} literals in '
        '${report.countsByFile.length} files');
    return;
  }

  if (args.contains('--counts')) {
    final counts = report.countsByFile.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final entry in counts) {
      stdout.writeln('${entry.value}\t${entry.key}');
    }
    stderr.writeln('${report.hits.length} literals in '
        '${counts.length} files');
    return;
  }

  if (args.contains('--write')) {
    final document = renderInventoryDocument(report);
    File(inventoryDocumentPath).writeAsStringSync(document);
    stdout.writeln(
      'Wrote $inventoryDocumentPath — ${report.hits.length} literals in '
      '${report.countsByFile.length} files',
    );
    return;
  }

  stdout.writeln('Pass --tsv, --counts, or --write.');
  exitCode = 64;
}

/// Renders the inventory document from a [report].
String renderInventoryDocument(ScanReport report) {
  final buffer = StringBuffer()
    ..writeln('---')
    ..writeln('title: "Remaining Hard-Coded UI Strings"')
    ..writeln(
      'description: "Generated inventory of hard-coded user-visible Client '
      'literals, produced from the localization guard scan over all of '
      'client/lib."',
    )
    ..writeln('generated_by: "client/tool/l10n_inventory.dart --write"')
    ..writeln('---')
    ..writeln()
    ..writeln('# Remaining Hard-Coded UI Strings')
    ..writeln()
    ..writeln(
      'This document is generated. Do not edit it by hand: run '
      '`fvm dart run tool/l10n_inventory.dart --write` from `client/` after a '
      'localization pass, and a guard test fails when the committed file '
      'differs from the scan.',
    )
    ..writeln()
    ..writeln(
      'Scope: every authored Dart file under `client/lib` except the generated '
      'output in `client/lib/l10n/`. A literal is counted once per occurrence '
      'in a UI sink (`Text`, `SelectableText`, `ToastUtils.*`, and the '
      'text-bearing named arguments listed in `client/tool/l10n_literals.dart`).',
    )
    ..writeln()
    ..writeln('Total literals: ${report.hits.length}')
    ..writeln()
    ..writeln('Affected files: ${report.countsByFile.length}')
    ..writeln();

  final counts = report.countsByFile.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  buffer
    ..writeln('## Files')
    ..writeln();
  for (final entry in counts) {
    buffer.writeln('- `${entry.key}` (${entry.value})');
  }
  buffer.writeln();

  buffer
    ..writeln('## Literals')
    ..writeln();
  for (final entry in counts) {
    buffer.writeln('### `${entry.key}`');
    buffer.writeln();
    for (final hit in report.hitsFor(entry.key)) {
      final text = hit.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      buffer.writeln('- :${hit.line} `${text}` (${hit.sink})');
    }
    buffer.writeln();
  }

  return buffer.toString();
}
