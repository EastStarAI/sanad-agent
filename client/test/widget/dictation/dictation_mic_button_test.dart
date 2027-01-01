import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/widgets/stop_action_button.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_audio_capture.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_mic_button.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

class _Transport implements DictationTransport {
  final StreamController<Map<String, dynamic>> eventsController =
      StreamController<Map<String, dynamic>>.broadcast();
  final List<String> commands = <String>[];
  final List<Map<String, dynamic>> payloads = <Map<String, dynamic>>[];

  Map<String, dynamic>? payloadFor(String event) {
    for (var i = commands.length - 1; i >= 0; i--) {
      if (commands[i] == event) return payloads[i];
    }
    return null;
  }

  @override
  Stream<Map<String, dynamic>> get events => eventsController.stream;

  @override
  bool get isOpen => true;

  @override
  void sendCommand(String event, [Map<String, dynamic> payload = const {}]) {
    commands.add(event);
    payloads.add(payload);
  }

  @override
  void sendAudio(List<int> pcm16) {}

  @override
  Future<void> close() async {
    // The fake resolver hands the same transport to every session, so the event
    // stream stays open across sessions like a fresh daemon connection would.
  }
}

class _Capture implements DictationCapture {
  final StreamController<List<int>> controller =
      StreamController<List<int>>.broadcast();
  bool started = false;
  bool stopped = false;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<Stream<List<int>>> start() async {
    started = true;
    return controller.stream;
  }

  @override
  Future<void> stop() async {
    stopped = true;
    started = false;
    // The real recorder closes its stream on stop, which is how the cubit knows
    // the last frames were handed over before it tells the daemon to decode.
    if (!controller.isClosed) await controller.close();
  }

  @override
  Future<void> dispose() async {
    if (!controller.isClosed) await controller.close();
  }
}

