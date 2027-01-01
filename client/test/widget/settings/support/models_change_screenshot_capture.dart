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

import 'models_page_fixtures.dart';

const _captureKey = Key('models_change_screenshot_capture');

/// Evidence capture for the Change sheets, folded into
/// `models_change_sheets_test.dart` behind `SANAD_SCREENSHOT_DIR` so the
/// picture making rides on the widget suite that already covers these
/// states instead of a file that only ever skips. Fixed pumps only, real
/// Cairo and Material Symbols fonts, never `pumpAndSettle`.
Future<void> captureModelsChangeSurface(
  WidgetTester tester, {
  required String surface,
  required String outputDir,
  required String fileName,
  required Locale locale,
  required Size size,
}) async {
  await tester.runAsync(_loadFonts);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final device = DeviceConfig(
    id: 'dev-1',
    name: locale.languageCode == 'ar' ? '\u0645\u0627\u0643 \u0627\u0644\u0645\u0643\u062a\u0628' : 'Mac Desk',
    hardwareId: 'hw-1',
    isOnline: true,
  );
  final commands = FakeModelsCommands(
    response: modelsPayload(page: pageJson(chatModel: _currentChatModel, imageTask: surface.startsWith('image') ? _captureImageTask() : null)),
  );
  final settings = FakeModelsSettings();
  final setup = FakeProviderSetup(
    instances: instanceJsons(),
    templates: providerTemplates(),
    snapshot: _captureSnapshot(),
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
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.option('go', _currentChatModel)),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
    case 'transcription':
      await tapFinder(find.byKey(ModelsPageKeys.taskAction('transcription')));
      dictation.transport.controller.add(_captureSttStatus());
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
    case 'image':
      await tapFinder(
        find.byKey(ModelsPageKeys.taskAction('image_generation')),
        reveal: true,
      );
      expect(
        find.byKey(ModelsChangeKeys.sheet('image_generation')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.imageOption('codex-1')),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
    case 'image-row':
      await tester.ensureVisible(
        find.byKey(ModelsPageKeys.taskRow('image_generation')),
      );
      await _pumpFixed(tester);
      expect(
        find.byKey(ModelsPageKeys.taskAction('image_generation')),
        findsOneWidget,
      );
    case 'sanad':
      await tapFinder(
        find.byKey(ModelsPageKeys.providerAction('sanad')),
        reveal: true,
      );
      dictation.transport.controller.add(_captureSttStatus());
      await _pumpFixed(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
  }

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

Future<void> _loadFonts() async {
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

const _currentChatModel = 'deepseek-v4.1-flash';

Map<String, dynamic> _captureImageTask() => {
  'ability': 'image_generation',
  'state': 'chosen',
  'executable': true,
  'provider_instance_id': 'codex-1',
  'provider_name': 'ChatGPT',
  'place': 'cloud',
  'model': 'gpt-image-2',
  'candidates': [
    {
      'provider_instance_id': 'codex-1',
      'provider_name': 'ChatGPT',
      'template_id': 'openai-codex',
      'place': 'cloud',
      'model': 'gpt-image-2',
      'ready': true,
      'selected': true,
    },
    {
      'provider_instance_id': 'openai-1',
      'provider_name': 'OpenAI',
      'template_id': 'openai',
      'place': 'cloud',
      'model': 'gpt-image-2.6-flare',
      'ready': true,
      'selected': false,
    },
  ],
};

ModelCacheSnapshotDto _captureSnapshot() => ModelCacheSnapshotDto.fromJson(
  const {
    'instances': [
      {
        'id': 'go',
        'display_name': 'OpenCode Go',
        'status': 'ready',
        'is_default': true,
        'cache_status': 'fetched',
        'models': [
          {'id': _currentChatModel},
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
  },
);

Map<String, dynamic> _captureSttStatus() => {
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
