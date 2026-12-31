import 'dart:io';

import 'package:sanad_agent/core/appearance/appearance_store.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/infrastructure/tts/cloud_tts_bindings.dart';
import 'package:sanad_agent/infrastructure/tts/egyptian_tts_worker.dart';
import 'package:sanad_agent/infrastructure/tts/read_aloud_source.dart';
import 'package:sanad_agent/infrastructure/tts/tts_egyptian_config.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities_loader.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

/// Capability loading only needs the slash-command catalog, and this test is
/// about the advertised Agent version rather than workspace discovery.
class _EmptyWorkspaceRuntimeService extends LocalWorkspaceRuntimeService {
  _EmptyWorkspaceRuntimeService({required super.sanadHomePath});

  @override
  Future<List<Map<String, dynamic>>> searchSlashCommands({
    String? query,
    String? workspaceId,
  }) async => const [];
}

class _DefaultAppearanceStore extends AppearanceStore {
  const _DefaultAppearanceStore();

  @override
  Future<Map<String, dynamic>> readAppearance() async =>
      AppearanceStore.defaultAppearance;
}

void main() {
  test('AgentCapabilities defaults advertise model-scoped thinking source', () {
    final capabilities = AgentCapabilities(displayName: 'Sanad Agent');

    expect(capabilities.thinkingModeSource, 'model');
    expect(capabilities.thinkingModes, isEmpty);
    expect(
      capabilities.toJson()['capabilities']['thinking_mode_source'],
      'model',
    );
    expect(
      capabilities.toJson()['capabilities']['thinking_modes_list'],
      isEmpty,
    );
  });

  test('AgentCapabilities advertises pending_steer_send_now_v1', () {
    final capabilities = AgentCapabilities(displayName: 'Sanad Agent');

    expect(
      capabilities.toJson()['capabilities']['pending_steer_send_now_v1'],
      isTrue,
    );
  });

  test('AgentCapabilities advertises session_notifications_v1', () {
    final capabilities = AgentCapabilities(displayName: 'Sanad Agent');

    expect(
      capabilities.toJson()['capabilities']['session_notifications_v1'],
      isTrue,
    );
  });

  test('AgentCapabilities advertises conversation_hooks_v1', () {
    final capabilities = AgentCapabilities(displayName: 'Sanad Agent');

    expect(
      capabilities.toJson()['capabilities']['conversation_hooks_v1'],
      isTrue,
    );
  });

  test(
    'AgentCapabilities serializes agent_version inside nested capabilities',
    () {
      final capabilities = AgentCapabilities(
        displayName: 'Sanad Agent',
        agentVersion: '1.2.3',
      );

      final payload = capabilities.toJson();

      expect(payload['capabilities']['agent_version'], '1.2.3');
      expect(payload.containsKey('agent_version'), isFalse);
      expect(payload['bridge_version'], '1.0.0');
    },
  );

  test('AgentCapabilities omits agent_version when not reported', () {
    final payload = AgentCapabilities(displayName: 'Sanad Agent').toJson();

    expect(payload['capabilities'].containsKey('agent_version'), isFalse);
  });

  test('loadSanadCapabilities advertises the running Agent version', () async {
    final tempDir = Directory.systemTemp.createTempSync(
      'sanad-capabilities-test',
    );
    addTearDown(() async {
      if (getIt.isRegistered<LocalWorkspaceRuntimeService>()) {
        await getIt.unregister<LocalWorkspaceRuntimeService>();
      }
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    if (getIt.isRegistered<LocalWorkspaceRuntimeService>()) {
      await getIt.unregister<LocalWorkspaceRuntimeService>();
    }
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      _EmptyWorkspaceRuntimeService(sanadHomePath: tempDir.path),
    );

    final capabilities = await loadSanadCapabilities(
      appearanceStore: const _DefaultAppearanceStore(),
    );

    expect(
      capabilities.toJson()['capabilities']['agent_version'],
      loadAgentVersion(),
    );
  });
  test('read_aloud is advertised only with the installed helper', () async {
    final dir = Directory.systemTemp.createTempSync('read-aloud-capability');
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      _EmptyWorkspaceRuntimeService(sanadHomePath: dir.path),
    );
    final worker = EgyptianTtsWorker(
      config: TtsEgyptianConfig(helperDir: dir.path),
    );
    getIt.registerSingleton<EgyptianTtsWorker>(worker);
    addTearDown(() async {
      await getIt.unregister<EgyptianTtsWorker>();
      await getIt.unregister<LocalWorkspaceRuntimeService>();
      await worker.close();
      dir.deleteSync(recursive: true);
    });

    Future<Object?> advertised() async {
      final capabilities = await loadSanadCapabilities(
        appearanceStore: const _DefaultAppearanceStore(),
      );
      return capabilities.toJson()['capabilities']['read_aloud'];
    }

    expect(await advertised(), isFalse);
    final executable = Platform.isWindows ? 'eghelper.exe' : 'eghelper';
    File('${dir.path}/$executable').createSync();
    expect(await advertised(), isTrue);
    expect(worker.state, TtsWorkerState.stopped);
  });

  test('a chosen cloud voice needs its own ready connection', () async {
    final dir = Directory.systemTemp.createTempSync(
      'read-aloud-cloud-capability',
    );
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      _EmptyWorkspaceRuntimeService(sanadHomePath: dir.path),
    );
    final worker = EgyptianTtsWorker(
      config: TtsEgyptianConfig(helperDir: dir.path),
    );
    File(
      '${dir.path}/${Platform.isWindows ? 'eghelper.exe' : 'eghelper'}',
    ).createSync();
    getIt.registerSingleton<EgyptianTtsWorker>(worker);
    final store = ReadAloudSourceStore(sanadHome: dir.path);
    getIt.registerSingleton<ReadAloudSourceStore>(store);
    addTearDown(() async {
      await getIt.unregister<ReadAloudSourceStore>();
      await getIt.unregister<EgyptianTtsWorker>();
      await getIt.unregister<LocalWorkspaceRuntimeService>();
      await worker.close();
      dir.deleteSync(recursive: true);
    });

    Future<Object?> advertised() async {
      final capabilities = await loadSanadCapabilities(
        appearanceStore: const _DefaultAppearanceStore(),
      );
      return capabilities.toJson()['capabilities']['read_aloud'];
    }

    expect(await advertised(), isTrue);
    await store.write(
      const ReadAloudChoice.cloud(
        providerId: 'missing-connection',
        model: kGeminiFlashLiteTtsModel,
        voice: 'Kore',
      ),
    );
    expect(await advertised(), isFalse, reason: 'no such connection');
    await store.write(const ReadAloudChoice.local());
    expect(await advertised(), isTrue);
  });
}
