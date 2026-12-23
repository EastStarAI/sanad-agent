import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_reload_gate.dart';

/// Concurrent reload intents collapse, while a mutation follow-up is never
/// dropped behind an older in-flight read.
void main() {
  test('concurrent runs join one pass', () async {
    final gate = ConnectorReloadGate();
    final pending = Completer<void>();
    var runs = 0;

    final first = gate.run(() {
      runs++;
      return pending.future;
    });
    final second = gate.run(() {
      runs++;
      return pending.future;
    });

    expect(identical(first, second), isTrue);
    expect(runs, 1);
    pending.complete();
    await first;
  });

  test('a follow-up waits for an in-flight pass and then runs', () async {
    final gate = ConnectorReloadGate();
    final pending = Completer<void>();
    final order = <String>[];

    final first = gate.run(() async {
      order.add('load');
      await pending.future;
    });
    final followUp = gate.runFollowUp(() async {
      order.add('refresh');
    });

    expect(order, ['load']);
    pending.complete();
    await first;
    await followUp;

    expect(order, ['load', 'refresh']);
  });
}
