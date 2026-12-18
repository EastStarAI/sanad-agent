// Coordinator-run G3 budget probe for T6 (#526).
//
// This script is deliberately pure: it reads a sample summary JSON file and
// evaluates the declared BEFORE/AFTER budgets. It never opens a Sanad Home,
// database, socket or provider. Measurement collection remains coordinator-run.
//
// Usage:
//   fvm dart scripts/qa/g3_budget_probe.dart <summary.json>
//
// Summary shape:
//   {
//     "cells": {
//       "<cell-name>": {
//         "before": [<ms>, ...],
//         "after": [<ms>, ...],
//         "invariants_pass": true
//       }
//     },
//     "required_cells": ["<cell-name>", ...]
//   }
//
// Rules (declared before sampling in docs/qa_maintenance/
// agent_turn_startup_performance_qa.md):
//   tolerance_ms = max(0.05 * BEFORE_ms, 25)
//   send cell: AFTER <= 0.90 * BEFORE when BEFORE >= 50, else BEFORE + tolerance
//   every other cell: AFTER <= BEFORE + tolerance
//   ordinary completion pre-idle full-history replace cycles <= 1 (if supplied)
//   invariants_pass must be true for every required cell.

import 'dart:convert';
import 'dart:io';

class CellResult {
  CellResult({
    required this.name,
    required this.beforeMedian,
    required this.afterMedian,
    required this.tolerance,
    required this.limit,
    required this.passed,
    required this.reason,
  });

  final String name;
  final double beforeMedian;
  final double afterMedian;
  final double tolerance;
  final double limit;
  final bool passed;
  final String reason;
}

double _median(List<double> values) {
  if (values.isEmpty) {
    throw const FormatException('Empty sample list');
  }
  final sorted = List<double>.of(values)..sort();
  final mid = sorted.length ~/ 2;
  if (sorted.length.isOdd) return sorted[mid];
  return (sorted[mid - 1] + sorted[mid]) / 2;
}

CellResult evaluateCell(String name, Map<String, dynamic> cell) {
  final before = (cell['before'] as List? ?? const [])
      .map((value) => (value as num).toDouble())
      .toList();
  final after = (cell['after'] as List? ?? const [])
      .map((value) => (value as num).toDouble())
      .toList();
  if (before.isEmpty || after.isEmpty) {
    throw FormatException('Cell $name has no samples');
  }
  final beforeMedian = _median(before);
  final afterMedian = _median(after);
  final tolerance = beforeMedian * 0.05 > 25 ? beforeMedian * 0.05 : 25.0;
  final isSend = name == 'send_tap_to_first_painted_user_row';
  final limit = isSend && beforeMedian >= 50
      ? beforeMedian * 0.90
      : beforeMedian + tolerance;
  final cycles = cell['pre_idle_full_history_replace_cycles'];
  final cyclesOk = cycles == null || (cycles as num) <= 1;
  final invariants = cell['invariants_pass'] != false;
  final passed = afterMedian <= limit && cyclesOk && invariants;
  final reason = passed
      ? 'ok'
      : [
          if (afterMedian > limit)
            'after_median=${afterMedian.toStringAsFixed(3)} > limit=${limit.toStringAsFixed(3)}',
          if (!cyclesOk) 'pre_idle_replace_cycles=$cycles > 1',
          if (!invariants) 'invariants_failed',
        ].join(', ');
  return CellResult(
    name: name,
    beforeMedian: beforeMedian,
    afterMedian: afterMedian,
    tolerance: tolerance,
    limit: limit,
    passed: passed,
    reason: reason,
  );
}

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('usage: g3_budget_probe.dart <summary.json>');
    exit(2);
  }
  final raw = File(args.first).readAsStringSync();
  final data = jsonDecode(raw) as Map<String, dynamic>;
  final cells = (data['cells'] as Map).cast<String, dynamic>();
  final required =
      (data['required_cells'] as List? ?? cells.keys.toList()).cast<String>();
  final results = <CellResult>[];
  final missing = <String>[];
  for (final name in required) {
    final rawCell = cells[name];
    if (rawCell == null) {
      missing.add(name);
      continue;
    }
    results.add(evaluateCell(name, (rawCell as Map).cast<String, dynamic>()));
  }
  final failed = results.where((result) => !result.passed).toList();
  final verdict = <String, dynamic>{
    'passed': missing.isEmpty && failed.isEmpty,
    'missing_cells': missing,
    'cells': [
      for (final result in results)
        {
          'name': result.name,
          'before_median_ms': result.beforeMedian,
          'after_median_ms': result.afterMedian,
          'tolerance_ms': result.tolerance,
          'limit_ms': result.limit,
          'passed': result.passed,
          'reason': result.reason,
        },
    ],
  };
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(verdict));
  exit(verdict['passed'] == true ? 0 : 1);
}
