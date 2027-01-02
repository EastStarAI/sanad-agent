import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mp_audio_stream/mp_audio_stream.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_player.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_highlight.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_scope.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/phone_audio_handoff.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../../mocks/mock_socket_service.dart';

const _deviceId = 'agent-1';
const _threeSentences = 'First one. Second one. Third one.';

/// The Agent side of the wire: reads the captured commands, answers events.
class _FakeSetupClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _FakeAgent {
  final cloud = FakeSanadSocketService(hardwareId: 'client')
    ..autoReadAloudAvailable = null
    ..autoReadAloudOptions = {
      'local_models': [
        {
          'id': 'eghelper',
          'name': 'Egyptian Arabic',
          'installed': true,
          'download_bytes': 1024,
          'voices': [
            {'id': 'male', 'name': 'Egyptian Male', 'gender': 'male'},
            {'id': 'female', 'name': 'Egyptian Female', 'gender': 'female'},
          ],
        },
      ],
      'providers': [
        {
          'provider_id': 'gemini-1',
          'name': 'Gemini',
          'default_model': 'flash-lite',
          'default_voice': 'Kore',
          'models': [
            {'id': 'flash-lite', 'name': 'Flash-Lite'},
          ],
          'voice_count': 2,
        },
      ],
    }
    ..setConnected(true);
  final local = FakeSanadSocketService(hardwareId: 'client', isLocalTransport: true);
  late final coordinator = DeviceConnectionCoordinator(
    cloudSocketService: cloud,
    localSocketService: local,
    currentDeviceId: 'client',
  );

  /// The device reaches its Agent over the local socket.
  bool localDevice = false;

  /// The socket the presented device's commands travel on.
  FakeSanadSocketService get wire => localDevice ? local : cloud;

  List<Map<String, dynamic>> _payloads(String command) => [
    for (final sent in wire.capturedCommands)
      if (sent['command'] == command) sent['payload'] as Map<String, dynamic>,
  ];

  List<Map<String, dynamic>> get speaks => _payloads('read_aloud.speak');
  List<Map<String, dynamic>> get cancels => _payloads('read_aloud.cancel');
  List<Map<String, dynamic>> get stateCommands => [
    for (final sent in wire.capturedCommands)
      if (sent['command'] == 'read_aloud.state') sent,
  ];
  List<Map<String, dynamic>> get stateAsks => [
    for (final sent in stateCommands) sent['payload'] as Map<String, dynamic>,
  ];
  List<Object?> get asked => [for (final speak in speaks) speak['text']];
  List<Object?> get cancelled => [for (final cancel in cancels) cancel['request_id']];

  void _answer(String event, int request, Map<String, dynamic> fields) => wire.debugEmitEvent({
    'event': event,
    'device_id': _deviceId,
    'payload': {'request_id': speaks[request]['request_id'], ...fields},
  });

  /// Answers one `read_aloud.state` question as the Agent's state result.
  void stateResult(String requestId, {required bool available, String deviceId = _deviceId}) => wire.debugEmitEvent({
    'event': 'read_aloud.state_result',
    'device_id': deviceId,
    'payload': {'request_id': requestId, 'available': available},
  });

  void audio(int request, {int seq = 0, int milliseconds = 1000}) => _answer('read_aloud.audio', request, {
    'seq': seq,
    'sample_rate': 1000,
    'pcm': base64Encode(Uint8List(milliseconds * 2)..[0] = request + 1),
  });

  void done(int request, {bool cancelled = false}) => _answer('read_aloud.done', request, {'cancelled': cancelled});

  void error(int request, String code) => _answer('read_aloud.error', request, {'code': code});

  void sentence(int request) {
    audio(request);
    done(request);
  }
}

class _FakePlayer implements ReadAloudPlayer {
  /// Request numbers (from 1) in the order their sound was queued.
  final played = <int>[];
  bool silent = true;
  bool missingNativeLibrary = false;

  @override
  Future<bool> push(Uint8List pcm, int sampleRate) async {
    if (missingNativeLibrary) throw ArgumentError('Failed to load dynamic library');
    played.add(pcm[0]);
    silent = false;
    return true;
  }

  @override
  void stop() => silent = true;
}

/// Records session calls; [activate] futures are completed by hand.
class _FakeSession implements ReadAloudAudioSession {
  _FakeSession({this.order});

  final List<String>? order;
  final _interruptions = StreamController<void>.broadcast();
  final _pending = <Completer<bool>>[];
  var activations = 0;
  var deactivations = 0;

  @override
  Future<bool> activate(bool Function() isCurrent) {
    activations++;
    order?.add('activate');
    final completer = Completer<bool>();
    _pending.add(completer);
    return completer.future;
  }

  void grant(int index) => _pending[index].complete(true);

  void deny(int index) => _pending[index].complete(false);

  @override
  Future<void> deactivate() async {
    deactivations++;
    order?.add('deactivate');
  }

  @override
  Stream<void> get interruptionBegins => _interruptions.stream;

  void interrupt() => _interruptions.add(null);
}

/// The native callback of `mp_audio_stream` (mp_audio_stream.cc) with a device
/// buffer of three 10 ms periods behind it, at one sample per millisecond.
class _BackendStream implements AudioStream {
  int _threshold = 0;
  int _queued = 0;
  bool _exhausted = false;
  final _device = <int>[0, 0, 0];

  /// Samples that left the speaker.
  int heard = 0;

  /// init/push/uninit in call order, for session-ordering assertions.
  final order = <String>[];

  @override
  int init({int bufferMilliSec = 3000, int waitingBufferMilliSec = 100, int channels = 1, int sampleRate = 44100}) {
    _threshold = waitingBufferMilliSec;
    order.add('init');
    return 0;
  }

  @override
  int push(Float32List buf) {
    _queued += buf.length;
    order.add('push');
    return 0;
  }

  /// Ten milliseconds of output time.
  void period() {
    var taken = 0;
    if (!_exhausted || _queued >= _threshold) {
      _exhausted = _queued < 10;
      taken = _exhausted ? _queued : 10;
      _queued -= taken;
    }
    _device.add(taken);
    heard += _device.removeAt(0);
  }

  @override
  void uninit() {
    order.add('uninit');
    _queued = 0;
    _device.fillRange(0, _device.length, 0);
  }

