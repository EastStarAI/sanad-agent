import 'dart:async';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:test/test.dart';

import 'turn_stage_trace_review_fixture.dart';

final RegExp _linePattern = RegExp(
  r'^turn_stage trace=(\d+) seq=(\d+) session=(\S+) request=(\S+) '
  r'stage=(\S+) at_ms=([0-9.]+) ms=([0-9.]+)( .*)?$',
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

List<(String, Map<String, String>)> _parseLines(List<String> lines) {
  final parsed = <(String, Map<String, String>)>[];
  for (var index = 0; index < lines.length; index++) {
    final line = lines[index];
    expect(
      line.length,
      lessThanOrEqualTo(TurnStageTrace.maxLineLength),
      reason: 'line $index exceeds length cap: $line',
    );
    expect(
      _linePattern.hasMatch(line),
      isTrue,
      reason: 'unexpected trace line at $index: $line',
    );
    final fields = _fields(line);
    parsed.add((fields['stage']!, fields));
  }
  return parsed;
}

void _expectContiguousSequenceAndMonotonicAt(
  List<(String, Map<String, String>)> parsed,
) {
  var previousSeq = 0;
  var previousAt = -1.0;
  for (final (_, fields) in parsed) {
    final seq = int.parse(fields['seq']!);
    expect(seq, equals(previousSeq + 1));
    previousSeq = seq;
    final at = double.parse(fields['at_ms']!);
    expect(at, greaterThanOrEqualTo(previousAt));
    previousAt = at;
    expect(double.parse(fields['ms']!), greaterThanOrEqualTo(0));
  }
}

void main() {
  group('PR #597 review acceptance', () {
    test(
      'default send emits zero turn-stage markers unless opted in',
      () async {
        final harness = await TurnTraceTestHarness.create(mcpServerCount: 1);
        final capture = TurnTraceTestLogCapture();
        try {
          await harness.orchestrator.handleEvent(
            harness.buildEvent(requestId: 'req-default-quiet'),
          );
          await Future<void>.delayed(Duration.zero);
          expect(capture.lines, isEmpty);
        } finally {
          await capture.dispose();
          await harness.dispose();
        }
      },
    );

    test(
      'queued FIFO turn gets its own trace, sequence, and terminal markers',
      () async {
        final adapter = TurnTraceFifoAdapter();
        final harness = await TurnTraceTestHarness.create(
          traceEnabled: true,
          adapter: adapter,
          mcpServerCount: 1,
          mcpDelay: Duration.zero,
        );
        final capture = TurnTraceTestLogCapture();
        StreamSubscription<GatewayResponse>? responsesSubscription;
        try {
          responsesSubscription = harness.orchestrator.responses.listen((_) {});
          final terminalB = harness.orchestrator.responses
              .firstWhere(
                (response) =>
                    response.isComplete &&
                    response.message.role == MessageRole.assistant &&
                    response.message.content == 'FIFO_RESPONSE_1',
              )
              .timeout(const Duration(seconds: 5));

          final futureA = harness.orchestrator.handleEvent(
            harness.buildEvent(requestId: 'req-fifo-A', message: 'A'),
          );
          await adapter.firstCallStarted.future.timeout(
            const Duration(seconds: 5),
          );
          await harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'req-fifo-B',
              message: 'B',
              deliveryIntent: MessageDeliveryIntent.queue,
            ),
          );
          adapter.releaseFirstCall.complete();
          await futureA.timeout(const Duration(seconds: 5));
          await terminalB;
          await Future<void>.delayed(Duration.zero);

          final parsed = _parseLines(capture.lines);
          expect(parsed, isNotEmpty);
          final groups = <String, List<(String, Map<String, String>)>>{};
          for (final entry in parsed) {
            groups
                .putIfAbsent(entry.$2['trace']!, () => [])
                .add(entry);
          }
          expect(groups, hasLength(2));
          expect(
            parsed.where((entry) => entry.$1 == 'intake'),
            hasLength(2),
          );
          for (final entry in groups.entries) {
            final group = entry.value;
            final stages = group.map((item) => item.$1).toList();
            expect(
              stages.first,
              equals('intake'),
              reason: 'trace ${entry.key} must start at intake: $stages',
            );
            for (final milestone in [
              'intake',
              'admission',
              'enqueue',
              'ctor',
              'append_root',
              'notify_message',
              'terminal_commit',
              'terminal_emit',
            ]) {
              expect(
                stages.where((stage) => stage == milestone),
                hasLength(1),
                reason:
                    'trace ${entry.key} milestone $milestone must appear once in $stages',
              );
            }
            expect(
              group.map((item) => item.$2['request']).toSet(),
              hasLength(1),
            );
            _expectContiguousSequenceAndMonotonicAt(group);
          }
          expect(
            groups.values
                .map((group) => group.first.$2['request'])
                .toSet(),
            hasLength(2),
          );
        } finally {
          await responsesSubscription?.cancel();
          await capture.dispose();
          await harness.dispose();
        }
      },
    );

    test(
      'high-cardinality discovery stays bounded and preserves terminal milestones',
      () async {
        final harness = await TurnTraceTestHarness.create(
          traceEnabled: true,
          mcpServerCount: 110,
          mcpDelay: Duration.zero,
        );
        final capture = TurnTraceTestLogCapture();
        try {
          await harness.orchestrator.handleEvent(
            harness.buildEvent(requestId: 'req-many-mcp'),
          );
          await Future<void>.delayed(Duration.zero);

          final parsed = _parseLines(capture.lines);
          expect(parsed, isNotEmpty);
          _expectContiguousSequenceAndMonotonicAt(parsed);
          final stageNames = parsed.map((entry) => entry.$1).toList();
          for (final milestone in [
            'intake',
            'admission',
            'enqueue',
            'ctor',
            'discovery_mcp',
            'append_root',
            'notify_message',
            'echo',
            'terminal_commit',
            'terminal_emit',
          ]) {
            expect(
              stageNames.where((stage) => stage == milestone),
              hasLength(1),
              reason: 'milestone $milestone missing from $stageNames',
            );
          }
          final mcpLines = stageNames
              .where((stage) => stage == 'mcp_server')
              .length;
          expect(mcpLines, greaterThan(0));
          expect(mcpLines, lessThanOrEqualTo(16));
          expect(
            stageNames.where((stage) => stage == 'trace_truncated'),
            hasLength(1),
          );
          expect(
            capture.lines.length,
            lessThanOrEqualTo(TurnStageTrace.maxStageLines + 1),
          );
        } finally {
          await capture.dispose();
          await harness.dispose();
        }
      },
    );

    test(
      'inbound identifier values never appear as sanitized tokens in markers',
      () async {
        final harness = await TurnTraceTestHarness.create(
          traceEnabled: true,
          mcpServerCount: 1,
          mcpDelay: Duration.zero,
        );
        final capture = TurnTraceTestLogCapture();
        const requestId =
            'SENTINEL_PRIV_597_AZaz09._:@+-/Users/private/allowed/path';
        try {
          await harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: requestId,
              runId: 'run-priv-1',
              message: 'privacy check',
            ),
          );
          await Future<void>.delayed(Duration.zero);

          final lines = capture.lines;
          expect(lines, isNotEmpty);
          final joined = lines.join('\n');
          for (final forbidden in [
            'SENTINEL_PRIV_597',
            '_Users_private',
            'private_allowed_path',
            '/Users/private',
          ]) {
            expect(
              joined,
              isNot(contains(forbidden)),
              reason: 'inbound id leaked as $forbidden',
            );
          }
          final parsed = _parseLines(lines);
          for (final (_, fields) in parsed) {
            expect(fields['request'], isNot(contains('PRIVATE')));
            expect(fields['request'], isNot(contains('Users')));
            expect(fields['session'], isNot(contains('/')));
          }
          final durable = harness.sessions.getMessages(harness.sessionId);
          final committedUser = durable.lastWhere(
            (message) => message.role == MessageRole.user,
          );
          expect(committedUser.metadata?['request_id'], equals(requestId));
        } finally {
          await capture.dispose();
          await harness.dispose();
        }
      },
    );

    test(
      'intake, admission, enqueue, claim, and notify regions report exact clock advances',
      () async {
        final pluginManager = ControlledPluginManager();
        final harness = await TurnTraceTestHarness.create(
          traceEnabled: true,
          controlled: true,
          registerAttachment: true,
          mcpServerCount: 1,
          mcpDelay: Duration.zero,
          pluginManager: pluginManager,
          adapter: TurnTraceTestAdapter('ATTACH_ANSWER'),
        );
        final capture = TurnTraceTestLogCapture();
        final previousClock = TurnStageTrace.debugClockFactory;
        try {
          const requestId = 'req-attach-1';
          final attachmentId = await harness.stageAttachment(
            requestId: requestId,
            fileName: 'note.txt',
            content: 'attachment body',
          );
          var now = Duration.zero;
          void advance(int milliseconds) {
            now += Duration(milliseconds: milliseconds);
          }

          TurnStageTrace.debugClockFactory = () => () => now;
          final runtime = harness.controlledRuntime!;
          var admissionAdvanced = false;
          runtime.onAdmissionLookup = () {
            if (admissionAdvanced) return;
            admissionAdvanced = true;
            advance(3);
          };
          var enqueueAdvanced = false;
          runtime.onEnqueue = () {
            if (enqueueAdvanced) return;
            enqueueAdvanced = true;
            advance(4);
          };
          harness.controlledDb!.onTraceTransaction = () {
            advance(5);
          };
          var notifyAdvanced = false;
          pluginManager.onNotify = () {
            if (notifyAdvanced) return;
            notifyAdvanced = true;
            advance(6);
          };
          var discoveryAdvanced = false;
          harness.mcpManager.onConnect = () {
            if (discoveryAdvanced) return;
            discoveryAdvanced = true;
            advance(2);
          };

          await harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: requestId,
              message: 'see attachment',
              turnMetadata: {
                'attachment_ids': [attachmentId],
              },
            ),
          );
          await Future<void>.delayed(Duration.zero);

          final parsed = _parseLines(capture.lines);
          expect(parsed, isNotEmpty);
          _expectContiguousSequenceAndMonotonicAt(parsed);
          final groups = <String, List<(String, Map<String, String>)>>{};
          for (final entry in parsed) {
            groups
                .putIfAbsent(entry.$2['trace']!, () => [])
                .add(entry);
          }
          expect(groups, hasLength(1));
          final group = groups.values.single;
          final byStage = <String, List<Map<String, String>>>{};
          for (final (stage, fields) in group) {
            byStage.putIfAbsent(stage, () => []).add(fields);
          }
          for (final milestone in [
            'intake',
            'admission',
            'enqueue',
            'ctor',
            'mcp_server',
            'attachments_admission',
            'append_root',
            'notify_message',
            'echo',
            'terminal_commit',
            'terminal_emit',
          ]) {
            expect(
              byStage[milestone],
              hasLength(1),
              reason: 'milestone $milestone must be a singleton',
            );
          }
          final orderedMilestones = [
            'intake',
            'admission',
            'ctor',
            'enqueue',
            'attachments_admission',
            'mcp_server',
            'append_root',
            'notify_message',
            'echo',
            'terminal_commit',
            'terminal_emit',
          ];
          var cursor = -1;
          for (final milestone in orderedMilestones) {
            final index = group.indexWhere((item) => item.$1 == milestone);
            expect(
              index,
              greaterThan(cursor),
              reason: '$milestone out of order in ${group.map((e) => e.$1).toList()}',
            );
            cursor = index;
          }
          expect(group.first.$1, equals('intake'));
          expect(group.first.$2['at_ms'], equals('0.00'));
          expect(byStage['admission']!.single['ms'], equals('3.00'));
          expect(byStage['enqueue']!.single['ms'], equals('4.00'));
          expect(byStage['mcp_server']!.single['ms'], equals('2.00'));
          expect(byStage['append_root']!.single['ms'], equals('5.00'));
          expect(byStage['notify_message']!.single['ms'], equals('6.00'));
          expect(group.map((item) => item.$2['request']).toSet(), hasLength(1));
          final durable = harness.sessions.getMessages(harness.sessionId);
          final committedUser = durable.lastWhere(
            (message) => message.role == MessageRole.user,
          );
          expect(committedUser.metadata?['request_id'], equals(requestId));
          expect(committedUser.attachments, hasLength(1));
        } finally {
          TurnStageTrace.debugClockFactory = previousClock;
          await capture.dispose();
          await harness.dispose();
        }
      },
    );
  });
}
