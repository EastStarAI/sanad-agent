import 'dart:async';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_tool_specs_listing.dart';
import 'package:test/test.dart';

McpServerConfig _server(
  String name, {
  bool enabled = true,
  List<String> args = const [],
}) => McpServerConfig(
  name: name,
  enabled: enabled,
  command: 'node',
  args: args,
  authType: McpAuthType.none,
  transport: McpTransportType.stdio,
);

/// Fake connector surface for one listing owner.
///
/// Every call is recorded: which connector was asked, when it started and
/// ended, and which session was closed. Delays stand in for a slow remote
/// connector, so a test can prove concurrency without a real server.
final class _FakeConnectors {
  final Map<String?, List<McpServerConfig>> serversByWorkspace = {};
  final Map<String, Duration> delays = {};
  final Set<String> failing = {};
  final Map<String, int> requests = {};
  final List<String> events = [];
  final List<String> closed = [];
  final Set<String> active = {};

  Future<List<McpServerConfig>> listServers(String? workspacePath) async =>
      serversByWorkspace[workspacePath] ?? const [];

  Future<List<Tool>> listTools(McpServerConfig server) async {
    requests.update(server.name, (value) => value + 1, ifAbsent: () => 1);
    events.add('start:${server.name}');
    active.add(server.name);
    final delay = delays[server.name];
    if (delay != null) await Future<void>.delayed(delay);
    events.add('end:${server.name}');
    if (failing.contains(server.name)) {
      active.remove(server.name);
      throw StateError('connector ${server.name} is unavailable');
    }
    return [
      Tool(name: '${server.name}_tool', inputSchema: const {'type': 'object'}),
    ];
  }

  Future<void> closeConnection(String serverName) async {
    closed.add(serverName);
    active.remove(serverName);
  }

  late final McpToolSpecsListing listing = McpToolSpecsListing(
    listServers: listServers,
    listTools: listTools,
    closeConnection: closeConnection,
  );
}

