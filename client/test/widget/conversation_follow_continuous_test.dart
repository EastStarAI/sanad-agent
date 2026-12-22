import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_tail_follow.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/streamed_markdown_reveal.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late SessionCubit sessionCubit;
  late _TestSessionMessagesCubit sessionMessagesCubit;
  late DeviceConfig agent;
  late StreamController<List<CanonicalEvent>> messagesController;
  late MarkdownRenderProbe probe;

  setUp(() {
    socket = FakeSanadSocketService();
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = FakeConversationRepository();
    agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    sessionMessagesCubit = _TestSessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    messagesController = StreamController<List<CanonicalEvent>>.broadcast();
    probe = MarkdownRenderProbe();
  });

  tearDown(() async {
    await messagesController.close();
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    socket.dispose();
  });

  Future<({
    StreamTextAccumulator accumulator,
    List<CanonicalEvent> Function() streamed,
    ScrollController controller,
    Offset edgePoint,
  })> prepareStreamingReturn(WidgetTester tester, String id) async {
    final accumulator = StreamTextAccumulator()..append('streamed seed line with enough words\n');
    final busy = _event(
      'streaming-$id',
      EventKind.thinking, '',
      status: EventStatus.running,
      runId: 'run-$id',
      modelStepId: 'step-$id',
    ).copyWith(textView: accumulator.view);
    final history = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 12; i += 1)
        _event(
          'answer-$i',
          EventKind.finalAnswer,
          List.generate(12, (line) => 'answer $i line $line').join('  \n'),
        ),
      busy,
    ];
    List<CanonicalEvent> streamed() => [
      ...history.sublist(0, history.length - 1),
      busy.copyWith(textView: accumulator.view),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      probe: probe,
      initialMessages: history,
      activityEligible: true,
      followLatestOnOpen: true,
    );
    for (var frame = 0; frame < 120; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final controller = _timelineController(tester);
    expect(controller.offset, greaterThan(0), reason: 'history opens at the active tail');
    final listRect = tester.getRect(find.byKey(const Key('chat_messages_list')));
    return (
      accumulator: accumulator,
      streamed: streamed,
      controller: controller,
      edgePoint: Offset(listRect.right - 2, listRect.center.dy),
    );
  }

  testWidgets('bounded step and boundary activation use revealed geometry', (tester) async {
    final controller = ScrollController();
    final follow = ConversationTailFollow(controller);
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 200,
          child: ListView.builder(
            controller: controller,
            itemBuilder: (_, index) => const SizedBox(height: 10, child: Text('row')),
            itemCount: 80,
          ),
        ),
      ),
    );
    follow.resetForPass();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(follow.isFollowingTail, isFalse);

    // Eligible growth reaches the composer boundary without a new chunk.
    expect(
      follow.followLayoutGrowth(
        eventTop: 50,
        eventBottom: 250,
        visibleTop: 0,
        visibleBottom: 200,
      ),
      isFalse,
      reason: 'not at tail yet; residual is zero after jump',
    );
    expect(follow.isFollowingTail, isTrue);

    final startMax = controller.position.maxScrollExtent;
    controller.jumpTo((startMax - 40).clamp(0, startMax));
    await tester.pump();
    final beforeStep = follow.tailDistance();
    expect(beforeStep, greaterThan(0));
    final first = follow.followTailStep();
    expect(first.moved, isTrue);
    final firstStep = beforeStep - follow.tailDistance();
    expect(firstStep, greaterThan(0));
    expect(firstStep, lessThanOrEqualTo(ConversationTailFollow.maxFollowStepPx));
    final second = follow.followTailStep();
    expect(second.moved, isTrue);
    expect(follow.followFrameCount, 2);

    for (var i = 0; i < 120; i += 1) {
      follow.followTailStep();
    }
    expect(
      follow.tailDistance(),
      lessThanOrEqualTo(ConversationTailFollow.revealTolerance),
    );
    expect(follow.jumpCount, greaterThanOrEqualTo(3));
  });

  testWidgets('a large remaining distance catches up within the declared bounds', (tester) async {
    final controller = ScrollController();
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 200,
          child: ListView.builder(
            controller: controller,
            itemExtent: 24,
            itemCount: 400,
            itemBuilder: (_, __) => const SizedBox(height: 24, child: Text('row')),
          ),
        ),
      ),
    );
    const targets = <({double distance, int frames})>[
      (distance: 500, frames: 36),
      (distance: 1500, frames: 54),
      (distance: 4000, frames: 72),
    ];
    for (final target in targets) {
      controller.jumpTo(controller.position.maxScrollExtent - target.distance);
      await tester.pump();
      final follow = ConversationTailFollow(controller)..isFollowingTail = true;
      var stamp = Duration.zero;
      var frames = 0;
      var previousStep = double.infinity;
      var fallsAfterPeak = true;
      var ninetyFrames = 0;
      while (follow.tailDistance() > ConversationTailFollow.revealTolerance && frames < 300) {
        stamp += const Duration(milliseconds: 16);
        final before = follow.tailDistance();
        follow.followTailStep(timestamp: stamp);
        final step = before - follow.tailDistance();
        frames += 1;
        if (step > previousStep) fallsAfterPeak = false;
        previousStep = step;
        if (ninetyFrames == 0 && follow.tailDistance() <= target.distance * 0.1) {
          ninetyFrames = frames;
        }
      }
      expect(
        follow.tailDistance(),
        lessThanOrEqualTo(ConversationTailFollow.revealTolerance),
        reason: '${target.distance} px arrives at the bottom',
      );
      expect(
        frames,
        lessThanOrEqualTo(target.frames),
        reason: '${target.distance} px within ${target.frames} frames, took $frames',
      );
      expect(ninetyFrames, greaterThan(0));
      expect(
        ninetyFrames,
        lessThanOrEqualTo(24),
        reason: '90% of ${target.distance} px within 0.4 s, took $ninetyFrames frames',
      );
      expect(
        fallsAfterPeak,
        isTrue,
        reason: 'each step is smaller than the one before once it falls',
      );
    }
  });

  testWidgets('one-line growth at steady streaming is not consumed in two frames', (
    tester,
  ) async {
    final controller = ScrollController();
    var itemCount = 30;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 200,
          child: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return ListView.builder(
                controller: controller,
                itemExtent: 24,
                itemCount: itemCount,
                itemBuilder: (_, __) => const SizedBox(height: 24, child: Text('row')),
              );
            },
          ),
        ),
      ),
    );
    final follow = ConversationTailFollow(controller)..resetForPass();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(
      follow.followLayoutGrowth(
        eventTop: 0,
        eventBottom: 300,
        visibleTop: 0,
        visibleBottom: 200,
      ),
      isFalse,
    );
    expect(follow.isFollowingTail, isTrue);

    var previousOffset = controller.offset;
    var maxStep = 0.0;
    for (var cycle = 0; cycle < 12; cycle += 1) {
      itemCount += 1;
      rebuild(() {});
      await tester.pump();
      final tailAfterGrowth = controller.position.maxScrollExtent;
      for (var frame = 0; frame < 4; frame += 1) {
        follow.followTailStep();
        final step = (controller.offset - previousOffset).abs();
        if (step > maxStep) maxStep = step;
        previousOffset = controller.offset;
        if (cycle == 11 && frame == 1) {
          expect(
            controller.offset,
            lessThan(tailAfterGrowth - ConversationTailFollow.revealTolerance),
            reason: 'one new line must spread over the next-growth interval, not two frames',
          );
        }
      }
    }
    expect(
      follow.smoothedTailGrowthPxPerSecond,
      greaterThan(0),
      reason: 'follow velocity tracks the measured tail growth rate',
    );
    expect(maxStep, lessThanOrEqualTo(ConversationTailFollow.maxFollowStepPx + 0.01));
  });

  testWidgets('continuous follow caps each rendered step below line height and 24 px', (
    tester,
  ) async {
    final accumulator = StreamTextAccumulator();
    final seed = List.generate(
      12,
      (index) => 'wrapped paragraph line ${index + 1} with enough words to wrap across several visual lines',
    ).join('\n');
    accumulator.append(seed);
    final busy = _event(
      'streaming-row',
      EventKind.thinking, '',
      status: EventStatus.running,
      runId: 'run-1',
      modelStepId: 'step-1',
    ).copyWith(textView: accumulator.view);
    final initial = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 18; i += 1) _event('answer-$i', EventKind.finalAnswer, 'answer $i\nwith another line'),
      busy,
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      probe: probe,
      initialMessages: initial,
      activityEligible: true,
      followLatestOnOpen: true,
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    final controller = _timelineController(tester);
    final offsets = <double>[controller.offset];
    var maxStep = 0.0;
    var sawScrollingAnimation = false;
    void record() {
      final offset = controller.offset;
      final delta = (offset - offsets.last).abs();
      if (delta > maxStep) maxStep = delta;
      if (controller.position.isScrollingNotifier.value) sawScrollingAnimation = true;
      offsets.add(offset);
    }

    // Grow the stream across many frames without adding any new message rows.
    for (var frame = 0; frame < 90; frame += 1) {
      if (frame % 4 == 0 && frame < 48) {
        accumulator.append(' appended chunk ${frame ~/ 4} with several words to grow the tail\n');
        final next = [
          ...initial.sublist(0, initial.length - 1),
          busy.copyWith(textView: accumulator.view),
        ];
        messagesController.add(next);
      }
      await tester.pump(const Duration(milliseconds: 16));
      record();
    }
    // Drain reveal backlog with no more text; follow must converge while the
    // residual remains after the text stops advancing.
    for (var frame = 0; frame < 90; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      record();
    }
    expect(offsets.last, greaterThan(offsets.first));
    expect(sawScrollingAnimation, isFalse, reason: 'continuous follow uses bounded jumps, not animateTo');
    expect(maxStep, lessThanOrEqualTo(ConversationTailFollow.maxFollowStepPx + 0.01));
    expect(maxStep, lessThan(ConversationTailFollow.manualReturnTolerancePx));

    // Measure one body line height from the rendered wrapped paragraph.
    final paragraphs = tester.renderObjectList<RenderParagraph>(find.byType(RichText));
    final wrapped = paragraphs.firstWhere((paragraph) => paragraph.text.toPlainText().contains('wrapped paragraph'));
    TextStyle? style;
    void findStyle(InlineSpan span) {
      if (style != null) return;
      if (span is TextSpan) {
        if (span.style != null) {
          style = span.style;
          return;
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          findStyle(child);
          if (style != null) return;
        }
      }
    }
    findStyle(wrapped.text);
    final linePainter = TextPainter(
      text: TextSpan(text: 'wrapped line', style: style ?? const TextStyle(fontSize: 14)),
      textDirection: TextDirection.ltr,
      textScaler: wrapped.textScaler,
    )..layout(maxWidth: wrapped.constraints.maxWidth);
    final lineHeight = linePainter.computeLineMetrics().first.height;
    expect(maxStep, lessThan(lineHeight));
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
  });

  testWidgets('a new non-streaming row then paced growth stays in one bounded follow', (
    tester,
  ) async {
    final initial = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 16; i += 1) _event('answer-$i', EventKind.finalAnswer, 'answer $i\nwith another line'),
      _event('active-tail', EventKind.informational, 'active tail'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      probe: probe,
      initialMessages: initial,
      activityEligible: true,
      followLatestOnOpen: true,
    );
    await tester.pump();
    await tester.pump();
    final controller = _timelineController(tester);
    final before = controller.offset;

    var previous = controller.offset;
    var maxStep = 0.0;
    void record() {
      final delta = (controller.offset - previous).abs();
      if (delta > maxStep) maxStep = delta;
      previous = controller.offset;
    }

    // A structurally new non-streaming row follows through the same bounded
    // pixel follower as streamed text instead of a fixed-duration animation.
    final structural = _event('structural-answer', EventKind.finalAnswer, 'a\n' * 30);
    messagesController.add([...initial, structural]);
    for (var frame = 0; frame < 40; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      record();
    }

    // Paced assistant growth joins the same follower without restarting motion.
    final accumulator = StreamTextAccumulator()..append('paced takeover text that keeps growing across frames\n');
    final paced = _event(
      'paced-takeover',
      EventKind.thinking, '',
      status: EventStatus.running,
      runId: 'run-takeover',
      modelStepId: 'step-takeover',
    ).copyWith(textView: accumulator.view);
    messagesController.add([...initial, structural, paced]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    record();
    var sawScrollingAnimation = false;
    for (var frame = 0; frame < 120; frame += 1) {
      if (frame < 24 && frame % 6 == 0) {
        accumulator.append(' more takeover content for bounded motion\n');
        messagesController.add([...initial, structural, paced.copyWith(textView: accumulator.view)]);
      }
      await tester.pump(const Duration(milliseconds: 16));
      if (controller.position.isScrollingNotifier.value) sawScrollingAnimation = true;
      record();
    }
    expect(controller.offset, greaterThan(before));
    expect(sawScrollingAnimation, isFalse, reason: 'follow writes bounded jumps, not animateTo');
    expect(maxStep, lessThanOrEqualTo(_maxFollowStepFor(controller.offset - before)));
  });

  testWidgets('real upward intent releases follow and near-tail manual release rearms', (
    tester,
  ) async {
    final accumulator = StreamTextAccumulator()..append('initial streamed content\n' * 10);
    final busy = _event(
      'streaming-manual',
      EventKind.thinking, '',
      status: EventStatus.running,
      runId: 'run-manual',
      modelStepId: 'step-manual',
    ).copyWith(textView: accumulator.view);
    final initial = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 16; i += 1) _event('answer-$i', EventKind.finalAnswer, 'answer $i\nwith another line'),
      busy,
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      probe: probe,
      initialMessages: initial,
      activityEligible: true,
      followLatestOnOpen: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final controller = _timelineController(tester);

    // Genuine upward drag releases follow.
    final listRect = tester.getRect(find.byKey(const Key('chat_messages_list')));
    final edgePoint = Offset(listRect.right - 2, listRect.center.dy);
    await tester.dragFrom(edgePoint, const Offset(0, 180));
    await tester.pumpAndSettle();
    final releasedOffset = controller.offset;
    accumulator.append(' after release\n');
    messagesController.add([...initial.sublist(0, initial.length - 1), busy.copyWith(textView: accumulator.view)]);
    await tester.pump();
    for (var i = 0; i < 12; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, lessThanOrEqualTo(releasedOffset + 1));

    // Near-tail manual release (within 24 px tolerance) rearms follow.
    final nearTail = controller.position.maxScrollExtent - 14;
    controller.jumpTo(nearTail);
    await tester.pump();
    await tester.dragFrom(edgePoint, const Offset(0, 8), touchSlopY: 0);
    await tester.pumpAndSettle();
    expect(controller.offset, isNonNegative);
    // Follow rearmed on the manual release: subsequent growth advances offset.
    final rearmedOffset = controller.offset;
    accumulator.append(' after rearm with more content to extend the tail\n');
    messagesController.add([...initial.sublist(0, initial.length - 1), busy.copyWith(textView: accumulator.view)]);
    await tester.pump();
    for (var i = 0; i < 140; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, greaterThan(rearmedOffset));
  });

  testWidgets('manual return through real scroll notifications rearms follow while streaming', (
    tester,
  ) async {
    final accumulator = StreamTextAccumulator()..append('streamed seed line with enough words\n');
    final busy = _event(
      'streaming-manual-return',
      EventKind.thinking, '',
      status: EventStatus.running,
      runId: 'run-manual-return',
      modelStepId: 'step-manual-return',
    ).copyWith(textView: accumulator.view);
    final history = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 12; i += 1)
        _event(
          'answer-$i',
          EventKind.finalAnswer,
          List.generate(12, (line) => 'answer $i line $line').join('  \n'),
        ),
      busy,
    ];
    List<CanonicalEvent> streamed() => [
      ...history.sublist(0, history.length - 1),
      busy.copyWith(textView: accumulator.view),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      probe: probe,
      initialMessages: history,
      activityEligible: true,
      followLatestOnOpen: true,
    );
    for (var frame = 0; frame < 120; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final controller = _timelineController(tester);
    expect(controller.offset, greaterThan(0), reason: 'history opens at the active tail');
    final beforeUp = controller.offset;
    final listFinder = find.byKey(const Key('chat_messages_list'));
    final listRect = tester.getRect(listFinder);
    final edgePoint = Offset(listRect.right - 2, listRect.center.dy);

    // Real upward drag releases follow; streaming snapshots arrive during the
    // gesture, as they do in the live app.
    final up = await tester.startGesture(edgePoint);
    await up.moveBy(const Offset(0, 120));
    await tester.pump(const Duration(milliseconds: 16));
    messagesController.add(streamed());
    await tester.pump(const Duration(milliseconds: 16));
    await up.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 16));
    messagesController.add(streamed());
    await tester.pump(const Duration(milliseconds: 16));
    await up.up();
    for (var frame = 0; frame < 80; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final releasedOffset = controller.offset;
    expect(releasedOffset, lessThan(beforeUp - 1), reason: 'upward drag scrolls away');
    accumulator.append(' more content while released\n');
    messagesController.add(streamed());
    for (var frame = 0; frame < 20; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, lessThanOrEqualTo(releasedOffset + 1));
    // Drain the reveal backlog before returning so tail growth during the
    // return drag is deterministic; streaming snapshots still arrive mid-drag.
    for (var frame = 0; frame < 400; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    // Drag back down to the bottom while streaming notifications continue.
    final down = await tester.startGesture(edgePoint);
    for (var step = 0; step < 4; step += 1) {
      await down.moveBy(const Offset(0, -80));
      await tester.pump(const Duration(milliseconds: 16));
      if (step == 1 || step == 3) messagesController.add(streamed());
      await tester.pump(const Duration(milliseconds: 16));
    }
    await down.up();
    for (var frame = 0; frame < 20; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final rearmedOffset = controller.offset;
    expect(
      controller.position.maxScrollExtent - rearmedOffset,
      lessThanOrEqualTo(ConversationTailFollow.manualReturnTolerancePx + 1),
      reason: 'manual drag reaches the tail',
    );

    // Streaming continues: re-armed follow must keep advancing to the new tail.
    final tailBefore = controller.position.maxScrollExtent;
    for (var cycle = 0; cycle < 20; cycle += 1) {
      accumulator.append('\ncontinued line $cycle with enough words to grow the tail');
      messagesController.add(streamed());
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var frame = 0; frame < 120; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.position.maxScrollExtent, greaterThan(tailBefore));
    expect(
      controller.offset,
      greaterThan(rearmedOffset),
      reason: 'follow must re-arm after a manual return during streaming',
    );
    expect(
      controller.offset,
      moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1),
    );
  });

  testWidgets('desktop mouse wheel releases upward and re-arms on return while streaming', (tester) async {
    final fixture = await prepareStreamingReturn(tester, 'wheel-return');
    final accumulator = fixture.accumulator;
    final streamed = fixture.streamed;
    final controller = fixture.controller;
    final edgePoint = fixture.edgePoint;
    final beforeUp = controller.offset;
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(edgePoint));

    Future<void> wheel(double deltaY) async {
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: edgePoint,
          scrollDelta: Offset(0, deltaY),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }

    await wheel(-120);
    for (var frame = 0; frame < 40; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final releasedOffset = controller.offset;
    expect(releasedOffset, lessThan(beforeUp - 1), reason: 'upward wheel scrolls away');
    accumulator.append(' more content while released\n');
    messagesController.add(streamed());
    for (var frame = 0; frame < 20; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, lessThanOrEqualTo(releasedOffset + 1));
    for (var frame = 0; frame < 300; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    var guard = 0;
    while (controller.position.maxScrollExtent - controller.offset > 1 && guard < 40) {
      guard += 1;
      await wheel(90);
      if (guard == 2 || guard == 5) messagesController.add(streamed());
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var frame = 0; frame < 20; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final rearmedOffset = controller.offset;
    expect(
      controller.position.maxScrollExtent - rearmedOffset,
      lessThanOrEqualTo(ConversationTailFollow.manualReturnTolerancePx + 1),
      reason: 'wheel return reaches the tail',
    );

    final tailBefore = controller.position.maxScrollExtent;
    for (var cycle = 0; cycle < 20; cycle += 1) {
      accumulator.append('\nwheel continued line $cycle with enough words to grow the tail');
      messagesController.add(streamed());
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var frame = 0; frame < 120; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.position.maxScrollExtent, greaterThan(tailBefore));
    expect(
      controller.offset,
      greaterThan(rearmedOffset),
      reason: 'follow must re-arm after wheel return during streaming',
    );
    expect(
      controller.offset,
      moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1),
    );
  });

  testWidgets('desktop trackpad pan-zoom releases upward and re-arms on return while streaming', (tester) async {
    final fixture = await prepareStreamingReturn(tester, 'trackpad-return');
    final accumulator = fixture.accumulator;
    final streamed = fixture.streamed;
    final controller = fixture.controller;
    final edgePoint = fixture.edgePoint;
    final beforeUp = controller.offset;
    final trackpad = TestPointer(2, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(trackpad.panZoomStart(edgePoint));
    await tester.sendEventToBinding(trackpad.panZoomUpdate(edgePoint, pan: const Offset(0, 160)));
    await tester.pump(const Duration(milliseconds: 16));
    messagesController.add(streamed());
    await tester.pump(const Duration(milliseconds: 16));
    await tester.sendEventToBinding(trackpad.panZoomEnd());
    for (var frame = 0; frame < 80; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final releasedOffset = controller.offset;
    expect(releasedOffset, lessThan(beforeUp - 1), reason: 'upward trackpad scrolls away');
    accumulator.append(' more content while released\n');
    messagesController.add(streamed());
    for (var frame = 0; frame < 20; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, lessThanOrEqualTo(releasedOffset + 1));
    for (var frame = 0; frame < 300; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    final returnPad = TestPointer(3, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(returnPad.panZoomStart(edgePoint));
    var pan = 0.0;
    var guard = 0;
    while (controller.position.maxScrollExtent - controller.offset > 1 && guard < 40) {
      guard += 1;
      pan -= 90;
      await tester.sendEventToBinding(returnPad.panZoomUpdate(edgePoint, pan: Offset(0, pan)));
      await tester.pump(const Duration(milliseconds: 16));
      if (guard == 2 || guard == 5) messagesController.add(streamed());
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.sendEventToBinding(returnPad.panZoomEnd());
    for (var frame = 0; frame < 20; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final rearmedOffset = controller.offset;
    expect(
      controller.position.maxScrollExtent - rearmedOffset,
      lessThanOrEqualTo(ConversationTailFollow.manualReturnTolerancePx + 1),
      reason: 'trackpad return reaches the tail',
    );

    final tailBefore = controller.position.maxScrollExtent;
    for (var cycle = 0; cycle < 20; cycle += 1) {
      accumulator.append('\ntrackpad continued line $cycle with enough words to grow the tail');
      messagesController.add(streamed());
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var frame = 0; frame < 120; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.position.maxScrollExtent, greaterThan(tailBefore));
    expect(
      controller.offset,
      greaterThan(rearmedOffset),
      reason: 'follow must re-arm after trackpad return during streaming',
    );
    expect(
      controller.offset,
      moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1),
    );
  });

  testWidgets('committed reveal geometry activates bounded follow without another chunk', (tester) async {
    final accumulator = StreamTextAccumulator()..append('seed');
    final busy = _event(
      'burst-row',
      EventKind.thinking, '',
      status: EventStatus.running,
      runId: 'run-burst',
      modelStepId: 'step-burst',
    ).copyWith(textView: accumulator.view);
    final initial = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      busy,
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      probe: probe,
      initialMessages: initial,
      activityEligible: true,
      followLatestOnOpen: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final controller = _timelineController(tester);
    expect(controller.offset, 0, reason: 'short content opens without tail follow');

    accumulator.append(List.generate(
      28,
      (index) => '\nburst line $index with enough words to wrap across the viewport width',
    ).join());
    messagesController.add([
      initial.first,
      busy.copyWith(textView: accumulator.view),
    ]);
    await tester.pump();

    var previous = controller.offset;
    var maxStep = 0.0;
    for (var frame = 0; frame < 260; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      final delta = (controller.offset - previous).abs();
      if (delta > maxStep) maxStep = delta;
      previous = controller.offset;
    }
    expect(controller.offset, greaterThan(0), reason: 'revealed text crosses the composer');
    expect(maxStep, lessThanOrEqualTo(ConversationTailFollow.maxFollowStepPx + 0.01));
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
  });

  testWidgets('same-ID completion flushes text but converges with bounded follow', (tester) async {
    final accumulator = StreamTextAccumulator()..append('streamed start');
    final busy = _event(
      'completion-row',
      EventKind.thinking, '',
      status: EventStatus.running,
      runId: 'run-completion',
      modelStepId: 'step-completion',
    ).copyWith(textView: accumulator.view);
    final history = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 18; i += 1) _event('answer-$i', EventKind.finalAnswer, 'answer $i\nwith another line'),
      busy,
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      probe: probe,
      initialMessages: history,
      activityEligible: true,
      followLatestOnOpen: true,
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    final controller = _timelineController(tester);
    accumulator.append(
      '${List.generate(20, (index) => '\ncompleted line $index with enough words to add height').join()}\ncompleted end',
    );
    final before = controller.offset;
    messagesController.add([
      ...history.sublist(0, history.length - 1),
      busy.copyWith(status: EventStatus.done, text: accumulator.materialize()),
    ]);
    await tester.pump();

    var previous = before;
    var maxStep = 0.0;
    for (var frame = 0; frame < 90; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      final delta = (controller.offset - previous).abs();
      if (delta > maxStep) maxStep = delta;
      previous = controller.offset;
    }
    expect(maxStep, lessThanOrEqualTo(_maxFollowStepFor(controller.offset - before)));
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
  });

  testWidgets('rows that appear or grow at the tail follow in bounded steps', (tester) async {
    final history = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 16; i += 1)
        _event('answer-$i', EventKind.finalAnswer, 'answer $i\nwith another line'),
    ];
    final accumulator = StreamTextAccumulator()..append('streaming tail content\n');
    final running = _event(
      'running-tail',
      EventKind.thinking,
      '',
      status: EventStatus.running,
      runId: 'run-tail',
      modelStepId: 'step-tail',
    ).copyWith(textView: accumulator.view);
    final toolRunning = _event(
      'tool-1',
      EventKind.toolCall,
      '',
      status: EventStatus.running,
      runId: 'run-tail',
    ).copyWith(
      tool: {
        'name': 'mystery_tool',
        'input': {'command': List.generate(10, (i) => '--flag-$i').join(' ')},
      },
    );
    final toolResult = toolRunning.copyWith(
      status: EventStatus.done,
      tool: {
        'name': 'mystery_tool',
        'input': {'query': 'needle'},
        'output': List.generate(20, (i) => 'result line $i').join('\n'),
      },
    );
    final notice = _event('notice-1', EventKind.informational, 'notice line\n' * 3);
    final noticeTall = _event('notice-1', EventKind.informational, 'notice line\n' * 20);
    final compaction = _event(
      'compaction-1',
      EventKind.informational,
      'compaction summary line\n' * 3,
    ).copyWith(metadata: {'compaction_event': true, 'compaction_status': 'completed'});
    final userMessage = _event(
      'user-2',
      EventKind.userMessage,
      List.generate(90, (i) => 'follow-up prompt line $i').join('\n'),
    );
    final completedAnswer = _event(
      'completed-answer',
      EventKind.finalAnswer,
      'answer done\nwith another line',
    );

    final cases = <({String name, List<CanonicalEvent> before, List<CanonicalEvent> after})>[
      (name: 'tool start', before: [...history, completedAnswer], after: [...history, completedAnswer, toolRunning]),
      (name: 'tool result row', before: [...history, completedAnswer], after: [...history, completedAnswer, toolResult]),
      (
        name: 'notice grows in place',
        before: [...history, notice],
        after: [...history, noticeTall],
      ),
      (name: 'notice row', before: [...history, running], after: [...history, running, notice]),
      (name: 'compaction row', before: [...history, running], after: [...history, running, compaction]),
      (name: 'user message', before: [...history, running], after: [...history, running, userMessage]),
      (
        name: 'finished answer',
        before: [...history, running],
        after: [
          ...history,
          running.copyWith(
            status: EventStatus.done,
            text:
                '${accumulator.materialize()}${List.generate(20, (i) => '\nfinal line $i with enough words to add height').join()}',
          ),
        ],
      ),
    ];

    for (final entry in cases) {
      await _pumpBrainActivityView(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        messagesController: messagesController,
        probe: probe,
        initialMessages: entry.before,
        activityEligible: true,
        followLatestOnOpen: true,
      );
      for (var frame = 0; frame < 120; frame += 1) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final controller = _timelineController(tester);
      if (controller.position.maxScrollExtent - controller.offset > 0.5) {
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pump();
      }
      expect(
        controller.position.maxScrollExtent - controller.offset,
        lessThanOrEqualTo(0.5),
        reason: '${entry.name}: opens at the active tail',
      );

      final startOffset = controller.offset;
      var previous = controller.offset;
      var maxStep = 0.0;
      messagesController.add(entry.after);
      for (var frame = 0; frame < 120; frame += 1) {
        await tester.pump(const Duration(milliseconds: 16));
        final delta = (controller.offset - previous).abs();
        if (delta > maxStep) maxStep = delta;
        previous = controller.offset;
      }
      final moved = previous - startOffset;
      expect(previous, greaterThan(startOffset), reason: '${entry.name}: the tail moved');
      expect(
        controller.position.maxScrollExtent - controller.offset,
        lessThanOrEqualTo(1),
        reason: '${entry.name}: arrives at the bottom',
      );
      expect(
        maxStep,
        lessThanOrEqualTo(_maxFollowStepFor(moved)),
        reason: '${entry.name}: no step exceeds the follow curve for the distance',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('reduced motion toggle keeps the paced reveal mounted without replay', (tester) async {
    final accumulator = StreamTextAccumulator()
      ..append(
        'alpha line with enough words to pace slowly across several frames\n'
        'beta line with enough words to pace slowly across several frames\n'
        'gamma line with enough words to pace slowly across several frames\n'
        'END_VISIBLE\n',
      );
    final busy = _event(
      'motion-row',
      EventKind.finalAnswer, '',
      status: EventStatus.running,
      runId: 'run-motion',
      modelStepId: 'step-motion',
    ).copyWith(textView: accumulator.view);
    final initial = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      busy,
    ];
    Future<void> pumpTimeline({bool? disableAnimations}) {
      return _pumpBrainActivityView(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        messagesController: messagesController,
        probe: probe,
        initialMessages: initial,
        activityEligible: true,
        followLatestOnOpen: true,
        disableAnimations: disableAnimations,
      );
    }

    await pumpTimeline(disableAnimations: false);
    await tester.pump();
    await tester.pump();
    expect(find.byType(StreamedMarkdownReveal), findsOneWidget);
    final revealState = tester.state(find.byType(StreamedMarkdownReveal));
    for (var frame = 0; frame < 30; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      if (_visibleTimelineText(tester).isNotEmpty) break;
    }
    final partial = _visibleTimelineText(tester);
    expect(partial, isNotEmpty);
    expect(partial, isNot(contains('END_VISIBLE')));

    await pumpTimeline(disableAnimations: true);
    await tester.pump();
    expect(_visibleTimelineText(tester), contains('END_VISIBLE'));
    expect(
      identical(tester.state(find.byType(StreamedMarkdownReveal)), revealState),
      isTrue,
      reason: 'reduced motion keeps the paced state mounted',
    );

    await pumpTimeline(disableAnimations: false);
    await tester.pump();
    expect(_visibleTimelineText(tester), contains('END_VISIBLE'));
    expect(
      identical(tester.state(find.byType(StreamedMarkdownReveal)), revealState),
      isTrue,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      _visibleTimelineText(tester),
      contains('END_VISIBLE'),
      reason: 'toggle-off never hides or replays already visible text',
    );
  });

  group('Scoped flush lifecycle', () {
    testWidgets('UI Stop flushes before transport completes and bypasses the run', (tester) async {
      final accumulator = StreamTextAccumulator()..append('stop flush content ${'x' * 300} END_MARKER');
      final busy = _event(
        'stop-assistant',
        EventKind.thinking, '',
        status: EventStatus.running,
        runId: 'run-stop',
        modelStepId: 'step-stop',
      ).copyWith(textView: accumulator.view);
      final initial = [
        _event('user-1', EventKind.userMessage, 'current prompt'),
        busy,
      ];
      final stopCompleter = Completer<void>();
      var stopCalls = 0;
      await _pumpBrainActivityView(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        messagesController: messagesController,
        probe: probe,
        initialMessages: initial,
        activityEligible: true,
        followLatestOnOpen: true,
        onStop: () {
          stopCalls += 1;
          // Transport future remains unresolved while presentation is checked.
          unawaited(stopCompleter.future);
        },
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(_visibleTimelineText(tester), isNot(contains('END_MARKER')));
      final panel = tester.widget<ConversationInputPanel>(find.byType(ConversationInputPanel));
      expect(panel.onStop, isNotNull);
      panel.onStop!();
      await tester.pump();
      await tester.pump();
      expect(stopCalls, 1);
      expect(stopCompleter.isCompleted, isFalse);
      expect(_visibleTimelineText(tester), contains('END_MARKER'));

      // Subsequent deltas on the same run stay unpaced even while running.
      accumulator.append(' subsequent delta after stop');
      messagesController.add([...initial.sublist(0, initial.length - 1), busy.copyWith(textView: accumulator.view)]);
      await tester.pump();
      expect(_visibleTimelineText(tester), contains('subsequent delta after stop'));
    });

    testWidgets('current-run error flushes a still-running assistant and pending navigation bypasses rows', (
      tester,
    ) async {
      final accumulator = StreamTextAccumulator()..append('streamed before error '.padRight(400, 'y'));
      final busy = _event(
        'err-assistant',
        EventKind.finalAnswer, '',
        status: EventStatus.running,
        runId: 'run-err',
        modelStepId: 'step-err',
      ).copyWith(textView: accumulator.view);
      final initial = [
        _event('user-1', EventKind.userMessage, 'current prompt'),
        busy,
      ];
      await _pumpBrainActivityView(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        messagesController: messagesController,
        probe: probe,
        initialMessages: initial,
        activityEligible: true,
        followLatestOnOpen: true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(_visibleTimelineText(tester), isNot(contains('streamed before error')));

      final error = _event(
        'err-event',
        EventKind.error, '',
        status: EventStatus.done,
        runId: 'run-err',
      ).copyWith(text: 'provider failed');
      messagesController.add([...initial, error]);
      await tester.pump();
      expect(_visibleTimelineText(tester), contains('streamed before error'));

      // Pending navigation: composer targets another session, old row flushes.
      final pendingAccumulator = StreamTextAccumulator()..append('pending nav content '.padRight(300, 'z'));
      final pendingBusy = _event(
        'pending-assistant',
        EventKind.thinking, '',
        status: EventStatus.running,
        runId: 'run-pending',
        modelStepId: 'step-pending',
      ).copyWith(textView: pendingAccumulator.view);
      await _pumpBrainActivityView(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        messagesController: messagesController,
        probe: probe,
        initialMessages: [
          _event('user-1', EventKind.userMessage, 'current prompt'),
          pendingBusy,
        ],
        activityEligible: true,
        composerSessionId: 'session-2',
      );
      await tester.pump();
      expect(_visibleTimelineText(tester), contains('pending nav content'));
    });

    testWidgets('same-ID completion and distinct-ID settle render full canonical text first frame', (
      tester,
    ) async {
      final accumulator = StreamTextAccumulator()..append('same id streamed content '.padRight(400, 's'));
      final busy = _event(
        'same-id',
        EventKind.finalAnswer, '',
        status: EventStatus.running,
        runId: 'run-same',
        modelStepId: 'step-same',
      ).copyWith(textView: accumulator.view);
      final initial = [
        _event('user-1', EventKind.userMessage, 'current prompt'),
        busy,
      ];
      await _pumpBrainActivityView(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        messagesController: messagesController,
        probe: probe,
        initialMessages: initial,
        activityEligible: true,
        followLatestOnOpen: true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(_visibleTimelineText(tester), isNot(contains('same id streamed content')));

      messagesController.add([
        initial[0],
        busy.copyWith(status: EventStatus.done, text: '${accumulator.materialize()} completed'),
      ]);
      await tester.pump();
      expect(_visibleTimelineText(tester), contains('same id streamed content'));
      expect(_visibleTimelineText(tester), contains('completed'));

      // Distinct-ID settle: new row first build is full canonical, no stale prefix.
      final settledAccumulator = StreamTextAccumulator()..append('distinct id settled canonical '.padRight(300, 'd'));
      final settledRow = _event(
        'distinct-id-settled',
        EventKind.finalAnswer, '',
        status: EventStatus.done,
        runId: 'run-settle',
        modelStepId: 'step-settle',
      ).copyWith(textView: settledAccumulator.view);
      messagesController.add([initial[0], settledRow]);
      await tester.pump();
      expect(find.byKey(const ValueKey('distinct-id-settled')), findsOneWidget);
      expect(_visibleTimelineText(tester), contains('distinct id settled canonical'));
      expect(_visibleTimelineText(tester), isNot(contains('same id streamed content')));
    });

    testWidgets('removed running row does not publish or materialize in dispose', (tester) async {
      final accumulator = StreamTextAccumulator()..append('removed row content '.padRight(400, 'r'));
      final busy = _event(
        'removed-row',
        EventKind.thinking, '',
        status: EventStatus.running,
        runId: 'run-removed',
        modelStepId: 'step-removed',
      ).copyWith(textView: accumulator.view);
      final initial = [
        _event('user-1', EventKind.userMessage, 'current prompt'),
        busy,
      ];
      await _pumpBrainActivityView(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        messagesController: messagesController,
        probe: probe,
        initialMessages: initial,
        activityEligible: true,
        followLatestOnOpen: true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final readsBeforeRemoval = probe.prefixMaterializationReads;
      messagesController.add([initial[0]]);
      await tester.pump();
      expect(find.byKey(const ValueKey('removed-row')), findsNothing);
      expect(probe.prefixMaterializationReads, lessThanOrEqualTo(readsBeforeRemoval + 1));
      expect(tester.takeException(), isNull);
    });
  });
}

int _pumpCounter = 0;

/// Largest single step the shared follow curve allows for [movedPx]: the text
/// cap below the catch-up crossover, the catch-up share above it, plus the
/// tolerated unconsumed residual.
double _maxFollowStepFor(double movedPx) {
  final catchUpBound = ConversationTailFollow.followCatchUpSharePerFrame * movedPx;
  return (catchUpBound > ConversationTailFollow.maxFollowStepPx
          ? catchUpBound
          : ConversationTailFollow.maxFollowStepPx) +
      ConversationTailFollow.revealTolerance;
}

CanonicalEvent _event(
  String id,
  EventKind kind,
  String text, {
  EventStatus status = EventStatus.done,
  String? runId,
  String? modelStepId,
}) {
  return CanonicalEvent(
    id: id,
    kind: kind,
    status: status,
    text: text,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    runId: runId,
    modelStepId: modelStepId,
  );
}


Future<void> _pumpBrainActivityView(
  WidgetTester tester, {
  required TestDeviceCubit agentCubit,
  required SessionCubit sessionCubit,
  required SessionMessagesCubit sessionMessagesCubit,
  required DeviceCapabilitiesStore capabilities,
  required StreamController<List<CanonicalEvent>> messagesController,
  required MarkdownRenderProbe probe,
  required List<CanonicalEvent> initialMessages,
  String sessionId = 'session-1',
  String? composerSessionId,
  bool activityEligible = false,
  SessionExecutionSnapshot? executionSnapshot,
  bool followLatestOnOpen = false,
  bool? disableAnimations,
  VoidCallback? onStop,
}) {
  final widget = BrainActivityView(
    messagesStream: messagesController.stream,
    initialMessages: initialMessages,
    onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
    onStop: onStop,
    sessionId: sessionId,
    composerSessionId: composerSessionId ?? sessionId,
    activityEligible: activityEligible,
    executionSnapshot: executionSnapshot,
    followLatestOnOpen: followLatestOnOpen,
    visualState: ConversationVisualState.activeSession,
  );
  return pumpTestApp(
    tester,
    agentCubit: agentCubit,
    sessionCubit: sessionCubit,
    sessionMessagesCubit: sessionMessagesCubit,
    capabilities: capabilities,
    child: SizedBox(
      width: 800,
      height: 600,
      child: MarkdownRenderScope(
        scopeKey: 'timeline-scope-${_pumpCounter++}',
        probe: probe,
        child: disableAnimations == null
            ? widget
            : Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    disableAnimations: disableAnimations,
                  ),
                  child: widget,
                ),
              ),
      ),
    ),
  );
}

ScrollController _timelineController(WidgetTester tester) {
  return tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
}

String _visibleTimelineText(WidgetTester tester) {
  final buffer = StringBuffer();
  for (final richText in tester.widgetList<RichText>(find.byType(RichText))) {
    void walk(InlineSpan span) {
      if (span is TextSpan) {
        buffer.write(span.text ?? '');
        span.children?.forEach(walk);
      }
    }

    walk(richText.text);
  }
  return buffer.toString();
}


class _TestSessionMessagesCubit extends SessionMessagesCubit {
  _TestSessionMessagesCubit({
    required super.agentCubit,
    required super.sessionCubit,
    required super.conversationRepository,
    required super.preferencesRepository,
  });

  void emitState(SessionMessagesState state) => emit(state);
}
