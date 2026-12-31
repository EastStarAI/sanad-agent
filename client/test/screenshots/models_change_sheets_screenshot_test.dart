import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../widget/settings/support/models_page_fixtures.dart';

const _captureKey = Key('models_change_screenshot_capture');

Future<void> _loadCairo() async {
  final loader = FontLoader('Cairo');
  for (final name in [
    'Cairo-Regular.ttf',
    'Cairo-Medium.ttf',
    'Cairo-SemiBold.ttf',
    'Cairo-Bold.ttf',
  ]) {
    final bytes = await File('assets/fonts/$name').readAsBytes();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
  final symbols = await rootBundle.load(
    'packages/material_symbols_icons/lib/fonts/MaterialSymbolsOutlined.ttf',
  );
  final symbolLoader = FontLoader(
    'packages/material_symbols_icons/MaterialSymbolsOutlined',
  )..addFont(Future.value(symbols));
  await symbolLoader.load();
}

ModelCacheSnapshotDto _snapshot() => ModelCacheSnapshotDto.fromJson(const {
  'instances': [
    {
      'id': 'go',
      'display_name': 'OpenCode Go',
      'status': 'ready',
      'is_default': true,
      'cache_status': 'fetched',
      'models': [
        {'id': 'deepseek-v4.1-flash'},
        {'id': 'muse-ember-1.1'},
      ],
    },
    {
      'id': 'ollama',
      'display_name': 'Ollama',
      'status': 'ready',
      'cache_status': 'fetched',
      'models': [
        {'id': 'llama3.1'},
      ],
    },
  ],
  'recent': [],
});

Map<String, dynamic> _sttStatus() => {
  'event': 'stt_status',
  'selected': 'whisper-ar',
  'models': [
    {
      'id': 'whisper-ar',
      'name': 'Whisper Arabic',
      'installed': true,
      'hosted': true,
      'size_bytes': 874000000,
    },
    {
      'id': 'whisper-en',
      'name': 'Whisper English',
      'installed': true,
      'hosted': true,
      'size_bytes': 264241152,
    },
    {
      'id': 'whisper-small',
      'name': 'Whisper Arabic Small',
      'installed': false,
      'hosted': true,
      'size_bytes': 574000000,
    },
  ],
};

Future<void> _pumpFixed(WidgetTester tester, {int frames = 6}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _capture(WidgetTester tester, String fileName, String outputDir) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$outputDir${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
  });
}

Future<void> _openSurface(
  WidgetTester tester, {
  required String surface,
  required String outputDir,
  required String fileName,
  required Locale locale,
  required Size size,
}) async {
  await tester.runAsync(_loadCairo);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final device = DeviceConfig(
    id: 'dev-1',
    name: locale.languageCode == 'ar' ? '\u0645\u0627\u0643 \u0627\u0644\u0645\u0643\u062A\u0628' : 'Mac Desk',
    hardwareId: 'hw-1',
    isOnline: true,
  );
  final commands = FakeModelsCommands(
    response: modelsPayload(page: pageJson(searchProvider: 'ddg')),
  );
  final settings = FakeModelsSettings();
  final setup = FakeProviderSetup(
    instances: instanceJsons(),
    templates: providerTemplates(),
    snapshot: _snapshot(),
  );
  final dictation = modelsDictation();
  final theme = AppThemes.themeForStyle(
    AppThemeStyle.dark,
    fontFamily: AppFontFamily.cairo,
  );

  await tester.pumpWidget(
    RepaintBoundary(
      key: _captureKey,
      child: BlocProvider.value(
        value: dictation.cubit,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: Scaffold(
            body: ProvidersPage(
              device: device,
              pageClient: ProviderPageClient(commands),
              settingsClient: settings,
              providerSetupClient: setup,
            ),
          ),
        ),
      ),
    ),
  );
  await _pumpFixed(tester);

  Future<void> tapFinder(Finder finder, {bool reveal = false}) async {
    if (reveal) {
      await tester.ensureVisible(finder);
      await tester.pump();
    }
    await tester.tap(finder);
    await _pumpFixed(tester, frames: 8);
  }

  switch (surface) {
    case 'chat':
      await tapFinder(find.byKey(ModelsPageKeys.taskAction('chat')));
      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
    case 'transcription':
      await tapFinder(
        find.byKey(ModelsPageKeys.taskAction('transcription')),
      );
      dictation.transport.controller.add(_sttStatus());
      await _pumpFixed(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
    case 'search':
      await tapFinder(find.byKey(ModelsPageKeys.taskAction('search')));
      expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
    case 'serper-key':
      await tapFinder(find.byKey(ModelsPageKeys.taskAction('search')));
      await tapFinder(find.byKey(ModelsChangeKeys.serperAddKey));
      await tester.enterText(
        find.byKey(ModelsChangeKeys.serperKeyField),
        'sample-serper-key',
      );
      await _pumpFixed(tester, frames: 4);
      expect(find.byKey(ModelsChangeKeys.serperKeyField), findsOneWidget);
    case 'sanad':
      await tapFinder(
        find.byKey(ModelsPageKeys.providerAction('sanad')),
        reveal: true,
      );
      dictation.transport.controller.add(_sttStatus());
      await _pumpFixed(tester);
      expect(find.byKey(ModelsChangeKeys.sanadModelsPage), findsOneWidget);
  }

  await _capture(tester, fileName, outputDir);
}

void main() {
  final outputDir = Platform.environment['SANAD_SCREENSHOT_DIR'];
  const surfaces = ['chat', 'transcription', 'search', 'serper-key', 'sanad'];

  if (outputDir == null || outputDir.trim().isEmpty) {
    testWidgets('Change sheets screenshots need SANAD_SCREENSHOT_DIR', (
      tester,
    ) async {
      markTestSkipped('Set SANAD_SCREENSHOT_DIR to write the review screenshots.');
    });
    return;
  }

  for (final surface in surfaces) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('${surface} ${locale.languageCode} 402px screenshot', (tester) async {
        await _openSurface(
          tester,
          surface: surface,
          outputDir: outputDir,
          fileName: '$surface-${locale.languageCode}-402.png',
          locale: locale,
          size: const Size(402, 900),
        );
      }, timeout: const Timeout(Duration(seconds: 60)));
    }
    testWidgets('$surface Arabic desktop screenshot', (tester) async {
      await _openSurface(
        tester,
        surface: surface,
        outputDir: outputDir,
        fileName: '$surface-ar-desktop.png',
        locale: const Locale('ar'),
        size: const Size(1180, 800),
      );
    }, timeout: const Timeout(Duration(seconds: 60)));
  }
}