void main() {
  final device = DeviceConfig(id: 'dev-1', name: 'Device', isOnline: true);

  late _Transport transport;
  late _Capture capture;
  late DictationCubit cubit;
  late SlashCommandTextController chatController;

  /// The Client's own clock, moved by a test to age the daemon's projection.
  late DateTime now;

  setUp(() {
    transport = _Transport();
    capture = _Capture();
    now = DateTime(2026, 11, 9, 12, 30);
    cubit = DictationCubit(
      resolver: _Resolver(transport),
      capture: capture,
      sessionIdFactory: () => 's1',
      now: () => now,
    );
    chatController = SlashCommandTextController();
  });

  tearDown(() async {
    chatController.dispose();
    await cubit.close();
    await transport.eventsController.close();
  });

  /// Seeds the daemon state a real session would have: one installed model.
  Future<void> seedReadyModel(WidgetTester tester) async {
    // The status round-trip resolves only once the reply is pumped through, so
    // the request is started here and awaited after the event lands.
    final pending = cubit.refreshStatus(device);
    await tester.pump();
    transport.eventsController.add({
      'event': 'stt_status',
      'supported': true,
      'selected': 'whisper-base-int8',
      'models': [
        {
          'id': 'whisper-base-int8',
          'name': 'Whisper Base Int8',
          'hosted': true,
          'installed': true,
        },
      ],
    });
    await tester.pump();
    await pending;
    await tester.pump();
  }

  /// Completes the daemon handshake that unlocks capture: the session is
  /// "listening" only once the recognizer reports it is loaded.
  Future<void> emitReady(WidgetTester tester) async {
    transport.eventsController.add({
      'event': 'dictation_ready',
      'model_id': 'whisper-base-int8',
      'load_ms': 12,
    });
    await tester.pump();
    await tester.pump();
  }

  /// Gives the session teardown real event-loop turns: cancelling stream
  /// subscriptions cannot complete on the fake clock alone.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  /// Starts a session through the button and waits for the ready handshake.
  Future<void> startSession(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    await emitReady(tester);
  }

  Widget build({Object? scopeKey}) {    return MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en'), Locale('ar')],
      home: Scaffold(
        body: BlocProvider.value(
          value: cubit,
          child: DictationMicButton(
            chatController: chatController,
            device: device,
            scopeKey: scopeKey,
          ),
        ),
      ),
    );
  }

  testWidgets('renders the composer mic button', (tester) async {
    await tester.pumpWidget(build());
    expect(find.byKey(const Key('dictation_mic_btn')), findsOneWidget);
  });

  testWidgets('matches the send button footprint (36 px)', (tester) async {
    await tester.pumpWidget(build());
    final size = tester.getSize(
      find.ancestor(
        of: find.byKey(const Key('dictation_mic_btn')),
        matching: find.byType(SizedBox),
      ).first,
    );
    expect(size.width, 36);
    expect(size.height, 36);
  });

  testWidgets('says it is not ready before a model is installed', (tester) async {
    await tester.pumpWidget(build());
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, contains('not ready'));
    expect(find.byKey(const Key('dictation_mic_btn')), findsOneWidget);
  });

  testWidgets('pressing the mic starts a dictation session', (tester) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);

    await startSession(tester);

    expect(transport.commands, contains('start'));
    expect(capture.started, isTrue);
    expect(cubit.state.status, DictationStatus.listening);
  });

  testWidgets('a disabled device still shows the button as inert', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en'), Locale('ar')],
        home: Scaffold(
          body: BlocProvider.value(
            value: cubit,
            child: DictationMicButton(
              chatController: chatController,
              device: null,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();

    expect(transport.commands, isEmpty);
    expect(capture.started, isFalse);
  });

  testWidgets('finalized text lands in the composer at the caret', (tester) async {
    chatController.text = 'قبل ';
    chatController.selection = const TextSelection.collapsed(offset: 4);

    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await startSession(tester);

    transport.eventsController
        .add({'event': 'dictation_final', 'seq': 1, 'text': 'السلام عليكم'});
    await tester.pump();
    await tester.pump();

    expect(chatController.text, 'قبل السلام عليكم');
  });

  testWidgets('long press while recording keeps the take and applies the choice next time', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    final pending = cubit.refreshStatus(device);
    await tester.pump();
    transport.eventsController.add({
      'event': 'stt_status',
      'supported': true,
      'selected': 'model-a',
      'ready': true,
      'models': [
        {
          'id': 'model-a',
          'name': 'Model A',
          'hosted': true,
          'installed': true,
        },
        {
          'id': 'model-b',
          'name': 'Model B',
          'hosted': true,
          'installed': true,
        },
      ],
    });
    await tester.pump();
    await pending;
    await tester.pump();

    await startSession(tester);
    transport.eventsController.add({
      'event': 'dictation_final',
      'seq': 1,
      'text': 'جاري التسجيل',
    });
    await tester.pump();
    await tester.pump();
    expect(chatController.text, 'جاري التسجيل');
    expect(cubit.state.isActive, isTrue);

    transport.commands.clear();
    await tester.longPress(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(const Key('dictation_model_sheet')), findsOneWidget);
    expect(cubit.state.isActive, isTrue);
    expect(transport.commands, isNot(contains('cancel')));
    expect(chatController.text, 'جاري التسجيل');

    await tester.tap(find.byKey(const Key('dictation_use_model-b')));
    await tester.pump();
    expect(transport.commands, contains('select'));
    expect(cubit.state.isActive, isTrue);
    expect(chatController.text, 'جاري التسجيل');

    transport.eventsController.add({
      'event': 'stt_status',
      'supported': true,
      'selected': 'model-b',
      'ready': true,
      'models': [
        {
          'id': 'model-a',
          'name': 'Model A',
          'hosted': true,
          'installed': true,
        },
        {
          'id': 'model-b',
          'name': 'Model B',
          'hosted': true,
          'installed': true,
        },
      ],
    });
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(const Key('dictation_model_sheet')), findsNothing);
    expect(cubit.state.model.selectedModelId, 'model-b');
    expect(cubit.state.isActive, isTrue);
    expect(chatController.text, 'جاري التسجيل');

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await settle(tester);
    transport.eventsController.add({'event': 'dictation_done', 'segments': 0});
    await settle(tester);
    expect(cubit.state.status, DictationStatus.idle);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('cancel returns the composer to its pre-session text', (tester) async {
    chatController.text = 'draft: ';
    chatController.selection = const TextSelection.collapsed(offset: 7);

    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await startSession(tester);

    transport.eventsController
        .add({'event': 'dictation_final', 'seq': 1, 'text': 'dictated'});
    await tester.pump();
    await tester.pump();
    expect(chatController.text, 'draft: dictated');

    await tester.runAsync(() => cubit.cancel());
    await tester.pump();
    await tester.pump();

    expect(chatController.text, 'draft: ');
    expect(chatController.selection.baseOffset, lessThanOrEqualTo(7));
  });

  testWidgets('the button becomes a Stop control at the press with a loading mark', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);

    // Capture opens at the press: the session control is already a Stop while
    // the recognizer loads, and the recording surface carries the loading mark.
    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    expect(cubit.state.status, DictationStatus.preparing);
    expect(find.byType(StopActionButton), findsOneWidget);
    expect(find.byIcon(Icons.stop_circle_outlined), findsOneWidget);
    expect(find.byKey(const Key('dictation_level')), findsNothing);
    expect(find.byKey(const Key('dictation_elapsed')), findsNothing);

    await emitReady(tester);
    // The meter moved to the composer row, so the button is the shared stop
    // control: no bars inside it, the product's own stop glyph, and its tooltip
    // is the only label it carries.
    expect(
      find.descendant(
        of: find.byKey(const Key('dictation_mic_btn')),
        matching: find.byKey(const Key('dictation_level')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('dictation_mic_btn')),
        matching: find.byIcon(Icons.stop_circle_outlined),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('dictation_elapsed')), findsNothing);
  });

  testWidgets('pressing the stop control before ready stops the session', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    expect(cubit.state.status, DictationStatus.preparing);
    expect(capture.started, isTrue);

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await settle(tester);

    expect(transport.commands, isNot(contains('stop')));
    expect(transport.commands, contains('start'));
    expect(cubit.state.status, DictationStatus.finalizing);
    expect(capture.stopped, isTrue);

    transport.eventsController.add({
      'event': 'dictation_ready',
      'model_id': 'whisper-base-int8',
      'load_ms': 12,
    });
    await settle(tester);
    expect(transport.commands, containsAllInOrder(['start', 'stop']));

    transport.eventsController.add({'event': 'dictation_done', 'segments': 0});
    await settle(tester);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('while listening, the stop control is the shared stop design', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await startSession(tester);

    final stop = find.byKey(const Key('dictation_mic_btn'));
    // One design, one owner: the control that ends a dictation session is the
    // same widget that ends a reply, so the two can never drift apart again.
    expect(find.byType(StopActionButton), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byIcon(Icons.stop_circle_outlined),
        matching: find.byType(StopActionButton),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: stop,
        matching: find.byIcon(Icons.stop_circle_outlined),
      ),
      findsOneWidget,
    );

    // Sharing the design must not share the action: this still stops dictation.
    transport.commands.clear();
    await tester.tap(stop);
    await settle(tester);
    expect(transport.commands, contains('stop'));

    // The stop arms a drain timeout; let the daemon close the session so no
    // timer outlives the test.
    transport.eventsController.add({'event': 'dictation_done', 'segments': 0});
    await settle(tester);
    expect(cubit.state.status, DictationStatus.idle);

    // A drain with no speech announces a notice, which owns a real auto-close
    // timer; let it fire so none outlives the test.
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a press starts recording when a model is ready', (tester) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    expect(cubit.state.model.isReady, isTrue);

    await startSession(tester);

    expect(transport.commands, contains('start'));
    expect(cubit.state.status, DictationStatus.listening);
  });

  testWidgets('a press without a ready model does not start recording', (tester) async {
    await tester.pumpWidget(build());

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    // The first press asks the daemon for its status and waits for the reply
    // (or its 4s fallback) before deciding it cannot record.
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));

    expect(transport.commands, isNot(contains('start')));
    expect(find.byKey(const Key('dictation_model_sheet')), findsOneWidget);
  });

  testWidgets('a press spends no round trip on a fresh model projection', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    transport.commands.clear();

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();

    // The daemon answered a moment ago: the press starts the session directly.
    expect(transport.commands, ['start']);
  });

  testWidgets('a press re-reads a model projection older than the bound', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    transport.commands.clear();

    // Another Client can change the selected model at any time, and nothing
    // pushes that change to this one.
    now = now.add(DictationCubit.modelProjectionMaxAge);

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    expect(transport.commands, ['status']);

    transport.eventsController.add({
      'event': 'stt_status',
      'supported': true,
      'selected': 'en-streaming',
      'models': [
        {
          'id': 'en-streaming',
          'name': 'Zipformer EN',
          'streaming': true,
          'installed': true,
        },
      ],
    });
    await tester.pump();
    await tester.pump();

    // The start follows the daemon's answer, and the projection adopted it.
    expect(transport.commands, ['status', 'start']);
    expect(cubit.state.model.selectedModelId, 'en-streaming');
  });

  testWidgets('the projection follows the model a session actually loaded', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    transport.eventsController.add({
      'event': 'dictation_ready',
      'model_id': 'en-streaming',
      'load_ms': 12,
    });
    await tester.pump();
    await tester.pump();

    // The daemon named the model it loaded: that answer replaces whatever the
    // projection held, so the next press log cannot name a different one.
    expect(cubit.state.model.selectedModelId, 'en-streaming');
    expect(cubit.state.model.fetchedAt, now);
  });

  testWidgets('changing the composer scope cancels the live session', (tester) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await startSession(tester);
    expect(cubit.state.status, DictationStatus.listening);

    await tester.pumpWidget(build(scopeKey: 'other-conversation'));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();

    expect(transport.commands, contains('cancel'));
    expect(chatController.text, isEmpty);
  });

  testWidgets('a second session appends without repeating the first', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    await seedReadyModel(tester);

    Future<void> dictate(String text) async {
      await startSession(tester);
      transport.eventsController
          .add({'event': 'dictation_final', 'seq': 1, 'text': text});
      await tester.pump();
      await tester.pump();
      // A second press stops the session, and the daemon's drain closes it.
      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await settle(tester);
      transport.eventsController.add({'event': 'dictation_done', 'segments': 1});
      await settle(tester);
      expect(cubit.state.status, DictationStatus.idle);
    }

    await dictate('First');
    await dictate('Second');

    final text = chatController.text;
    expect(text, contains('First'));
    expect(text, contains('Second'));
    // The finished session hands its text to the composer; the next one must
    // not rewrite it as part of its own range.
    expect(RegExp('First').allMatches(text), hasLength(1));
    expect(RegExp('Second').allMatches(text), hasLength(1));
  });

  testWidgets('a typed engine load failure is named, not generalized', (
    tester,
  ) async {
    // The reported defect published this refusal as `engine_load_failed` and the
    // Client answered "Dictation could not start. Try again.", which retries the
    // same refusal. The code owns a sentence now.
    final announced = <String>[];
    ToastUtils.debugOnShowInfo = announced.add;
    addTearDown(() => ToastUtils.debugOnShowInfo = null);

    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await startSession(tester);

    transport.eventsController.add({
      'event': 'dictation_error',
      'code': 'engine_load_failed',
    });
    await tester.pump();
    await settle(tester);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(announced, isNotEmpty);
    expect(announced.last, l10n.dictationEngineLoadFailed);
    expect(announced.last, isNot(l10n.dictationFailedGeneric));

    // The notice owns a real auto-close timer; let it fire so none outlives the
    // test.
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('an audio buffer overflow is announced with its bound', (
    tester,
  ) async {
    final announced = <String>[];
    ToastUtils.debugOnShowInfo = announced.add;
    addTearDown(() => ToastUtils.debugOnShowInfo = null);

    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();

    transport.eventsController.add({
      'event': 'dictation_error',
      'code': 'audio_overflow',
    });
    await tester.pump();
    await settle(tester);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(announced, isNotEmpty);
    expect(announced.last, l10n.dictationAudioOverflow);
    expect(announced.last, 'Some audio was lost, so the text may be incomplete.');
    expect(cubit.state.status, DictationStatus.idle);

    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a forbidden relay refusal names authority, not an outage', (
    tester,
  ) async {
    // The toast surface is the app-wide feedback owner, so the sentence is
    // captured at the seam it publishes through.
    final announced = <String>[];
    ToastUtils.debugOnShowInfo = announced.add;
    addTearDown(() => ToastUtils.debugOnShowInfo = null);

    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await startSession(tester);

    // `forbidden` from the Gateway: no claim for this route/order. Today the
    // owner reads "cannot relay dictation on the current connection", which
    // blames the network for a refusal that never mentioned it.
    transport.eventsController.add({
      'event': 'dictation_error',
      'code': 'relay_forbidden',
    });
    await tester.pump();
    await settle(tester);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(announced, isNotEmpty);
    expect(
      announced.last,
      'This dictation request was not authorized for this device. '
      'Try again.',
    );
    // The two verdicts it must never be confused with.
    expect(announced.last, isNot(l10n.dictationRelayUnavailable));
    expect(announced.last, isNot(l10n.dictationRelayInvalidRequest));

    // The notice owns a real auto-close timer; let it fire so none outlives the
    // test.
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('source_changed adopts the new source and asks for another press', (
    tester,
  ) async {
    final announced = <String>[];
    ToastUtils.debugOnShowInfo = announced.add;
    addTearDown(() => ToastUtils.debugOnShowInfo = null);

    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await startSession(tester);

    transport.eventsController.add({
      'event': 'dictation_error',
      'code': 'source_changed',
      'source': {
        'source': 'cloud',
        'provider_id': 'groq-1',
        'provider_name': 'Groq',
        'place': 'cloud',
        'mode': 'batch',
        'language': 'ar',
      },
    });
    await tester.pump();
    await settle(tester);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(announced.last, l10n.dictationSourceChanged('Groq'));
    expect(cubit.state.status, DictationStatus.idle);
    expect(cubit.state.model.source?.providerId, 'groq-1');
    expect(
      transport.commands.where((command) => command == 'start'),
      hasLength(1),
      reason: 'never starts by itself after a source change',
    );

    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  Map<String, dynamic> statusWithSource(String source, {String? providerId}) => {
    'event': 'stt_status',
    'supported': true,
    'selected': 'whisper-base-int8',
    'models': [
      {
        'id': 'whisper-base-int8',
        'name': 'Whisper Base Int8',
        'hosted': true,
        'installed': true,
      },
    ],
    'source': {
      'source': source,
      if (providerId != null) 'provider_id': providerId,
      'provider_name': source == 'cloud' ? 'Groq' : 'Sanad',
      'place': source == 'cloud' ? 'cloud' : 'inside_sanad',
      if (source == 'cloud') 'mode': 'batch',
      'language': 'ar',
    },
  };

  Future<void> seedReadyWithSource(WidgetTester tester, Map<String, dynamic> status) async {
    final pending = cubit.refreshStatus(device);
    await tester.pump();
    transport.eventsController.add(status);
    await tester.pump();
    await pending;
    await tester.pump();
  }

  testWidgets('a press never starts a cloud source learned during that press', (
    tester,
  ) async {
    final announced = <String>[];
    ToastUtils.debugOnShowInfo = announced.add;
    addTearDown(() => ToastUtils.debugOnShowInfo = null);

    await tester.pumpWidget(build());
    await seedReadyWithSource(tester, statusWithSource('internal'));
    // Another Client chose Groq; this Client's answer is now stale.
    now = now.add(const Duration(seconds: 60));
    transport.commands.clear();
    transport.payloads.clear();

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    transport.eventsController.add(statusWithSource('cloud', providerId: 'groq-1'));
    await tester.pump();
    await tester.pump();
    await settle(tester);

    expect(transport.commands, isNot(contains('start')));
    expect(cubit.state.status, DictationStatus.idle);
    expect(cubit.state.model.source?.providerId, 'groq-1');
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(announced, contains(l10n.dictationSourceChanged('Groq')));

    // The next press names the source the user now sees.
    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    await emitReady(tester);
    expect(transport.payloadFor('start'), {
      'source': 'cloud',
      'provider_id': 'groq-1',
    });

    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a second change before a take names the new source again', (tester) async {
    final announced = <String>[];
    ToastUtils.debugOnShowInfo = announced.add;
    addTearDown(() => ToastUtils.debugOnShowInfo = null);

    await tester.pumpWidget(build());
    await seedReadyModel(tester);
    await startSession(tester);
    transport.eventsController.add({
      'event': 'dictation_error',
      'code': 'source_changed',
      'source': {
        'source': 'cloud',
        'provider_id': 'groq-1',
        'provider_name': 'Groq',
        'place': 'cloud',
        'mode': 'batch',
        'language': 'ar',
      },
    });
    await tester.pump();
    await settle(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(announced.last, l10n.dictationSourceChanged('Groq'));

    // Before any take starts, the source changes again (back inside Sanad):
    // the next press is refused again and the line names the model.
    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    // The press re-reads the status first (the refusal dropped the
    // projection); answer it with the internal source and its catalog.
    transport.eventsController.add(statusWithSource('internal'));
    await tester.pump();
    transport.eventsController.add({
      'event': 'dictation_error',
      'code': 'source_changed',
      'source': {
        'source': 'internal',
        'provider_name': 'Sanad',
        'place': 'inside_sanad',
        'language': 'ar',
      },
    });
    await tester.pump();
    await settle(tester);
    expect(announced.last, l10n.dictationSourceChanged('Whisper Base Int8'));
    expect(cubit.state.status, DictationStatus.idle);

    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a press starts at once when the refresh moves to a local model', (
    tester,
  ) async {
    await tester.pumpWidget(build());
    await seedReadyWithSource(tester, statusWithSource('cloud', providerId: 'groq-1'));
    now = now.add(const Duration(seconds: 60));
    transport.commands.clear();
    transport.payloads.clear();

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    transport.eventsController.add(statusWithSource('internal'));
    await tester.pump();
    await tester.pump();
    await emitReady(tester);

    expect(transport.commands, contains('start'));
    expect(transport.payloadFor('start'), {'source': 'internal'});
  });

  test('every cloud source cause has its own sentence in both locales', () async {
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    final ar = await AppLocalizations.delegate.load(const Locale('ar'));
    final expectedEn = {
      'auth_refused': en.dictationSourceAuthRefused,
      'missing_key': en.dictationSourceMissingKey,
      'quota_exceeded': en.dictationSourceQuotaExceeded,
      'offline': en.dictationSourceOffline,
      'timeout': en.dictationSourceTimeout,
      'provider_unavailable': en.dictationSourceUnavailable,
      'source_not_found': en.dictationSourceNotFound,
    };
    final expectedAr = {
      'auth_refused': ar.dictationSourceAuthRefused,
      'missing_key': ar.dictationSourceMissingKey,
      'quota_exceeded': ar.dictationSourceQuotaExceeded,
      'offline': ar.dictationSourceOffline,
      'timeout': ar.dictationSourceTimeout,
      'provider_unavailable': ar.dictationSourceUnavailable,
      'source_not_found': ar.dictationSourceNotFound,
    };
    for (final entry in expectedEn.entries) {
      expect(dictationReasonLabel(en, entry.key), entry.value, reason: entry.key);
      expect(dictationReasonLabel(ar, entry.key), expectedAr[entry.key]);
      expect(entry.value, isNot(en.dictationUnavailable));
    }
    // The rest keep the general text.
    expect(dictationReasonLabel(en, 'request_refused'), en.dictationUnavailable);
    expect(dictationReasonLabel(en, 'unreadable_response'), en.dictationUnavailable);
  });
}

class _Resolver implements DictationResolver {
  _Resolver(this.transport);

  final DictationTransport transport;

  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) async =>
      transport;
}
