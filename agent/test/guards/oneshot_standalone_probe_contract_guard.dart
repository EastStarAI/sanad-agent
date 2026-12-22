import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

/// The forced-standalone ownership pre-check probes an explicitly targeted
/// endpoint with the same evidence as the attach path, so it must leave the
/// documented probe policy to discovery: an explicitly targeted endpoint keeps
/// the wider targeted bound, while speculative probes stay cheap. Narrowing it
/// to the speculative bound lets a healthy but busy daemon be mistaken for an
/// absent one, and the forced standalone run then falls through to the
/// standalone factory instead of refusing the owned Home.
void main() {
  test('forced standalone ownership pre-check keeps the discovery '
      'deadline policy', () async {
    final configUri = await Isolate.resolvePackageUri(
      Uri.parse('package:sanad_agent/core/config.dart'),
    );
    expect(configUri, isNotNull);

    final packageRoot = File.fromUri(configUri!).parent.parent.parent;
    final runner = File(
      '${packageRoot.path}/lib/cli/oneshot/oneshot_runner.dart',
    );
    final ownershipGuard = File(
      '${packageRoot.path}/lib/cli/oneshot/'
      'forced_standalone_ownership_guard.dart',
    );
    expect(runner.existsSync(), isTrue);
    expect(ownershipGuard.existsSync(), isTrue);
    final source = runner.readAsStringSync();

    for (final path in [runner.path, ownershipGuard.path]) {
      final probePolicySource = File(path).readAsStringSync();
      expect(
        probePolicySource,
        isNot(contains('speculativeProbeTimeout')),
        reason:
            '$path must not narrow an explicitly targeted endpoint to the '
            'speculative probe bound.',
      );
      expect(
        probePolicySource,
        isNot(contains('targetedProbeTimeout')),
        reason:
            '$path must not pin or widen a single bound; discovery selects '
            'the deadline by probe scope.',
      );
    }
    expect(
      'LocalGatewayDiscovery('.allMatches(source).length,
      lessThanOrEqualTo(1),
      reason:
          'Mode resolution, the ownership pre-check, and reconnect must share '
          'one run-scoped discovery instead of ad-hoc instances.',
    );
    expect(
      ownershipGuard.readAsStringSync(),
      isNot(contains('LocalGatewayDiscovery(')),
      reason:
          'The ownership guard must reuse the run-scoped discovery instead of '
          'constructing its own.',
    );
  });
}