  @override
  void resume() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVoice extends Cubit<VoiceStreamState> implements VoiceStreamCubit {
  _FakeVoice() : super(const VoiceStreamState());

  void call(bool active) => emit(VoiceStreamState(isSessionActive: active));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDevices extends Cubit<DeviceState> implements DeviceCubit {
  _FakeDevices(DeviceConfig device) : super(DeviceActive(activeAgent: device, agents: [device]));

  void presence(bool online) {
    final device = _current.first.copyWith(isOnline: online);
    emit(DeviceActive(activeAgent: device, agents: [_current.first, ..._current.skip(1)]));
  }

  void setAgents(DeviceConfig active, List<DeviceConfig> agents) {
    emit(DeviceActive(activeAgent: active, agents: agents));
  }

  List<DeviceConfig> get _current => switch (state) {
    DeviceActive(:final agents) => agents,
    DeviceNoActive(:final agents) => agents,
    _ => const <DeviceConfig>[],
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCapabilities extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
  _FakeCapabilities(Map<String, dynamic> declared)
    : super(DeviceCapabilitiesState(capabilitiesByAgentId: {_deviceId: Capability.fromJson(declared)}));

  final _refreshes = StreamController<String>.broadcast();

  @override
  Stream<String> get refreshedDevices => _refreshes.stream;

  /// Emits the new capabilities as a successful refresh of the presented device.
  void refresh(Map<String, dynamic> declared) {
    emit(DeviceCapabilitiesState(capabilitiesByAgentId: {_deviceId: Capability.fromJson(declared)}));
    _refreshes.add(_deviceId);
  }

  /// A successful refresh that brought the same projection.
  void refreshEqual() => _refreshes.add(_deviceId);

  /// The declared capabilities the next forced refresh answers with.
  Map<String, dynamic>? nextDeclared;
  final forced = <String>[];

  @override
  Future<void> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async {
    forced.add(agent.id);
    if (nextDeclared case final declared?) {
      nextDeclared = null;
      refresh(declared);
    } else {
      refreshEqual();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CanonicalEvent _answerEvent(String id, String text) => CanonicalEvent(
  id: id,
  kind: EventKind.finalAnswer,
  status: EventStatus.done,
  text: text,
  timestamp: DateTime.utc(2026, 12, 31),
);

void main() {
  late _FakeAgent agent;
  late _FakePlayer player;
  late ReadAloudCubit cubit;
  late MarkdownRenderProbe probe;
  var created = false;
  ReadAloudAudioSession? session;
  late _FakeVoice voice;
  late _FakeDevices devices;
  late _FakeCapabilities capabilities;
  ReadAloudPlayer? realPlayer;

  /// Created inside the test body, so streams and timers use the test clock.
  void create(WidgetTester tester) {
    if (created) return;
    created = true;
    agent = _FakeAgent();
    player = _FakePlayer();
    probe = MarkdownRenderProbe();
    voice = _FakeVoice();
    cubit = ReadAloudCubit(
      client: ReadAloudClient(agent.coordinator),
      player: realPlayer ?? player,
      session: session,
      now: () => tester.binding.clock.now(),
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    List<String> answers = const [_threeSentences],
    Map<String, dynamic> declared = const {'read_aloud': true},
    String sessionId = 's1',
    Locale locale = const Locale('en'),
    bool canFork = false,
    bool? localDevice,
    String deviceId = _deviceId,
    List<DeviceConfig> extraAgents = const [],
  }) async {
    final firstBuild = !created;
    create(tester);
    if (localDevice != null) agent.localDevice = localDevice;
    if (agent.localDevice) agent.local.setConnected(true);
    final device = DeviceConfig(
      id: _deviceId,
      name: 'Agent',
      isOnline: true,
      hardwareId: agent.localDevice ? 'client' : null,
    );
    final agents = [device, ...extraAgents];
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<DeviceCubit>(
            create: (_) => (devices = _FakeDevices(device))..setAgents(agents.first, agents),
          ),
          BlocProvider<VoiceStreamCubit>.value(value: voice),
          BlocProvider<DeviceCapabilitiesCubit>(
            create: (_) => capabilities = _FakeCapabilities(declared),
          ),
        ],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ReadAloudScope(
              deviceId: deviceId,
              sessionId: sessionId,
              cubit: cubit,
              child: MarkdownRenderScope(
                scopeKey: 'scope',
                probe: probe,
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final (index, text) in answers.indexed)
                        EventTile(event: _answerEvent('a$index', text), canFork: canFork),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!firstBuild) devices.setAgents(agents.first, agents);
  }

  /// Delivers pending events and draws the frame they ask for.
  Future<void> settle(WidgetTester tester) => tester.pump(Duration.zero);

  final button = find.byKey(const Key('read_aloud_button'));

  String tooltip(WidgetTester tester, [int index = 0]) => tester.widget<IconButton>(button.at(index)).tooltip!;

  Future<void> tap(WidgetTester tester, [int index = 0]) async {
    await tester.ensureVisible(button.at(index));
    await settle(tester);
    await tester.tap(button.at(index));
    await settle(tester);
  }

  /// The highlighted text, one entry per painted paragraph.
  List<String> highlighted(WidgetTester tester, [int index = 0]) {
    final render = tester.renderObject<RenderReadAloudHighlight>(
      find
          .descendant(
            of: find.byType(ReadAloudHighlight).at(index),
            matching: find.byWidgetPredicate((widget) => widget is SingleChildRenderObjectWidget),
          )
          .first,
    );
    if (render.highlightRanges().isNotEmpty) expect(render.highlightRects(), isNotEmpty);
    return [
      for (final MapEntry(key: paragraph, value: range) in render.highlightRanges().entries)
        paragraph.text.toPlainText(includeSemanticsLabels: false).substring(range.start, range.end),
    ];
  }

  setUp(() {
    created = false;
    realPlayer = null;
    session = null;
  });

  tearDown(() {
    ToastUtils.debugOnShowError = null;
    agent.coordinator.dispose();
    agent.cloud.dispose();
    agent.local.dispose();
  });

  testWidgets('no button without the read_aloud flag', (tester) async {
    await pump(tester, declared: const {});
    expect(button, findsNothing);
    // An unanswered read_aloud.state question times out without a word.
    await tester.pump(const Duration(seconds: 4));
    expect(button, findsNothing);
  });

  testWidgets('a malformed read_aloud flag shows no button on the local route', (tester) async {
    await pump(tester, declared: const {'read_aloud': 'true'}, localDevice: true);
    await settle(tester);
    expect(button, findsNothing);
  });

  testWidgets('known but not ready: the speaker shows and a press opens the voice window', (tester) async {
    await pump(tester, declared: const {'read_aloud': false});
    expect(button, findsOneWidget);
    expect(tooltip(tester), 'Read aloud');

    agent.cloud.autoAnswerReadAloudCatalogue = true;
    agent.cloud.autoReadAloudChoice ??= {'provider_id': 'local', 'model': 'eghelper', 'voice': 'male'};
    await tap(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    await settle(tester);
    await settle(tester);
    final sheet = find.byKey(const Key('models_change_sheet_read_aloud'));
    expect(sheet, findsOneWidget);
    expect(agent.speaks, isEmpty, reason: 'a press with no voice ready sends no speak command');

    Navigator.of(tester.element(sheet)).pop();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    expect(agent.speaks, isEmpty, reason: 'closing the window never starts reading by itself');

    // The Agent announces ready: the next press reads.
    capabilities.refresh(const {'read_aloud': true});
    await settle(tester);
    await settle(tester);
    await tap(tester);
    expect(agent.asked, ['First one.']);
  });

  testWidgets('ready turning false stops the reading but the speaker stays', (tester) async {
    await pump(tester);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    expect(tooltip(tester), 'Pause reading');

    capabilities.refresh(const {'read_aloud': false});
    await settle(tester);
    await settle(tester);
    expect(button, findsOneWidget);
    expect(tooltip(tester), 'Read aloud');
    expect(player.silent, isTrue);
    expect(agent.cancelled, [agent.speaks[0]['request_id']]);
  });

  for (final language in ['en', 'ar']) {
    testWidgets('footer leads with read aloud, then Copy and Fork in $language', (tester) async {
      await pump(tester, locale: Locale(language), canFork: true);
      final read = tester.getCenter(button).dx;
      final copy = tester.getCenter(find.byKey(const ValueKey('copy'))).dx;
      final fork = tester.getCenter(find.byKey(const Key('fork_conversation_button'))).dx;
      expect(read, language == 'ar' ? greaterThan(copy) : lessThan(copy));
      expect(copy, language == 'ar' ? greaterThan(fork) : lessThan(fork));
    });
  }

  testWidgets('speaker, loading, pause, resume and the speaker again', (tester) async {
    await pump(tester, answers: ['Only one.']);
    expect(tooltip(tester), 'Read aloud');
    Icon glyph() => tester.widget<Icon>(find.descendant(of: button, matching: find.byType(Icon)));
    final accent = Theme.of(tester.element(button)).colorScheme.primary;
    expect(glyph().icon, Icons.volume_up_outlined);
    expect(glyph().color, isNot(accent));
    final overlay = tester.widget<IconButton>(button).style!.overlayColor!;
    expect(overlay.resolve({WidgetState.pressed}), Colors.transparent);
    expect(overlay.resolve({WidgetState.hovered}), isNot(Colors.transparent));

    await tap(tester);
    expect(tooltip(tester), 'Preparing the voice');
    final spinner = tester.widget<AppProgressIndicator>(
      find.descendant(of: button, matching: find.byType(AppProgressIndicator)),
    );
    expect(spinner.color, accent);
    expect(highlighted(tester), isEmpty, reason: 'loading does not highlight a sentence before it plays');
    expect(agent.speaks.single, {
      'request_id': isNotEmpty,
      'reading_id': isNotEmpty,
      'seq': 1,
      'text': 'Only one.',
      'voice': 'male',
    });

    agent.audio(0);
    await settle(tester);
    expect(tooltip(tester), 'Pause reading');
    expect((glyph().icon, glyph().color), (Icons.pause_circle_outline, accent));

    await tap(tester);
    expect(tooltip(tester), 'Resume reading');
    expect((glyph().icon, glyph().color), (Icons.play_circle_outline, accent));
    expect(player.silent, isTrue);

    await tap(tester);
    agent.sentence(1);
    await settle(tester);
    expect(tooltip(tester), 'Pause reading');

    // The last sentence keeps the output open while it drains.
    await tester.pump(const Duration(milliseconds: 1199));
    expect(tooltip(tester), 'Pause reading');
    await tester.pump(const Duration(milliseconds: 1));
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
    expect(highlighted(tester), isEmpty);
  });

  testWidgets(
    'on the local connection sentences sound in order, asked one ahead, and the highlight follows without a rebuild',
    (
      tester,
    ) async {
      await pump(tester, localDevice: true);
      final parsed = probe.parseCalls;
      final built = probe.buildCalls;
      await tap(tester);
      expect(agent.asked, ['First one.']);

      agent.sentence(0);
      await settle(tester);
      expect(agent.asked, ['First one.', 'Second one.']);
      expect(highlighted(tester), ['First one.']);

      // The next sentence arrives early: it waits and nothing further is asked.
      agent.sentence(1);
      await tester.pump(const Duration(milliseconds: 500));
      expect(player.played, [1]);
      expect(agent.asked, hasLength(2));

      await tester.pump(const Duration(milliseconds: 500));
      await settle(tester);
      expect(player.played, [1, 2]);
      expect(agent.asked, ['First one.', 'Second one.', 'Third one.']);
      expect(highlighted(tester), ['Second one.']);

      // The last sentence is late: loading until its sound arrives.
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(tooltip(tester), 'Preparing the voice');
      agent.sentence(2);
      await settle(tester);
      expect(highlighted(tester), ['Third one.']);
      expect((probe.parseCalls, probe.buildCalls), (parsed, built));

      await tester.pump(const Duration(milliseconds: 1200));
      await settle(tester);
      expect(tooltip(tester), 'Read aloud');
    },
  );

  testWidgets('pause cancels what was not played and resume repeats the sentence', (tester) async {
    await pump(tester, localDevice: true);
    await tap(tester);
    agent.sentence(0);
    await tester.pump(const Duration(seconds: 1));
    agent.audio(1);
    await settle(tester);
    expect(agent.asked.last, 'Third one.');

    await tap(tester);
    expect(agent.cancelled, [agent.speaks[1]['request_id'], agent.speaks[2]['request_id']]);
    expect(highlighted(tester), ['Second one.']);
    agent.audio(1, seq: 1);
    await tester.pump(const Duration(seconds: 5));
    expect(player.played, [1, 2], reason: 'late sound of a cancelled request is dropped');

    await tap(tester);
    expect(agent.asked, ['First one.', 'Second one.', 'Third one.', 'Second one.']);
  });

  testWidgets('a second answer stops the first', (tester) async {
    await pump(tester, answers: ['Answer a.', 'Answer b.']);
    await tap(tester);
    agent.audio(0);
    await settle(tester);

    await tap(tester, 1);
    expect(agent.cancelled, [agent.speaks[0]['request_id']]);
    expect(player.silent, isTrue);
    expect([tooltip(tester), tooltip(tester, 1)], ['Read aloud', 'Preparing the voice']);
    agent.audio(1);
    await settle(tester);
    expect(highlighted(tester), isEmpty);
    expect(highlighted(tester, 1), ['Answer b.']);
  });

  testWidgets('an unanswered sentence times out and late sound stays silent', (tester) async {
    final shown = <String>[];
    ToastUtils.debugOnShowError = shown.add;
    await pump(tester);
    await tap(tester);

    await tester.pump(const Duration(seconds: 29));
    expect(tooltip(tester), 'Preparing the voice');
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
    expect(shown, ['Reading aloud failed.']);
    expect(agent.cancelled, [agent.speaks.single['request_id']]);

    agent.sentence(0);
    await settle(tester);
    expect(player.played, isEmpty);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('a missing native audio library shows the playback error', (tester) async {
    final shown = <String>[];
    ToastUtils.debugOnShowError = shown.add;
    await pump(tester);
    player.missingNativeLibrary = true;
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(tooltip(tester), 'Read aloud');
    expect(shown, ['Reading aloud failed.']);
    expect(agent.cancelled, [agent.speaks.single['request_id']]);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('each error code shows its message and the speaker comes back', (tester) async {
    final shown = <String>[];
    ToastUtils.debugOnShowError = shown.add;
    await pump(tester);
    // Task 1374: missing_key, limit and an unknown future code all show the
    // general failure text and never break the read-aloud button. Task 1478:
    // terms_required has its own sentence.
    for (final (index, code) in [
      'not_installed',
      'unsupported_language',
      'failed',
      'missing_key',
      'limit',
      'terms_required',
      'an_unknown_future_code',
    ].indexed) {
      await tap(tester);
      agent.error(index, code);
      await settle(tester);
      await settle(tester);
      expect(tooltip(tester), 'Read aloud');
    }
    expect(shown, [
      'The voice is not installed on this device.',
      'The voice cannot read this language.',
      'Reading aloud failed.',
      'Reading aloud failed.',
      'Reading aloud failed.',
      "The provider asks you to accept this voice's terms first. Accept them in your account on the provider's site, then try again.",
      'Reading aloud failed.',
    ]);
    await tester.pump(const Duration(seconds: 20));
    await tester.pumpAndSettle();
  });

  testWidgets('another conversation, a disconnect and leaving each stop the reading', (tester) async {
    await pump(tester);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    await pump(tester, sessionId: 's2');
    await settle(tester);
    expect((tooltip(tester), player.silent), ('Read aloud', true));
    expect(agent.cancelled, hasLength(1));

    await tap(tester);
    agent.audio(1);
    await settle(tester);
    agent.cloud.setConnected(false);
    await settle(tester);
    await settle(tester);
    expect((button.evaluate().length, player.silent), (0, true));

    agent.cloud.setConnected(true);
    await settle(tester);
    await settle(tester);
    await tap(tester);
    agent.audio(2);
    await settle(tester);
    expect(player.silent, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(player.silent, isTrue);
  });

  testWidgets('the button goes with the Agent presence and comes back', (tester) async {
    await pump(tester);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    devices.presence(false);
    await settle(tester);
    await settle(tester);
    expect((button.evaluate().length, player.silent), (0, true));
    devices.presence(true);
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
  });

  testWidgets('an unrelated route change leaves the reading and Markdown alone', (tester) async {
    await pump(tester);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    final reading = cubit.state;
    final markdownBuilds = probe.buildCalls;

    agent.local.setConnected(true);
    await tester.idle();
    await settle(tester);
    expect(cubit.state, same(reading));
    expect(player.silent, isFalse);
    expect(probe.buildCalls, markdownBuilds);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a voice call stops the reading and hides the button until it ends', (tester) async {
    await pump(tester);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    voice.call(true);
    // Released before any frame: the call opens the same output next.
    await tester.idle();
    expect(player.silent, isTrue);
    await settle(tester);
    await settle(tester);
    expect(button, findsNothing);
    voice.call(false);
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
  });

  testWidgets('call during loading cancels audio and rejects a stale button tap before redraw', (tester) async {
    await pump(tester);
    final start = tester.widget<IconButton>(button).onPressed!;
    await tap(tester);
    expect(tooltip(tester), 'Preparing the voice');
    voice.call(true);
    await tester.idle();
    expect(agent.cancelled, [agent.speaks.single['request_id']]);

    start();
    agent.sentence(0);
    await settle(tester);
    expect(button, findsNothing);
    expect(agent.speaks, hasLength(1));
    expect(player.played, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pause and cancel both drop the final drain immediately', (tester) async {
    await pump(tester, answers: ['Only one.']);
    await tap(tester);
    agent.sentence(0);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 1050));
    expect(player.silent, isFalse);
    await tap(tester);
    expect(player.silent, isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tooltip(tester), 'Resume reading');

    await tap(tester);
    agent.sentence(1);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 1050));
    expect(player.silent, isFalse);
    cubit.stop();
    expect(player.silent, isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tooltip(tester), 'Read aloud');
    expect(agent.asked, ['Only one.', 'Only one.']);
  });

  testWidgets('a short tail after an underrun and the last sentence are heard', (tester) async {
    final backend = _BackendStream();
    realPlayer = ReadAloudPlayer(createStream: () => backend);
    await pump(tester, answers: ['Only one.']);
    await tap(tester);

    Future<void> run(int milliseconds) async {
      for (var time = 0; time < milliseconds; time += 10) {
        await tester.pump(const Duration(milliseconds: 10));
        backend.period();
      }
      await settle(tester);
    }

    agent.audio(0, milliseconds: 100);
    await settle(tester);
    await run(300);
    expect(backend.heard, 100);
    agent.audio(0, seq: 1, milliseconds: 40);
    agent.done(0);
    await settle(tester);
    await run(500);
    expect(tooltip(tester), 'Read aloud');
    expect(backend.heard, 140);
  });

  testWidgets('a long paragraph is aligned once until its width changes', (tester) async {
    final long = List.filled(200, 'A sentence in one long paragraph.').join(' ');
    await pump(tester, answers: [long]);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    RenderReadAloudHighlight render() => tester.renderObject<RenderReadAloudHighlight>(
      find
          .descendant(
            of: find.byType(ReadAloudHighlight).first,
            matching: find.byWidgetPredicate((widget) => widget is SingleChildRenderObjectWidget),
          )
          .first,
    );
    final ranges = render().highlightRanges();
    expect(ranges, isNotEmpty);

    render().markNeedsLayout();
    await settle(tester);
    await pump(tester, answers: [long, 'A later reply.']);
    expect(identical(render().highlightRanges(), ranges), isTrue);

    tester.view.physicalSize = const Size(1200, 1800);
    addTearDown(tester.view.reset);
    await settle(tester);
    expect(identical(render().highlightRanges(), ranges), isFalse);
    expect(highlighted(tester), ['A sentence in one long paragraph.']);
  });

  testWidgets('the highlight finds sentences across lists, code, links, tables and repeats', (tester) async {
    const markdown =
        '# Title\n\n'
        '1. ok\n2. no\n3. ok\n\n'
        '```dart\nprint(ok);\n```\n\n'
        'Run `ok` and **bo**ld [link text](https://example.com). Then ok.\n\n'
        'Line <b>tag</b> here.\n\n'
        '| Name | Size |\n|---|---|\n| ok | 1 |\n\n'
        'Last ok.';
    await pump(tester, answers: [markdown]);
    await tap(tester);
    final seen = <String>[];
    for (var request = 0; request < agent.speaks.length; request++) {
      agent.sentence(request);
      await settle(tester);
      seen.add(highlighted(tester).join('|'));
      await tester.pump(const Duration(milliseconds: 1400));
      await settle(tester);
    }
    expect(seen, [
      'Title',
      'ok',
      'no',
      'ok',
      contains('link text.'),
      'Then ok.',
      'Line <b>tag</b> here.',
      'Name|Size',
      'Last ok.',
    ]);
  });

  test('first PCM waits for setup granted after open; stop releases exactly once', () async {
    final backend = _BackendStream();
    final phone = _FakeSession(order: backend.order);
    final player = ReadAloudPlayer(createStream: () => backend, session: phone);
    final pushed = player.push(Uint8List(200), 24000);
    expect(backend.order, ['init', 'activate'], reason: 'nothing is pushed while setup is pending');
    phone.grant(0);
    expect(await pushed, isTrue);
    expect(backend.order, ['init', 'activate', 'push']);
    player.stop();
    expect(backend.order, ['init', 'activate', 'push', 'uninit', 'deactivate']);
    player.stop();
    expect(phone.deactivations, 1);
  });

  test('stop during setup: the late grant is released and nothing plays', () async {
    final backend = _BackendStream();
    final phone = _FakeSession(order: backend.order);
    final player = ReadAloudPlayer(createStream: () => backend, session: phone);
    final pushed = player.push(Uint8List(200), 24000);
    player.stop();
    phone.grant(0);
    expect(await pushed, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(phone.deactivations, 1);
    expect(backend.order, isNot(contains('push')));
  });

  for (final dictation in [false, true]) {
    test('stopped setup is drained before ${dictation ? 'dictation' : 'voice'} starts', () async {
      final backend = _BackendStream();
      final phone = _FakeSession(order: backend.order);
      final handoff = PhoneAudioHandoff();
      final player = ReadAloudPlayer(createStream: () => backend, session: phone, handoff: handoff);
      final pushed = player.push(Uint8List(200), 24000);
      player.stop();
      final owner = Object();
      final starting = (dictation ? handoff.startDictation(owner) : handoff.stopReading()!).then(
        (_) => backend.order.add('microphone'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(backend.order, ['init', 'activate', 'uninit']);
      phone.grant(0);
      expect(await pushed, isFalse);
      await starting;
      expect(backend.order, ['init', 'activate', 'uninit', 'deactivate', 'microphone']);
      if (dictation) {
        expect(await player.push(Uint8List(200), 24000), isFalse);
        handoff.stopDictation(owner);
      }
    });
  }

  test('sentence two on an open stream does not reacquire; resume after stop does', () async {
    final backend = _BackendStream();
    final phone = _FakeSession();
    final player = ReadAloudPlayer(createStream: () => backend, session: phone);
    final first = player.push(Uint8List(200), 24000);
    phone.grant(0);
    expect(await first, isTrue);
    expect(await player.push(Uint8List(200), 24000), isTrue);
    expect(phone.activations, 1);
    player.stop();
    final resumed = player.push(Uint8List(200), 24000);
    await Future<void>.delayed(Duration.zero);
    expect(phone.activations, 2);
    expect(backend.order.where((entry) => entry == 'push'), hasLength(2), reason: 'resume waits for its own grant');
    phone.grant(1);
    expect(await resumed, isTrue);
  });

  testWidgets('an interruption during setup pauses and the late grant plays nothing', (tester) async {
    final backend = _BackendStream();
    final phone = _FakeSession();
    session = phone;
    realPlayer = ReadAloudPlayer(createStream: () => backend, session: phone);
    await pump(tester);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    expect(phone.activations, 1);
    expect(backend.order, isNot(contains('push')));

    phone.interrupt();
    await tester.idle();
    await settle(tester);
    expect(tooltip(tester), 'Resume reading');
    phone.grant(0);
    await settle(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(tooltip(tester), 'Resume reading');
    expect(backend.order, isNot(contains('push')));
    expect(phone.deactivations, 1, reason: 'the cancelled setup releases what it got, once');
  });

  testWidgets('resuming before cancelled setup settles still plays the retried sentence', (tester) async {
    final backend = _BackendStream();
    final phone = _FakeSession();
    session = phone;
    realPlayer = ReadAloudPlayer(createStream: () => backend, session: phone);
    await pump(tester, answers: ['Only one.']);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    phone.interrupt();
    await settle(tester);
    expect(tooltip(tester), 'Resume reading');
    await tap(tester);
    agent.sentence(1);
    await settle(tester);
    phone.grant(0);
    await settle(tester);
    expect(phone.activations, 2);
    phone.grant(1);
    await settle(tester);
    expect(backend.order.where((entry) => entry == 'push'), hasLength(1));
    expect(tooltip(tester), 'Pause reading');
  });

  testWidgets('denied focus is the normal playback failure and nothing plays', (tester) async {
    final shown = <String>[];
    ToastUtils.debugOnShowError = shown.add;
    final backend = _BackendStream();
    final phone = _FakeSession();
    session = phone;
    realPlayer = ReadAloudPlayer(createStream: () => backend, session: phone);
    await pump(tester, answers: ['Only one.']);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    phone.deny(0);
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
    expect(shown, ['Reading aloud failed.']);
    expect(backend.order, isNot(contains('push')));
    expect(phone.deactivations, 1, reason: 'Android retains a denied focus request until it is cleared');
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('an interruption pauses at the sentence and never resumes by itself', (tester) async {
    final phone = _FakeSession();
    session = phone;
    await pump(tester);
    await tap(tester);
    agent.sentence(0);
    await settle(tester);
    expect(tooltip(tester), 'Pause reading');

    phone.interrupt();
    await tester.idle();
    await settle(tester);
    expect(tooltip(tester), 'Resume reading');
    expect(player.silent, isTrue);
    expect(highlighted(tester), ['First one.']);

    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(tooltip(tester), 'Resume reading', reason: 'the interruption ending does not restart the reading');
    expect(player.played, [1]);
  });

  testWidgets('a restored tile highlights the sentence that is being read', (tester) async {
    await pump(tester);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    await pump(tester, answers: const []);
    await pump(tester);
    expect(highlighted(tester), ['First one.']);
  });

  testWidgets('the cloud button follows the Agent read_aloud.state answer', (tester) async {
    // The Gateway's capability projection drops read_aloud, so the cloud
    // Client asks the Agent over the generic device command.
    await pump(tester, declared: const {});
    await settle(tester);
    expect(button, findsNothing);
    expect(agent.stateCommands.single['device_id'], _deviceId);

    agent.stateResult(agent.stateAsks.single['request_id'] as String, available: false);
    await settle(tester);
    await settle(tester);
    expect(button, findsOneWidget, reason: 'an answered-but-not-ready Agent still shows the speaker');

    capabilities.refresh(const {'supports_model_change': true});
    await settle(tester);
    expect(agent.stateAsks, hasLength(2));
    agent.stateResult(agent.stateAsks.last['request_id'] as String, available: true);
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
  });

  testWidgets('an old Agent without read_aloud.state shows no button and no error', (tester) async {
    final shown = <String>[];
    ToastUtils.debugOnShowError = shown.add;
    await pump(tester, declared: const {});
    await settle(tester);
    expect(agent.stateAsks, hasLength(1));

    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    expect(button, findsNothing);
    expect(shown, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('read_aloud.state is asked again on capability refresh, reconnect and device change', (
    tester,
  ) async {
    await pump(tester, declared: const {});
    await settle(tester);
    expect(agent.stateAsks, hasLength(1));
    agent.stateResult(agent.stateAsks.single['request_id'] as String, available: false);
    await settle(tester);

    capabilities.refresh(const {'supports_model_change': true});
    await settle(tester);
    expect(agent.stateAsks, hasLength(2));

    agent.cloud.setConnected(false);
    await settle(tester);
    agent.cloud.setConnected(true);
    await settle(tester);
    await settle(tester);
    expect(agent.stateAsks, hasLength(3));

    await pump(
      tester,
      declared: const {},
      deviceId: 'agent-2',
      extraAgents: [DeviceConfig(id: 'agent-2', name: 'Agent 2', isOnline: true)],
    );
    await settle(tester);
    await settle(tester);
    expect(agent.stateAsks, hasLength(4));
    expect(agent.stateCommands.last['device_id'], 'agent-2');

    // The unanswered questions of the old Agent time out silently.
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a refresh with the same capability values asks read_aloud.state again', (tester) async {
    await pump(tester, declared: const {});
    await settle(tester);
    agent.stateResult(agent.stateAsks.single['request_id'] as String, available: false);
    await settle(tester);
    expect(button, findsOneWidget, reason: 'an answered-but-not-ready Agent still shows the speaker');

    capabilities.refreshEqual();
    await settle(tester);
    expect(agent.stateAsks, hasLength(2));
    agent.stateResult(agent.stateAsks.last['request_id'] as String, available: true);
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
  });

  testWidgets('an unanswered refresh retires the previous hosted answer', (tester) async {
    await pump(tester, declared: const {});
    await settle(tester);
    agent.stateResult(agent.stateAsks.single['request_id'] as String, available: true);
    await settle(tester);
    await settle(tester);
    expect(button, findsOneWidget);

    capabilities.refreshEqual();
    await settle(tester);
    expect(agent.stateAsks, hasLength(2));
    await tester.pump(ReadAloudClient.stateTimeout);
    await settle(tester);
    expect(button, findsNothing);
  });

  testWidgets('a reconnect retires the hosted answer until the Agent answers again', (tester) async {
    final shown = <String>[];
    ToastUtils.debugOnShowError = shown.add;
    await pump(tester, declared: const {});
    await settle(tester);
    final firstAsk = agent.stateAsks.single['request_id'] as String;
    agent.stateResult(firstAsk, available: true);
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');

    agent.cloud.setConnected(false);
    await settle(tester);
    await settle(tester);
    expect(button, findsNothing, reason: 'the answer goes with the connection');

    // The same Agent reconnects after a rollback to an older Agent: no answer
    // returns before a fresh one, and a late answer of the old connection is
    // ignored.
    agent.cloud.setConnected(true);
    await settle(tester);
    await settle(tester);
    expect(agent.stateAsks, hasLength(2));
    agent.stateResult(firstAsk, available: true);
    await settle(tester);
    await settle(tester);
    expect(button, findsNothing);

    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    expect(button, findsNothing, reason: 'the old Agent times out without a word');
    expect(shown, isEmpty);
  });

  testWidgets('an unrelated socket change asks no read_aloud.state again', (tester) async {
    await pump(tester, declared: const {});
    await settle(tester);
    expect(agent.stateAsks, hasLength(1));

    agent.local.setConnected(true);
    await settle(tester);
    agent.local.setConnected(false);
    await settle(tester);
    expect(agent.stateAsks, hasLength(1), reason: 'the presented route did not change');

    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('the local route uses only the declared capability', (tester) async {
    await pump(tester, declared: const {});
    await settle(tester);
    agent.stateResult(agent.stateAsks.single['request_id'] as String, available: true);
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');

    await pump(tester, declared: const {}, localDevice: true);
    await settle(tester);
    await settle(tester);
    expect(button, findsNothing);
  });

  testWidgets('the answer of another device never shows', (tester) async {
    await pump(tester, declared: const {});
    await settle(tester);
    final firstAsk = agent.stateAsks.single['request_id'] as String;

    await pump(
      tester,
      declared: const {},
      deviceId: 'agent-2',
      extraAgents: [DeviceConfig(id: 'agent-2', name: 'Agent 2', isOnline: true)],
    );
    await settle(tester);
    await settle(tester);
    final secondAsk = agent.stateAsks.last['request_id'] as String;
    expect(secondAsk, isNot(firstAsk));

    agent.stateResult(firstAsk, available: true, deviceId: _deviceId);
    await settle(tester);
    await settle(tester);
    expect(button, findsNothing, reason: 'the first device answer cannot show on the second');

    agent.stateResult(secondAsk, available: true, deviceId: 'agent-2');
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
  });

  testWidgets('over the cloud one sentence is in flight and the next is asked shortly before its end', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester);
    expect(agent.asked, ['First one.']);

    agent.sentence(0);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(agent.asked, ['First one.'], reason: 'nothing is asked while the sentence sounds');
    await tester.pump(const Duration(milliseconds: 200));
    expect(agent.asked, ['First one.', 'Second one.'], reason: 'asked a short lead before its end');

    agent.sentence(1);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(agent.asked, hasLength(2));
    await tester.pump(const Duration(milliseconds: 300));
    expect(highlighted(tester), ['Second one.']);
    await tester.pump(const Duration(milliseconds: 300));
    expect(agent.asked, ['First one.', 'Second one.', 'Third one.']);

    agent.sentence(2);
    await settle(tester);
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
  });

  testWidgets('a disconnect in a cloud sentence wastes at most the next sentence', (tester) async {
    await pump(tester);
    await tap(tester);
    agent.sentence(0);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(agent.asked, ['First one.', 'Second one.']);

    agent.cloud.setConnected(false);
    await settle(tester);
    await settle(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(agent.asked, ['First one.', 'Second one.']);
    expect(player.silent, isTrue);
  });

  testWidgets('every reading carries one id with increasing numbers on speak and cancel', (tester) async {
    await pump(tester, answers: ['Only one.']);
    await tap(tester);
    final first = agent.speaks.single;
    expect(first['reading_id'], isNotEmpty);
    expect(first['seq'], 1);

    await tap(tester);
    expect(agent.cancels.single, {
      'request_id': first['request_id'],
      'reading_id': first['reading_id'],
      'seq': 2,
    });

    await tap(tester);
    final second = agent.speaks[1];
    expect(second['reading_id'], isNot(first['reading_id']));
    expect(second['seq'], 1);
    agent.sentence(1);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('the local connection asks no read_aloud.state', (tester) async {
    await pump(tester, declared: const {}, localDevice: true);
    await settle(tester);
    expect(agent.stateAsks, isEmpty);
    expect(button, findsNothing);
  });

  final voiceSheet = find.byKey(const Key('models_change_sheet_read_aloud'));

  Future<void> longPress(
    WidgetTester tester, {
    PointerDeviceKind kind = PointerDeviceKind.touch,
    bool answerChoice = true,
  }) async {
    agent.cloud.autoAnswerReadAloudCatalogue = true;
    if (answerChoice) {
      agent.cloud.autoReadAloudChoice ??= {'provider_id': 'local', 'model': 'eghelper', 'voice': 'male'};
    }
    await tester.ensureVisible(button);
    await settle(tester);
    await tester.longPress(button, kind: kind);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    await settle(tester);
    await settle(tester);
  }

  bool rowSelected(WidgetTester tester, Key key) => tester.widget<PickerRow>(find.byKey(key)).selected;

  bool providerSelected(WidgetTester tester, Key key) => tester
      .widget<PickerProviderHeader>(
        find.descendant(of: find.byKey(key), matching: find.byType(PickerProviderHeader)),
      )
      .selected;

  Future<void> closeSheet(WidgetTester tester) async {
    Navigator.of(tester.element(voiceSheet)).pop();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
  }

  testWidgets('a long press in idle opens the voice sheet and starts nothing', (tester) async {
    await pump(tester);
    expect(tester.widget<IconButton>(button).onLongPress, isNotNull);
    expect(tester.getSemantics(button).getSemanticsData().hasAction(SemanticsAction.longPress), isTrue);
    await longPress(tester);
    expect(voiceSheet, findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.readAloudAddProvider), findsNothing);
    expect(find.byKey(ModelsChangeKeys.readAloudModel('eghelper')), findsOneWidget);
    expect(agent.speaks, isEmpty);
    expect(tooltip(tester), 'Read aloud');
    await closeSheet(tester);
    expect(voiceSheet, findsNothing);
    // A tap after the long press still starts the reading.
    await tap(tester);
    expect(agent.asked, ['First one.']);
  });

  testWidgets('a long press while playing opens the sheet and the reading goes on', (tester) async {
    await pump(tester, answers: ['Only one.']);
    await tap(tester);
    expect(tester.widget<IconButton>(button).onLongPress, isNotNull, reason: 'loading keeps the long press');
    agent.audio(0);
    await settle(tester);
    expect(tooltip(tester), 'Pause reading');
    await longPress(tester);
    expect(voiceSheet, findsOneWidget);
    expect(player.silent, isFalse, reason: 'opening the sheet never silences a running reading');
    expect(agent.cancels, isEmpty);
    expect(tooltip(tester), 'Pause reading');
    await closeSheet(tester);
    // A tap while playing still pauses.
    await tap(tester);
    expect(tooltip(tester), 'Resume reading');
    expect(tester.widget<IconButton>(button).onLongPress, isNotNull, reason: 'paused keeps the long press');
    // Opening the choice from a paused reading stops it: no resume mark and
    // no highlight survive, and the window shows no reading-active line.
    await longPress(tester);
    expect(cubit.state.status, ReadAloudStatus.idle);
    expect(highlighted(tester), isEmpty);
    expect(find.textContaining('being read right now'), findsNothing);
    await closeSheet(tester);
    expect(tooltip(tester), 'Read aloud');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('a mouse long press opens the voice sheet too', (tester) async {
    await pump(tester);
    await longPress(tester, kind: PointerDeviceKind.mouse);
    expect(voiceSheet, findsOneWidget);
    expect(agent.speaks, isEmpty);
  });

  testWidgets('a stored cloud voice is marked in the sheet the long press opens', (tester) async {
    await pump(tester);
    agent.cloud.autoReadAloudChoice = {'provider_id': 'gemini-1', 'model': 'flash-lite', 'voice': 'Kore'};
    await longPress(tester);
    expect(voiceSheet, findsOneWidget);
    expect(providerSelected(tester, ModelsChangeKeys.readAloudProvider('gemini-1')), isTrue);
    expect(rowSelected(tester, ModelsChangeKeys.readAloudVoice('Kore')), isTrue);
    expect(rowSelected(tester, ModelsChangeKeys.readAloudVoice('Puck')), isFalse);
    expect(rowSelected(tester, ModelsChangeKeys.readAloudModel('flash-lite')), isFalse);
    // Exactly the chosen provider and the chosen voice carry a check.
    expect(find.descendant(of: voiceSheet, matching: find.byIcon(Icons.check_circle)), findsNWidgets(2));
  });

  testWidgets('an unanswered state marks no voice as chosen', (tester) async {
    await pump(tester);
    await longPress(tester, answerChoice: false);
    // The choice question times out on the existing state timeout.
    await tester.pump(ReadAloudClient.stateTimeout + const Duration(milliseconds: 100));
    await settle(tester);
    await settle(tester);
    await settle(tester);
    expect(voiceSheet, findsOneWidget);
    expect(providerSelected(tester, ModelsChangeKeys.readAloudProvider('local')), isFalse);
    expect(providerSelected(tester, ModelsChangeKeys.readAloudProvider('gemini-1')), isFalse);
    expect(find.descendant(of: voiceSheet, matching: find.byIcon(Icons.check_circle)), findsNothing);
  });

  testWidgets('a voice picked in the sheet is the voice of the next reading', (tester) async {
    await pump(tester, answers: ['Only one.']);
    await longPress(tester);
    expect(providerSelected(tester, ModelsChangeKeys.readAloudProvider('local')), isTrue);
    expect(rowSelected(tester, ModelsChangeKeys.readAloudVoice('male')), isTrue);
    expect(rowSelected(tester, ModelsChangeKeys.readAloudVoice('female')), isFalse);
    await tester.tap(find.byKey(ModelsChangeKeys.readAloudVoice('female')));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    await settle(tester);
    await settle(tester);
    expect(voiceSheet, findsNothing);
    expect(cubit.storedChoice?.voice, 'female');
    await tap(tester);
    expect(agent.speaks.single['voice'], 'female');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('add provider inside the voice sheet opens the add provider flow', (tester) async {
    getIt.registerLazySingleton<ProviderSetupClient>(() => _FakeSetupClient());
    addTearDown(() => getIt.unregister<ProviderSetupClient>());
    await pump(tester);
    await longPress(tester);
    expect(voiceSheet, findsOneWidget);
    final addProvider = find.byKey(ModelsChangeKeys.readAloudAddProvider);
    final scrollable = find
        .descendant(
          of: find.descendant(of: voiceSheet, matching: find.byType(CustomScrollView)),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(addProvider, 200, scrollable: scrollable);
    await settle(tester);
    await tester.ensureVisible(addProvider);
    await settle(tester);
    await tester.tap(addProvider);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
    await settle(tester);
    expect(voiceSheet, findsNothing);
    expect(find.byKey(const Key('add_provider_dialog')), findsOneWidget);
  });

  testWidgets('deleting the voice in use re-asks state over cloud and refreshes the declared capability over local', (
    tester,
  ) async {
    Future<void> settleAll() async {
      for (var i = 0; i < 6; i++) {
        await settle(tester);
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    Future<void> deleteLocal() async {
      final delete = find.byKey(ModelsChangeKeys.readAloudLocalDelete);
      await tester.ensureVisible(delete);
      await settle(tester);
      await tester.tap(delete);
      await settleAll();
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudLocalDeleteConfirm));
      await settleAll();
    }

    // Cloud route: the button came from the Agent's state answer, so a
    // delete must ask again; a false answer stops the playing reading
    // (the speaker stays, now known but not ready) without reopening the
    // conversation.
    await pump(tester, declared: const {}, answers: const ['Only one.']);
    await settle(tester);
    agent.stateResult(agent.stateAsks.single['request_id'] as String, available: true);
    await settle(tester);
    await settle(tester);
    await tap(tester);
    agent.audio(0);
    await settle(tester);
    expect(tooltip(tester), 'Pause reading');
    await longPress(tester);
    expect(player.silent, isFalse, reason: 'a playing reading goes on under the window');
    agent.cloud.autoReadAloudChoice = null;
    agent.cloud.autoReadAloudAvailable = null;
    final asksBeforeDelete = agent.stateAsks.length;
    await deleteLocal();
    expect(capabilities.forced, contains(_deviceId));
    expect(agent.stateAsks.length, greaterThan(asksBeforeDelete), reason: 'state asked again after delete');
    agent.stateResult(agent.stateAsks.last['request_id'] as String, available: false);
    await settle(tester);
    await settle(tester);
    expect(player.silent, isTrue, reason: 'the reading in use stops with its voice');
    expect(highlighted(tester), isEmpty);
    await closeSheet(tester);
    expect(button, findsOneWidget, reason: 'known but not ready keeps the speaker');
    expect(tooltip(tester), 'Read aloud');

    // Local route: no state question; the forced capability refresh answers
    // without read_aloud and the button follows the declaration. (The fake
    // capabilities cubit survives the re-pump, so declare on it directly.)
    capabilities.refresh(const {'read_aloud': true});
    await settle(tester);
    await pump(tester, declared: const {'read_aloud': true}, localDevice: true);
    await settle(tester);
    await settle(tester);
    expect(tooltip(tester), 'Read aloud');
    agent.local.autoAnswerReadAloudCatalogue = true;
    agent.local.autoReadAloudOptions = {
      'local_models': [
        {
          'id': 'eghelper',
          'name': 'Egyptian Arabic',
          'installed': true,
          'download_bytes': 1024,
          'voices': [
            {'id': 'male', 'name': 'Egyptian Male', 'gender': 'male'},
            {'id': 'female', 'name': 'Egyptian Female', 'gender': 'female'},
          ],
        },
      ],
      'providers': <Object?>[],
    };
    agent.local.autoReadAloudChoice = {'provider_id': 'local', 'model': 'eghelper', 'voice': 'male'};
    await longPress(tester);
    expect(voiceSheet, findsOneWidget);
    int localStateAsks() => agent.local.capturedCommands.where((sent) => sent['command'] == 'read_aloud.state').length;
    final localAsksBeforeDelete = localStateAsks();
    capabilities.nextDeclared = const {};
    await deleteLocal();
    await settle(tester);
    await settle(tester);
    expect(localStateAsks(), localAsksBeforeDelete, reason: 'the local route asks no state question');
    await closeSheet(tester);
    expect(button, findsNothing, reason: 'the refreshed declared capability carries no read_aloud');
  });
}
