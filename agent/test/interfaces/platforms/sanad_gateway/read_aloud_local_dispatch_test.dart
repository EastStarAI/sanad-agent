/// Task 1348: the read-aloud commands as local Clients reach them, over the
/// daemon's own WebSocket transport.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/di_read_aloud.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/read_aloud_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_daemon_server_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_security.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/read_aloud_session_owner.dart';
import 'package:test/test.dart';

import '../../../support/ephemeral_loopback_port.dart';
import '../../../support/isolated_sanad_test_home.dart';
import '../../../support/memory_agent_secret_store.dart';
import '../../../tts/support/fake_tts_engine.dart';

const _token = LocalGatewayCredential('read-aloud-token');
const _deadline = Duration(seconds: 20);

void main() {
  useIsolatedSanadTestHome();

  late LocalDaemonServerPlatform platform;
  late FakeTtsEngine engine;
  late int port;

  setUp(() async {
    engine = FakeTtsEngine();
    await bindOnReservedLoopbackPort((candidatePort) async {
      await getIt.reset();
      port = candidatePort;
      getIt.registerSingleton<Config>(_TestConfig(candidatePort));
      getIt.registerSingleton<AuthManager>(_TestAuthManager());
      getIt.registerSingleton<SanadProtocolBridge>(SanadProtocolBridge());
      getIt.registerSingleton<PlatformRuntimeBridge>(PlatformRuntimeBridge());
      registerReadAloudServices(getIt);
      platform = LocalDaemonServerPlatform(
        security: LocalGatewaySecurity(
          config: LocalGatewaySecurityConfig(allowedPort: candidatePort),
          expectedToken: _token,
        ),
      );
      try {
        await platform.initialize();
      } on SocketException {
        await platform.dispose();
        rethrow;
      }
    });
  });

  tearDown(() => platform.dispose());

  void useFakeEngine({ReadAloudSourceStore? source}) {
    getIt.unregister<ReadAloudCommandHandler>();
    getIt.registerSingleton(
      ReadAloudCommandHandler(
        sessions: ReadAloudSessionOwner(engine: () => engine),
        available: () => true,
        source: source,
        localEngine: () => engine,
      ),
    );
  }

  test('read_aloud.state answers the asking client', () async {
    useFakeEngine();
    final asking = await _Client.connect(port);
    asking.send('read_aloud.state', {'request_id': 'state-1'});
    final result = await asking.next();
    expect(result['event'], 'read_aloud.state_result');
    expect(result['payload'], {'request_id': 'state-1', 'available': true});
    expect(result['delivery'], {'scope': 'origin', 'request_id': 'state-1'});

    asking.send('read_aloud.state', {'request_id': 'state-2'});
    expect((await asking.next())['payload'], {
      'request_id': 'state-2',
      'available': true,
    });
    await asking.close();
  });

  test('read_aloud.state states the stored cloud choice', () async {
    final source = ReadAloudSourceStore(
      sanadHome: getIt<ReadAloudSourceStore>().sanadHome,
    );
    await source.write(
      const ReadAloudChoice.cloud(
        providerId: 'gemini-1',
        model: 'flash-lite',
        voice: 'Kore',
      ),
    );
    useFakeEngine(source: source);
    final asking = await _Client.connect(port);
    asking.send('read_aloud.state', {'request_id': 'state-1'});
    final result = await asking.next();
    expect(result['payload'], {
      'request_id': 'state-1',
      'available': true,
      'provider_id': 'gemini-1',
      'model': 'flash-lite',
      'voice': 'Kore',
      'ready': false,
      'reason': 'provider_missing',
    });
    await asking.close();
  });

  test(
    'read_aloud.sample speaks the fixed sentence over the local socket',
    () async {
      useFakeEngine();
      final asking = await _Client.connect(port);
      asking.send('read_aloud.sample', {
        'request_id': 'sample-1',
        'provider_id': 'local',
        'model': 'eghelper',
        'voice': 'female',
        'language': 'en',
        'reading_id': 'r',
        'seq': 1,
      });
      await engine.waitForSpoken(1);
      expect(
        engine.spoken.single.text,
        'Hello, this is a short sample of the reading voice.',
      );
      expect(engine.spoken.single.voice, TtsVoice.female);
      engine.spoken.single.sound.add(Uint8List.fromList([1, 2]));
      await engine.spoken.single.sound.close();
      final audio = await asking.next();
      expect(audio['event'], 'read_aloud.audio');
      expect(audio['request_id'], 'sample-1');
      final done = await asking.next();
      expect(done['event'], 'read_aloud.done');
      expect((done['payload'] as Map)['cancelled'], isFalse);
      await asking.close();
    },
  );

  test('an Agent without the helper answers not_installed', () async {
    final client = await _Client.connect(port);
    client.speak('one');
    final event = await client.next();
    expect(event['event'], 'read_aloud.error');
    expect(event['payload'], {'request_id': 'one', 'code': 'not_installed'});
    await client.close();
  });

  test(
    'only the asking client is answered, and nothing of the text is logged',
    () async {
      useFakeEngine();
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final records = <LogRecord>[];
      final logs = Logger.root.onRecord.listen(records.add);
      addTearDown(() async {
        Logger.root.level = previousLevel;
        await logs.cancel();
      });
      final asking = await _Client.connect(port);
      final other = await _Client.connect(port);
      asking.speak('one', text: 'private words');
      // Neither a cancel by another client nor its own request id clash counts.
      other.send('read_aloud.cancel', {'request_id': 'one'});
      other.speak('one', text: 'of the other');
      await engine.waitForSpoken(1);
      engine.spoken[0].sound.add(Uint8List.fromList([1, 2]));
      await engine.spoken[0].sound.close();

      final audio = await asking.next();
      expect(audio['event'], 'read_aloud.audio');
      expect(audio['type'], 'device_event');
      expect(audio['request_id'], 'one');
      expect(audio['delivery'], {'scope': 'origin', 'request_id': 'one'});
      expect(audio.containsKey('session_id'), isFalse);
      expect((audio['payload'] as Map)['pcm'], base64Encode([1, 2]));
      final done = await asking.next();
      expect(done['event'], 'read_aloud.done');
      expect(done['payload'], {'request_id': 'one', 'cancelled': false});

      await engine.waitForSpoken(2);
      await engine.spoken[1].sound.close();
      expect(
        (await other.next())['event'],
        'read_aloud.done',
        reason: 'its first event is its own end, so it saw none of the sound',
      );
      expect(
        records.where(
          (r) => '${r.message} ${r.error}'.contains('private words'),
        ),
        isEmpty,
      );
      expect(
        records.where(
          (r) =>
              r.level >= Level.INFO && r.message.contains('read_aloud.audio'),
        ),
        isEmpty,
      );
      await asking.close();
      await other.close();
    },
  );

  test('a client that disconnects cancels its own requests', () async {
    useFakeEngine();
    final leaving = await _Client.connect(port);
    final staying = await _Client.connect(port);
    leaving
      ..speak('one')
      ..speak('two');
    await engine.waitForSpoken(1);
    staying.speak('three', text: 'staying');
    await leaving.close();

    await engine.waitForSpoken(2);
    expect(engine.cancelled, [engine.spoken[0].id]);
    expect(engine.spoken[1].text, 'staying');
    await engine.spoken[1].sound.close();
    expect((await staying.next())['event'], 'read_aloud.done');
    await staying.close();
  });

  // Task 1384: the voice list commands answer over the same local envelope.
  test(
    'the voice list commands answer their sender and keep the choice',
    () async {
      final client = await _Client.connect(port);
      client.send('read_aloud.options', {'request_id': 'o1'});
      final options = await client.next();
      expect(options['event'], 'read_aloud.options_result');
      expect(options['request_id'], 'o1');
      expect(options['delivery'], {'scope': 'origin', 'request_id': 'o1'});
      expect((options['payload'] as Map)['local_models'], hasLength(1));

      client.send('read_aloud.select', {
        'request_id': 's1',
        'provider_id': 'local',
        'model': 'eghelper',
        'voice': 'male',
      });
      final selected = await client.next();
      expect(selected['event'], 'read_aloud.select_result');
      expect((selected['payload'] as Map)['provider_id'], 'local');
      expect((selected['payload'] as Map)['voice'], 'male');
      expect((selected['payload'] as Map)['ready'], isFalse);
      await client.close();
    },
  );

  // Finding 3: an ordinary reading follows the stored Egyptian speaker, and
  // without a stored choice keeps the caller's voice as today.
  test('a stored local voice drives the next ordinary reading', () async {
    final source = ReadAloudSourceStore(
      sanadHome: getIt<ReadAloudSourceStore>().sanadHome,
    );
    useFakeEngine(source: source);
    final client = await _Client.connect(port);
    client.speak('legacy', voice: 'male');
    await engine.waitForSpoken(1);
    expect(engine.spoken[0].voice, TtsVoice.male);
    engine.spoken[0].sound.add(Uint8List.fromList([1]));
    await engine.spoken[0].sound.close();

    await source.write(const ReadAloudChoice.local(voice: 'female'));
    client.speak('female', voice: 'male');
    await engine.waitForSpoken(2);
    expect(engine.spoken[1].voice, TtsVoice.female);
    engine.spoken[1].sound.add(Uint8List.fromList([2]));
    await engine.spoken[1].sound.close();

    await source.write(const ReadAloudChoice.local(voice: 'male'));
    client.speak('male', voice: 'female');
    await engine.waitForSpoken(3);
    expect(engine.spoken[2].voice, TtsVoice.male);
    engine.spoken[2].sound.add(Uint8List.fromList([3]));
    await engine.spoken[2].sound.close();
    await client.close();
  });
}