void main() {
  group('McpToolSpecsListing', () {
    test(
      'lists connectors at the same time and keeps the configured order',
      () async {
        final fakes = _FakeConnectors();
        fakes.serversByWorkspace[null] = [
          _server('slow'),
          _server('medium'),
          _server('fast'),
        ];
        fakes.delays
          ..['slow'] = const Duration(milliseconds: 300)
          ..['medium'] = const Duration(milliseconds: 150)
          ..['fast'] = const Duration(milliseconds: 50);

        final stopwatch = Stopwatch()..start();
        final specs = await fakes.listing.list();
        stopwatch.stop();

        // Every connector starts before the first one finishes.
        expect(fakes.events.take(3), [
          'start:slow',
          'start:medium',
          'start:fast',
        ]);
        expect(fakes.events.skip(3), ['end:fast', 'end:medium', 'end:slow']);
        // The answer follows the configured order, not the completion order.
        expect(specs.map((spec) => spec.name), [
          'mcp__slow__slow_tool',
          'mcp__medium__medium_tool',
          'mcp__fast__fast_tool',
        ]);
        // Parallel is bounded by the slowest connector (300 ms), while the
        // sequential sum is 500 ms.
        expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(280));
        expect(stopwatch.elapsedMilliseconds, lessThan(470));
      },
    );

    test('a workspace with the same effective configuration asks nothing',
        () async {
      final fakes = _FakeConnectors();
      fakes.serversByWorkspace['/workspace-a'] = [_server('linear')];
      fakes.serversByWorkspace['/workspace-b'] = [_server('linear')];

      await fakes.listing.list(workspacePath: '/workspace-a');
      final second = await fakes.listing.list(workspacePath: '/workspace-b');

      expect(fakes.requests['linear'], 1);
      expect(second.single.name, 'mcp__linear__linear_tool');
      // A settings read in a third workspace is answered from the same entry.
      expect(
        fakes.listing.cachedFor(_server('linear'))?.single.name,
        'mcp__linear__linear_tool',
      );
    });

    test('a different effective configuration lists once more', () async {
      final fakes = _FakeConnectors();
      fakes.serversByWorkspace['/workspace-a'] = [_server('linear')];
      fakes.serversByWorkspace['/workspace-b'] = [
        _server('linear', args: const ['other.js']),
      ];

      await fakes.listing.list(workspacePath: '/workspace-a');
      await fakes.listing.list(workspacePath: '/workspace-b');

      expect(fakes.requests['linear'], 2);
      // The first workspace's answer is still served for its own config.
      expect(fakes.listing.cachedFor(_server('linear')), isNotNull);
      expect(
        fakes.listing.cachedFor(
          _server('linear', args: const ['other.js']),
        ),
        isNotNull,
      );
    });

    test('concurrent misses for one connector share one request', () async {
      final fakes = _FakeConnectors();
      fakes.serversByWorkspace[null] = [_server('linear')];
      fakes.delays['linear'] = const Duration(milliseconds: 50);

      final first = fakes.listing.list();
      final second = fakes.listing.list();
      final answers = await Future.wait([first, second]);

      expect(fakes.requests['linear'], 1);
      expect(answers.first.single.name, 'mcp__linear__linear_tool');
      expect(answers[1].single.name, 'mcp__linear__linear_tool');
    });

    test('a failing connector never withdraws another answer', () async {
      final fakes = _FakeConnectors();
      final bad = _server('bad');
      fakes.serversByWorkspace[null] = [bad, _server('good')];
      fakes.failing.add('bad');

      final specs = await fakes.listing.list();

      expect(specs.map((spec) => spec.name), ['mcp__good__good_tool']);
      // The failed session is closed, and only its own answer is withheld.
      expect(fakes.closed, ['bad']);
      expect(fakes.listing.cachedFor(bad), isNull);
      expect(fakes.listing.cachedFor(_server('good')), isNotNull);

      // The failure stays cached for that configuration: no second request.
      await fakes.listing.list();
      expect(fakes.requests['bad'], 1);
      expect(fakes.requests['good'], 1);

      // Another configuration of the same connector is unaffected and retries.
      fakes.failing.clear();
      fakes.serversByWorkspace[null] = [
        _server('bad', args: const ['fresh.js']),
        _server('good'),
      ];
      final retried = await fakes.listing.list();
      expect(fakes.requests['bad'], 2);
      expect(retried.map((spec) => spec.name), contains('mcp__bad__bad_tool'));
    });

    test('warm-up joins the first turn instead of a second request', () async {
      final fakes = _FakeConnectors();
      fakes.serversByWorkspace['/workspace-a'] = [_server('linear')];
      fakes.delays['linear'] = const Duration(milliseconds: 50);

      final warmUp = fakes.listing.warmUp(workspacePath: '/workspace-a');
      // The warm-up has registered its request.
      await Future<void>.delayed(Duration.zero);
      final specs = await fakes.listing.list(workspacePath: '/workspace-a');
      await warmUp;

      expect(fakes.requests['linear'], 1);
      expect(specs.single.name, 'mcp__linear__linear_tool');
      expect(fakes.listing.cachedFor(_server('linear')), isNotNull);
    });

    test('warm-up opens no disabled connector and caches no failure', () async {
      final fakes = _FakeConnectors();
      final enabled = _server('enabled');
      fakes.serversByWorkspace[null] = [enabled, _server('disabled', enabled: false)];
      fakes.failing.add('enabled');

      await fakes.listing.warmUp();

      expect(fakes.requests.keys, ['enabled']);
      // A startup failure must not become the connector's answer: the first
      // turn retries instead of reading a cached error.
      expect(fakes.listing.cachedFor(enabled), isNull);
      fakes.failing.clear();
      await fakes.listing.list();
      expect(fakes.requests['enabled'], 2);
      expect(fakes.listing.cachedFor(enabled), isNotNull);
    });

    test('revocation empties every workspace and configuration', () async {
      final fakes = _FakeConnectors();
      fakes.serversByWorkspace['/workspace-a'] = [_server('linear')];
      fakes.serversByWorkspace['/workspace-b'] = [
        _server('linear', args: const ['other.js']),
      ];
      await fakes.listing.list(workspacePath: '/workspace-a');
      await fakes.listing.list(workspacePath: '/workspace-b');
      expect(fakes.listing.cachedFor(_server('linear')), isNotNull);
      expect(
        fakes.listing.cachedFor(
          _server('linear', args: const ['other.js']),
        ),
        isNotNull,
      );

      fakes.listing.forgetServer('linear');

      expect(fakes.listing.cachedFor(_server('linear')), isNull);
      expect(
        fakes.listing.cachedFor(
          _server('linear', args: const ['other.js']),
        ),
        isNull,
      );
      await fakes.listing.list(workspacePath: '/workspace-a');
      expect(fakes.requests['linear'], 3);
    });

    test('a workspace lists nothing without closing another session',
        () async {
      final fakes = _FakeConnectors();
      // Another workspace holds a live session for this connector.
      fakes.active.add('linear');
      fakes.serversByWorkspace['/workspace-a'] = [];

      await fakes.listing.list(workspacePath: '/workspace-a');

      expect(fakes.closed, isEmpty);
      expect(fakes.active, contains('linear'));
    });
  });
}
