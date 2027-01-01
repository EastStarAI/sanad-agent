import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_model_cache.dart';

import '../../helpers/dictation_fakes.dart';

void main() {
  final deviceA = DeviceConfig(id: 'dev-a', name: 'Mac A', isOnline: true);
  final deviceB = DeviceConfig(id: 'dev-b', name: 'Mac B', isOnline: true);

  Map<String, dynamic> model(String id) => {
    'id': id,
    'name': 'Model $id',
    'installed': true,
    'hosted': true,
  };

  test('keeps the last answer per device and projects a cached device at once', () async {
    final resolver = FakeDictationResolver();
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
    );
    addTearDown(cubit.close);

    final firstA = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    final tA = resolver.latest('dev-a');
    expect(cubit.cachedModelFor('dev-a'), isNull);
    expect(cubit.modelReadingFor('dev-a'), isTrue);
    tA.emit(
      dictationStatusEvent(
        selected: 'a1',
        ready: true,
        models: [model('a1')],
      ),
    );
    await pumpEventQueue();
    await firstA;
    expect(cubit.cachedModelFor('dev-a')!.models.single.id, 'a1');
    expect(cubit.modelReadingFor('dev-a'), isFalse);
    expect(cubit.state.modelDeviceId, 'dev-a');

    final firstB = cubit.refreshStatus(deviceB);
    await pumpEventQueue();
    expect(cubit.state.modelDeviceId, 'dev-b');
    expect(cubit.state.model.models, isEmpty, reason: 'B was never read');
    final tB = resolver.latest('dev-b');
    tB.emit(
      dictationStatusEvent(
        selected: 'b1',
        ready: true,
        models: [model('b1'), model('b2')],
      ),
    );
    await pumpEventQueue();
    await firstB;
    expect(cubit.cachedModelFor('dev-a')!.models.single.id, 'a1');
    expect(cubit.cachedModelFor('dev-b')!.models.length, 2);

    final secondA = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    expect(cubit.state.modelDeviceId, 'dev-a');
    expect(cubit.state.model.models.single.id, 'a1', reason: 'A shows its cache while re-reading');
    expect(cubit.modelReadingFor('dev-a'), isTrue);
    expect(cubit.state.modelUpdating, isTrue);
    final tA2 = resolver.latest('dev-a');
    tA2.emit(
      dictationStatusEvent(
        selected: 'a2',
        ready: true,
        models: [model('a1'), model('a2')],
      ),
    );
    await pumpEventQueue();
    await secondA;
    expect(cubit.state.model.models.length, 2);
    expect(cubit.cachedModelFor('dev-a')!.models.length, 2);
    expect(cubit.modelReadingFor('dev-a'), isFalse);
    expect(cubit.state.modelUpdating, isFalse);
  });

  test('a timed-out quiet read leaves the device list untouched', () async {
    final resolver = FakeDictationResolver();
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
    );
    addTearDown(cubit.close);

    final first = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    resolver.latest('dev-a').emit(
      dictationStatusEvent(selected: 'a1', ready: true, models: [model('a1')]),
    );
    await pumpEventQueue();
    await first;

    await cubit.refreshStatus(deviceA, timeout: const Duration(milliseconds: 20));
    expect(cubit.cachedModelFor('dev-a')!.models.single.id, 'a1');
    expect(cubit.state.model.models.single.id, 'a1');
    expect(cubit.modelReadingFor('dev-a'), isFalse);
    expect(cubit.state.modelUpdating, isFalse);
  });

  test('overlapping status reads for one device are joined', () async {
    final resolver = FakeDictationResolver();
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
    );
    addTearDown(cubit.close);

    final first = cubit.refreshStatus(deviceA);
    final second = cubit.refreshStatus(deviceA);
    expect(identical(first, second), isTrue);
    await pumpEventQueue();
    final transport = resolver.latest('dev-a');
    expect(transport.commandNames.where((c) => c == 'status').length, 1);

    transport.emit(
      dictationStatusEvent(
        selected: 'a1',
        ready: true,
        models: [model('a1')],
      ),
    );
    await pumpEventQueue();
    await Future.wait([first, second]);
    expect(cubit.cachedModelFor('dev-a')!.models.single.id, 'a1');
    expect(cubit.modelReadingFor('dev-a'), isFalse);
  });

  test('cache retention drops a departed device and fences its late answers', () async {
    final resolver = FakeDictationResolver();
    final cache = DictationModelCache();
    addTearDown(cache.dispose);
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
      modelCache: cache,
    );
    addTearDown(cubit.close);

    final status = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    final transport = resolver.latest('dev-a');
    transport.emit(
      dictationStatusEvent(selected: 'a1', ready: true, models: [model('a1')]),
    );
    await pumpEventQueue();
    await status;
    expect(cache.modelFor('dev-a')!.models.single.id, 'a1');

    cache.retainDevices({'dev-b'});
    expect(cache.isLive('dev-a'), isFalse);
    expect(cache.modelFor('dev-a'), isNull);
    transport.emit(
      dictationStatusEvent(selected: 'late', ready: true, models: [model('late')]),
    );
    await pumpEventQueue();
    expect(cache.modelFor('dev-a'), isNull);

    cache.retainDevices({'dev-a', 'dev-b'});
    // Re-adding raises the generation: the old transport's late reply is
    // still fenced, even though the device is live again.
    transport.emit(
      dictationStatusEvent(selected: 'again', ready: true, models: [model('again')]),
    );
    await pumpEventQueue();
    expect(cache.modelFor('dev-a'), isNull);

    // A fresh generation uses a new transport, not the old event stream.
    final fresh = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    final freshTransport = resolver.latest('dev-a');
    expect(freshTransport, isNot(same(transport)));
    transport.emit(
      dictationStatusEvent(selected: 'old-account', ready: true, models: [model('old-account')]),
    );
    await pumpEventQueue();
    expect(cache.modelFor('dev-a'), isNull);
    freshTransport.emit(
      dictationStatusEvent(selected: 'fresh', ready: true, models: [model('fresh')]),
    );
    await pumpEventQueue();
    await fresh;
    expect(cache.modelFor('dev-a')!.models.single.id, 'fresh');

    final session = cache.pickerSession;
    cache.retainDevices({'dev-a'}, reset: true);
    expect(cache.pickerSession, session + 1);
    expect(cache.modelFor('dev-a'), isNull);
    freshTransport.emit(
      dictationStatusEvent(selected: 'old-account', ready: true, models: [model('old-account')]),
    );
    await pumpEventQueue();
    expect(cache.modelFor('dev-a'), isNull);
  });

  test('a retained device across sign-out drops late replies and joined reads of the older generation', () async {
    // The reviewer's probe (r2-late-reset-repro): a local device survives
    // logout in the live set, yet a late status on the old transport must
    // not refill the cache cleared by the reset.
    final resolver = FakeDictationResolver();
    final cache = DictationModelCache();
    addTearDown(cache.dispose);
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
      modelCache: cache,
    );
    addTearDown(cubit.close);

    final status = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    final transport = resolver.latest('dev-a');
    transport.emit(
      dictationStatusEvent(selected: 'a1', ready: true, models: [model('a1')]),
    );
    await pumpEventQueue();
    await status;
    expect(cache.modelFor('dev-a')!.models.single.id, 'a1');

    // A joined read is in flight when the account resets around the
    // retained local device.
    final joined1 = cubit.refreshStatus(deviceA);
    final joined2 = cubit.refreshStatus(deviceA);
    expect(identical(joined1, joined2), isTrue);
    await pumpEventQueue();
    cache.retainDevices({'dev-a'}, reset: true);
    await Future.wait([joined1, joined2]);
    expect(cache.modelFor('dev-a'), isNull);
    expect(cubit.state.model.models, isEmpty);

    transport.emit(
      dictationStatusEvent(selected: 'old-account', ready: true, models: [model('old-account')]),
    );
    await pumpEventQueue();
    expect(cache.modelFor('dev-a'), isNull, reason: 'the probe: old-account must not refill');
    expect(cubit.state.model.models, isEmpty);

    // A fresh read under the new generation works again.
    final fresh = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    final freshTransport = resolver.latest('dev-a');
    expect(freshTransport, isNot(same(transport)));
    transport.emit(
      dictationStatusEvent(selected: 'old-account', ready: true, models: [model('old-account')]),
    );
    await pumpEventQueue();
    expect(cache.modelFor('dev-a'), isNull);
    freshTransport.emit(
      dictationStatusEvent(selected: 'fresh', ready: true, models: [model('fresh')]),
    );
    await pumpEventQueue();
    await fresh;
    expect(cache.modelFor('dev-a')!.models.single.id, 'fresh');
  });

  test('a slow connection resolving after the window closed by a device change sends nothing', () async {
    final resolver = _GatedResolver();
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
    );
    addTearDown(cubit.close);

    var windowCurrent = true;
    final selecting = cubit.selectModel(
      'a1',
      device: deviceA,
      stillCurrent: () => windowCurrent,
    );
    await pumpEventQueue();
    windowCurrent = false; // the device change closed the window
    resolver.complete('dev-a');
    await selecting;
    await pumpEventQueue();
    expect(resolver.transports['dev-a']!.commands, isEmpty);
    expect(cubit.state.errorCode, isNull);
  });

  test('a slow connection resolving after removal sends nothing and closes calmly', () async {
    final resolver = _GatedResolver();
    final cache = DictationModelCache();
    addTearDown(cache.dispose);
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
      modelCache: cache,
    );
    addTearDown(cubit.close);

    final selecting = cubit.selectModel('a1', device: deviceA);
    await pumpEventQueue();
    cache.retainDevices({'dev-b'}); // A leaves the inventory mid-connect
    resolver.complete('dev-a');
    await selecting;
    await pumpEventQueue();
    final transport = resolver.transports['dev-a']!;
    expect(transport.commands, isEmpty);
    expect(transport.closed, isTrue);
    expect(cubit.state.errorCode, isNull);
  });

  test('account reset releases a cloud selection without waiting for its old reply', () async {
    final resolver = FakeDictationResolver();
    final cache = DictationModelCache()..retainDevices({'dev-a'});
    addTearDown(cache.dispose);
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      modelCache: cache,
    );
    addTearDown(cubit.close);
    final choice = cubit.selectTranscriptionSource(device: deviceA, providerId: 'groq');
    await pumpEventQueue();
    expect(resolver.latest('dev-a').commandNames, ['selectTranscriptionSource']);
    cache.retainDevices({'dev-a'}, reset: true);
    expect(await choice.timeout(const Duration(seconds: 1)), isFalse);
  });

  test('inventory refresh preserves final text; account reset settles an active send', () async {
    final resolver = FakeDictationResolver();
    final cache = DictationModelCache()..retainDevices({'dev-a'});
    addTearDown(cache.dispose);
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      modelCache: cache,
    );
    addTearDown(cubit.close);
    await cubit.start(deviceA);
    final transport = resolver.latest('dev-a');
    transport.emit({'event': 'dictation_ready', 'model_id': 'a1'});
    await pumpEventQueue();
    final send = cubit.sendWhenSettled();
    cache.retainDevices({'dev-a', 'dev-b'});
    cache.retainDevices({'dev-a'});
    transport.emit({'event': 'dictation_final', 'text': 'kept'});
    transport.emit({'event': 'dictation_done', 'segments': 1});
    expect(await send.timeout(const Duration(seconds: 1)), isTrue);

    await cubit.start(deviceA);
    final next = resolver.latest('dev-a');
    next.emit({'event': 'dictation_ready', 'model_id': 'a1'});
    await pumpEventQueue();
    final nextSend = cubit.sendWhenSettled();
    cache.retainDevices({'dev-a'}, reset: true);
    expect(cubit.state.isActive, isFalse);
    expect(await nextSend.timeout(const Duration(seconds: 1)), isFalse);
  });

  test('a plain reconnect of the same device keeps download progress', () async {
    final resolver = FakeDictationResolver();
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
      // Park the post-disconnect recovery: this test drives the reconnect
      // itself instead of waiting out its bounded retries.
      delay: (_) => Completer<void>().future,
    );
    addTearDown(cubit.close);

    final status = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    final first = resolver.latest('dev-a');
    first.emit(
      dictationStatusEvent(
        selected: 'a1',
        ready: true,
        models: [model('a1')],
        install: {
          'model_id': 'a1',
          'received_bytes': 25,
          'total_bytes': 100,
          'bytes_per_second': 5,
        },
      ),
    );
    await pumpEventQueue();
    await status;
    expect(cubit.state.model.downloadProgress, closeTo(0.25, 1e-9));

    // The socket drops and a plain reconnect (same device, same account)
    // resolves a new transport: the generation does not rise, so the
    // daemon's continuing download reports progress again.
    await first.close();
    await pumpEventQueue();
    final reread = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    final second = resolver.latest('dev-a');
    expect(second, isNot(same(first)));
    second.emit(
      dictationStatusEvent(
        selected: 'a1',
        ready: true,
        models: [model('a1')],
        install: {
          'model_id': 'a1',
          'received_bytes': 50,
          'total_bytes': 100,
          'bytes_per_second': 5,
        },
      ),
    );
    await pumpEventQueue();
    await reread;
    expect(cubit.state.model.installingModelId, 'a1');
    expect(cubit.state.model.downloadProgress, closeTo(0.5, 1e-9));
    expect(cubit.cachedModelFor('dev-a')!.downloadProgress, closeTo(0.5, 1e-9));
  });

  test('download progress builds on the answering device cache', () async {
    final resolver = FakeDictationResolver();
    final cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
    );
    addTearDown(cubit.close);

    final status = cubit.refreshStatus(deviceA);
    await pumpEventQueue();
    final tA = resolver.latest('dev-a');
    tA.emit(
      dictationStatusEvent(
        selected: 'a1',
        ready: true,
        models: [
          {'id': 'a1', 'name': 'Model a1', 'installed': false, 'hosted': true},
        ],
      ),
    );
    await pumpEventQueue();
    await status;

    await cubit.installModel('a1', device: deviceA);
    tA.emit({
      'event': 'stt_download_progress',
      'model_id': 'a1',
      'received_bytes': 25,
      'total_bytes': 100,
      'bytes_per_second': 5,
    });
    await pumpEventQueue();
    expect(cubit.state.model.installingModelId, 'a1');
    expect(cubit.state.model.downloadProgress, closeTo(0.25, 1e-9));
    expect(cubit.cachedModelFor('dev-a')!.installingModelId, 'a1');
  });
}

/// A resolver whose connection lands only when the test completes it, so a
/// boundary can move while `_ensureTransport` is still awaiting it.
class _GatedResolver implements DictationResolver {
  final Map<String, Completer<DictationTransport>> _gates = {};
  final Map<String, FakeDictationTransport> transports = {};

  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) {
    final transport = FakeDictationTransport(device.id);
    transports[device.id] = transport;
    final gate = Completer<DictationTransport>();
    _gates[device.id] = gate;
    return gate.future;
  }

  void complete(String deviceId) => _gates[deviceId]!.complete(transports[deviceId]!);
}
