import 'package:test/test.dart';

import '../support/sanad_dev_bootstrap_harness.dart';

void main() {
  final harness = SanadDevBootstrapHarness();

  setUp(() => harness.setUp());
  tearDown(() => harness.tearDown());

  test('queue state commands need no prepared runtime or setup', () async {
    for (final command in const [
      ['test-queue', 'status'],
      ['test-queue', 'log', '1'],
      ['test-queue', 'enqueue', '--branch', 'feat'],
      ['test', '--queue'],
      ['test', 'test/a_test.dart'],
    ]) {
      await harness.calls.writeAsString('');
      final result = await harness.run(command);
      expect(
        result.exitCode,
        0,
        reason: '${command.join(' ')}: ${result.stdout}\n${result.stderr}',
      );
      expect(result.stderr, isNot(contains('Project runtime is not ready')));
      final invocations = await harness.calls.readAsLines();
      expect(invocations, hasLength(1));
      expect(invocations.single, contains('dart run'));
      expect(
        invocations.single,
        anyOf(
          contains('sanad_dev_cli.dart test-queue'),
          contains('sanad_dev_cli.dart test '),
        ),
      );
      expect(invocations.single, isNot(contains('pub get')));
      expect(invocations.single, isNot(contains('compile')));
    }
  });

  test('queue state commands run source-current on a stale runtime', () async {
    expect((await harness.run(['setup'])).exitCode, 0);
    await harness.sanadDevCliSource.writeAsString('void main() { print(1); }');
    await harness.calls.writeAsString('');

    final result = await harness.run(['test-queue', 'status']);

    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(result.stderr, isNot(contains('Project runtime is stale')));
    final invocations = await harness.calls.readAsLines();
    expect(invocations, hasLength(1));
    expect(invocations.single, contains('sanad_dev_cli.dart test-queue status'));
    expect(invocations.single, isNot(contains('compile')));
  });

  test('queue run still requires the prepared runtime', () async {
    final result = await harness.run(['test-queue', 'run']);

    expect(result.exitCode, isNonZero);
    expect(
      result.stderr,
      contains('Project runtime is not ready. Run: sanad-dev setup'),
    );
    expect(await harness.calls.exists(), isFalse);
  });

  test('shared test runner needs no prepared runtime or setup', () async {
    expect((await harness.run(['setup'])).exitCode, 0);
    await harness.sanadDevCliSource.writeAsString('void main() { print(1); }');
    await harness.calls.writeAsString('');

    final result = await harness.run(['test', 'test/a_test.dart']);

    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(result.stderr, isNot(contains('Project runtime is stale')));
    final invocations = await harness.calls.readAsLines();
    expect(invocations, hasLength(1));
    expect(
      invocations.single,
      contains('sanad_dev_cli.dart test test/a_test.dart'),
    );
    expect(invocations.single, isNot(contains('compile')));
  });
}
