import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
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
    transport.emit(
      dictationStatusEvent(selected: 'again', ready: true, models: [model('again')]),
    );
    await pumpEventQueue();
    expect(cache.modelFor('dev-a')!.models.single.id, 'again');

    final session = cache.pickerSession;
    cache.retainDevices({'dev-a'}, reset: true);
    expect(cache.pickerSession, session + 1);
    expect(cache.modelFor('dev-a'), isNull);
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
