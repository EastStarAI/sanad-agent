import 'dart:async';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_tool_specs_listing.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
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

Map<String, String> _fields(String line) {
  final fields = <String, String>{};
  for (final token in line.split(' ').skip(1)) {
    final separator = token.indexOf('=');
    if (separator <= 0) continue;
    fields[token.substring(0, separator)] = token.substring(separator + 1);
  }
  return fields;
}

final class _TraceCapture {
  _TraceCapture() {
    _previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    _subscription = Logger.root.onRecord.listen((record) {
      if (record.loggerName == 'TurnStageTrace') lines.add(record.message);
    });
  }

  final List<String> lines = [];
  late final Level _previousLevel;
  late final StreamSubscription<LogRecord> _subscription;

  Future<void> dispose() async {
    await _subscription.cancel();
    Logger.root.level = _previousLevel;
  }
}

/// Fake connector surface for one listing owner.
///
/// Every call is recorded: which connector was asked, when it started and
/// ended, and which session was closed. Delays and gates stand in for a slow
/// remote connector, so a test can prove concurrency without a real server.
final class _FakeConnectors {
  final Map<String?, List<McpServerConfig>> serversByWorkspace = {};
  final Map<String, Duration> delays = {};
  final Map<String, Completer<void>> gates = {};
  final Set<String> failing = {};
  final Map<String, int> requests = {};
  final List<String> events = [];
  final List<String> closed = [];
  final Set<String> active = {};

  /// Called when one connector's request has produced its answer; a test can
  /// advance the controlled trace clock here.
  void Function(String serverName)? onListed;

  Future<List<McpServerConfig>> listServers(String? workspacePath) async =>
      serversByWorkspace[workspacePath] ?? const [];

  Future<List<Tool>> listTools(McpServerConfig server) async {
    requests.update(server.name, (value) => value + 1, ifAbsent: () => 1);
    events.add('start:${server.name}');
    active.add(server.name);
    final delay = delays[server.name];
    if (delay != null) await Future<void>.delayed(delay);
    final gate = gates[server.name];
    if (gate != null) await gate.future;
    events.add('end:${server.name}');
    onListed?.call(server.name);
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

    test('a connector revoked while its listing runs writes nothing back',
        () async {
      final fakes = _FakeConnectors();
      final linear = _server('linear');
      fakes.serversByWorkspace[null] = [linear];
      fakes.delays['linear'] = const Duration(milliseconds: 50);

      final listing = fakes.listing.list();
      // The request is running when the connector is revoked.
      await Future<void>.delayed(Duration.zero);
      fakes.listing.forgetServer('linear');
      final specs = await listing;

      expect(specs, isEmpty);
      expect(fakes.listing.cachedFor(linear), isNull);
      expect(fakes.requests['linear'], 1);
      // A revoked connector's session is not closed again by the finished
      // listing: the revocation owner already did that.
      expect(fakes.closed, isEmpty);
    });

    test('a reconfiguration fences the running listing, keeping answers',
        () async {
      final fakes = _FakeConnectors();
      fakes.serversByWorkspace[null] = [_server('linear')];
      await fakes.listing.list();
      expect(fakes.listing.cachedFor(_server('linear')), isNotNull);

      fakes.serversByWorkspace[null] = [
        _server('linear', args: const ['changed.js']),
      ];
      fakes.delays['linear'] = const Duration(milliseconds: 50);
      final listing = fakes.listing.list();
      await Future<void>.delayed(Duration.zero);
      fakes.listing.fenceServer('linear');
      await listing;

      // The changed configuration wrote nothing back, the old answer stays.
      expect(
        fakes.listing.cachedFor(_server('linear', args: const ['changed.js'])),
        isNull,
      );
      expect(fakes.listing.cachedFor(_server('linear')), isNotNull);
    });

    test('a failure finishing after revocation is not cached', () async {
      final fakes = _FakeConnectors();
      final linear = _server('linear');
      fakes.serversByWorkspace[null] = [linear];
      fakes.failing.add('linear');
      fakes.delays['linear'] = const Duration(milliseconds: 50);

      final listing = fakes.listing.list();
      await Future<void>.delayed(Duration.zero);
      fakes.listing.forgetServer('linear');
      await listing;

      expect(fakes.listing.cachedFor(linear), isNull);
      // The next attempt is a real one, not a cached revocation failure.
      fakes.failing.clear();
      await fakes.listing.list();
      expect(fakes.requests['linear'], 2);
      expect(fakes.listing.cachedFor(linear), isNotNull);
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

    test('one warm-up pass attempts each configuration once', () async {
      final fakes = _FakeConnectors();
      fakes.serversByWorkspace['/workspace-a'] = [_server('linear')];
      fakes.serversByWorkspace['/workspace-b'] = [_server('linear')];
      fakes.failing.add('linear');

      final attempted = <String>{};
      await fakes.listing.warmUp(
        workspacePath: '/workspace-a',
        attempted: attempted,
      );
      await fakes.listing.warmUp(
        workspacePath: '/workspace-b',
        attempted: attempted,
      );
      // The failed configuration is not paid for again by the second scope.
      expect(fakes.requests['linear'], 1);

      // A later pass starts over.
      await fakes.listing.warmUp(workspacePath: '/workspace-b');
      expect(fakes.requests['linear'], 2);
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

    test('the trace keeps the configured order, own durations, and sharing',
        () async {
      final fakes = _FakeConnectors();
      final slow = _server('slow');
      final fast = _server('fast');
      fakes.serversByWorkspace[null] = [slow, fast];
      fakes.serversByWorkspace['/warm'] = [slow];
      fakes.gates['slow'] = Completer<void>();
      fakes.delays['fast'] = const Duration(milliseconds: 10);

      final previousClock = TurnStageTrace.debugClockFactory;
      final capture = _TraceCapture();
      try {
        var now = Duration.zero;
        TurnStageTrace.debugClockFactory = () => () => now;
        fakes.onListed = (_) => now += const Duration(milliseconds: 5);

        final warmUp = fakes.listing.warmUp(workspacePath: '/warm');
        await Future<void>.delayed(Duration.zero);
        final trace = TurnStageTrace.start(
          enabled: true,
          sessionId: 'listing-trace',
        )!;
        final listed = trace.runZoned(() => fakes.listing.list());
        // The fast connector finishes while the shared slow one is gated.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        fakes.gates['slow']!.complete();
        final specs = await listed;
        await warmUp;

        expect(specs.map((spec) => spec.name), [
          'mcp__slow__slow_tool',
          'mcp__fast__fast_tool',
        ]);
        final lines = capture.lines.map(_fields).toList();
        final servers = lines
            .where((fields) => fields['stage'] == 'mcp_server')
            .toList();
        expect(servers.map((fields) => fields['index']), ['0', '1']);
        // The slow connector joined the warm-up's request; the fast one
        // opened its own connection.
        expect(servers[0]['shared'], 'true');
        expect(servers[0]['connection'], 'reuse');
        expect(servers[1]['connection'], 'connect');
        // Each line carries its own duration: the fast connector finishes
        // first, the slow one after the gate.
        expect(servers[0]['ms'], '10.00');
        expect(servers[1]['ms'], '5.00');
        final summary = lines.singleWhere(
          (fields) => fields['stage'] == 'discovery_mcp',
        );
        expect(summary['servers'], '2');
        expect(summary['specs'], '2');
        expect(summary['shared'], '1');
        expect(summary['disconnected'], '0');
        expect(summary['cache'], 'miss');
      } finally {
        TurnStageTrace.debugClockFactory = previousClock;
        await capture.dispose();
      }
    });
  });
}