extension on FakeTtsEngine {
  Future<void> waitForSpoken(int count) async {
    final deadline = DateTime.now().add(_deadline);
    while (spoken.length < count) {
      if (DateTime.now().isAfter(deadline)) {
        fail('the engine got ${spoken.length} of $count sentences');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

class _TestConfig extends Config {
  _TestConfig(this._port);

  final int _port;

  @override
  String get localGatewayHost => '127.0.0.1';

  @override
  int get localGatewayPort => _port;

  @override
  String get localGatewayUrl => 'http://127.0.0.1:$_port';
}

class _TestAuthManager extends AuthManager {
  _TestAuthManager() : super(secretStore: MemoryAgentSecretStore());

  @override
  String? get hardwareId => 'read-aloud-test-device';
}

class _Client {
  _Client._(this._socket, this._frames);

  final WebSocket _socket;
  final StreamIterator<dynamic> _frames;

  static Future<_Client> connect(int port) async {
    final socket = await WebSocket.connect(
      'ws://127.0.0.1:$port/ws',
      headers: {LocalGatewayCredentials.headerName: _token.value},
    );
    final client = _Client._(socket, StreamIterator<dynamic>(socket));
    expect((await client.next())['type'], 'register_success');
    return client;
  }

  void send(String command, Map<String, dynamic> payload) => _socket.add(
    jsonEncode({
      'type': 'execute_command',
      'command': command,
      'payload': payload,
    }),
  );

  void speak(
    String requestId, {
    String text = 'sentence',
    String voice = 'female',
  }) => send('read_aloud.speak', {
    'request_id': requestId,
    'text': text,
    'voice': voice,
  });

  Future<Map<String, dynamic>> next() async {
    if (!await _frames.moveNext().timeout(_deadline)) {
      fail('The transport closed before the expected frame.');
    }
    return jsonDecode(_frames.current as String) as Map<String, dynamic>;
  }

  Future<void> close() async {
    await _frames.cancel();
    await _socket.close();
  }
}
