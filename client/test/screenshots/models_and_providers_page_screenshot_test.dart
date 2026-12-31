import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// One test per picture: renders the real Models and Providers page with the
/// bundled Cairo family, takes fixed pumps only, and writes the PNG into
/// `SANAD_SCREENSHOT_DIR` when the reviewer supplies it.
const _captureKey = Key('models_page_screenshot_capture');

class _Commands extends Fake implements DeviceCommandClient {
  _Commands(this.response);

  final Map<String, dynamic> response;

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async => response;
}

class _Settings extends Fake implements DeviceSettingsClient {
  @override
  Future<DeviceSettingsSnapshot> load(DeviceConfig device) async => const DeviceSettingsSnapshot(
    cloudConnection: ManagedToggleSetting(
      enabled: true,
      managedExternally: false,
    ),
    computerUse: ManagedToggleSetting(
      enabled: false,
      managedExternally: false,
    ),
    computerUsePermissionsGranted: true,
    webSearchProvider: 'ddg',
    serperConfigured: false,
    webSearchProviderManagedExternally: false,
    serperKeyManagedExternally: false,
    providerAutoFailover: ManagedToggleSetting(
      enabled: true,
      managedExternally: false,
    ),
  );
}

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
}

Map<String, dynamic> _pagePayload({
  required String chatModel,
  required String whisperModel,
}) => {
  'instances': const [],
  'page': {
    'chat_off': false,
    'tasks': [
      {
        'ability': 'chat',
        'state': 'chosen',
        'executable': true,
        'provider_instance_id': 'go',
        'provider_name': 'OpenCode Go',
        'place': 'cloud',
        'model': chatModel,
      },
      {
        'ability': 'transcription',
        'state': 'chosen',
        'executable': true,
        'provider_kind': 'sanad',
        'place': 'inside_sanad',
        'model_id': 'whisper-ar',
        'model_name': whisperModel,
      },
      const {
        'ability': 'read_aloud',
        'state': 'not_ready',
        'executable': false,
      },
      {
        'ability': 'search',
        'state': 'chosen',
        'executable': true,
        'provider_kind': 'search',
        'provider_name': 'DuckDuckGo',
        'search_provider': 'ddg',
        'has_key': false,
        'place': 'cloud',
      },
      const {
        'ability': 'image_generation',
        'state': 'not_ready',
        'executable': false,
      },
      const {
        'ability': 'realtime',
        'state': 'not_ready',
        'executable': false,
      },
    ],
    'providers': [
      {
        'id': 'sanad',
        'kind': 'built_in',
        'name': 'Sanad',
        'place': 'inside_sanad',
        'state': 'ready',
        'installed_models': 2,
        'abilities': [
          {
            'ability': 'transcription',
            'enabled': true,
            'executable': true,
          },
        ],
      },
      {
        'id': 'ollama',
        'kind': 'instance',
        'name': 'Ollama',
        'template_id': 'ollama',
        'place': 'local',
        'state': 'ready',
        'abilities': [
          {'ability': 'chat', 'enabled': true, 'executable': true},
        ],
      },
      {
        'id': 'go',
        'kind': 'instance',
        'name': 'OpenCode Go',
        'template_id': 'opencode-go',
        'place': 'cloud',
        'state': 'ready',
        'chat_enabled': true,
        'abilities': [
          {'ability': 'chat', 'enabled': true, 'executable': true},
          {'ability': 'decisions', 'enabled': true, 'executable': false},
        ],
      },
      {
        'id': 'openai',
        'kind': 'instance',
        'name': 'OpenAI',
        'template_id': 'openai',
        'place': 'cloud',
        'state': 'ready',
        'abilities': [
          {'ability': 'chat', 'enabled': true, 'executable': true},
          {'ability': 'transcription', 'enabled': true, 'executable': true},
          {'ability': 'read_aloud', 'enabled': true, 'executable': true},
          {'ability': 'image_generation', 'enabled': true, 'executable': true},
        ],
      },
    ],
    'search': {'provider': 'ddg', 'provider_name': 'DuckDuckGo', 'has_key': false},
  },
};

Future<void> _renderAndCapture(
  WidgetTester tester, {
  required Locale locale,
  required String deviceName,
  required String chatModel,
  required String whisperModel,
  required String fileName,
  Size size = const Size(1840, 1480),
  EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 50, vertical: 45),
}) async {
  final outputDir = Platform.environment['SANAD_SCREENSHOT_DIR'];
  if (outputDir == null || outputDir.trim().isEmpty) {
    markTestSkipped('Set SANAD_SCREENSHOT_DIR to write the review screenshots.');
    return;
  }
  await tester.runAsync(_loadCairo);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final device = DeviceConfig(
    id: 'dev-1',
    name: deviceName,
    hardwareId: 'hw-1',
    isOnline: true,
  );
  final theme = AppThemes.themeForStyle(
    AppThemeStyle.dark,
    fontFamily: AppFontFamily.cairo,
  );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en'), Locale('ar')],
      home: Scaffold(
        body: SizedBox(
          width: size.width,
          height: size.height,
          child: RepaintBoundary(
            key: _captureKey,
            child: ColoredBox(
              color: theme.scaffoldBackgroundColor,
              child: Padding(
                padding: padding,
                child: ProvidersPage(
                  device: device,
                  pageClient: ProviderPageClient(
                    _Commands(
                      _pagePayload(
                        chatModel: chatModel,
                        whisperModel: whisperModel,
                      ),
                    ),
                  ),
                  settingsClient: _Settings(),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  // Fixed pumps only: the page resolves its two reads without timers.
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));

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

void main() {
  testWidgets('English Models and Providers page screenshot', (tester) async {
    await _renderAndCapture(
      tester,
      locale: const Locale('en'),
      deviceName: 'Mac Desk',
      chatModel: 'Chat Model A',
      whisperModel: 'Whisper Arabic',
      fileName: 'models-and-providers-en.png',
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic Models and Providers page screenshot', (tester) async {
    await _renderAndCapture(
      tester,
      locale: const Locale('ar'),
      deviceName: '\u0645\u0627\u0643 \u0627\u0644\u0645\u0643\u062A\u0628',
      chatModel: '\u0646\u0645\u0648\u0630\u062C \u0627\u0644\u0645\u062D\u0627\u062F\u062B\u0629 \u0623',
      whisperModel: 'Whisper \u0639\u0631\u0628\u064A',
      fileName: 'models-and-providers-ar.png',
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('English 390px phone Models and Providers page screenshot', (
    tester,
  ) async {
    await _renderAndCapture(
      tester,
      locale: const Locale('en'),
      deviceName: 'Mac Desk',
      chatModel: 'Chat Model A',
      whisperModel: 'Whisper Arabic',
      fileName: 'models-and-providers-390-en.png',
      size: const Size(390, 2000),
      padding: EdgeInsets.zero,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic 390px phone Models and Providers page screenshot', (
    tester,
  ) async {
    await _renderAndCapture(
      tester,
      locale: const Locale('ar'),
      deviceName: '\u0645\u0627\u0643 \u0627\u0644\u0645\u0643\u062A\u0628',
      chatModel: '\u0646\u0645\u0648\u0630\u062C \u0627\u0644\u0645\u062D\u0627\u062F\u062B\u0629 \u0623',
      whisperModel: 'Whisper \u0639\u0631\u0628\u064A',
      fileName: 'models-and-providers-390-ar.png',
      size: const Size(390, 2000),
      padding: EdgeInsets.zero,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));
}
