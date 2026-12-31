import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/screens/add_mcp_server_screen.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/mcp_server_form_fields.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../../mocks/mock_socket_service.dart';

void main() {
  late FakeSanadSocketService socket;
  late FakeSanadSocketService cloudSocket;
  late DeviceConnectionCoordinator coordinator;
  late McpRuntimeClient client;
  late DeviceConfig device;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    cloudSocket = FakeSanadSocketService();
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: socket,
      currentDeviceId: 'device-1',
    );
    device = DeviceConfig(
      id: 'agent-1',
      name: 'Test device',
      hardwareId: 'device-1',
      isOnline: true,
    );
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
    );
  });

  tearDown(() {
    coordinator.dispose();
    cloudSocket.dispose();
    socket.dispose();
  });

  Future<void> pumpForm(
    WidgetTester tester, {
    McpServerConfig? initialConfig,
    Locale locale = const Locale('en'),
  }) async {
    await tester.pumpWidget(
      Provider<McpRuntimeClient>.value(
        value: client,
        child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: const [Locale('en'), Locale('ar')],
          home: AddMcpServerScreen(
            device: device,
            initialConfig: initialConfig,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('branches between remote and structured local command fields', (
    tester,
  ) async {
    await pumpForm(tester);

    expect(find.text('Server URL'), findsOneWidget);
    expect(find.text('Authentication'), findsOneWidget);
    expect(find.text('Command'), findsNothing);
    expect(find.text('Import'), findsOneWidget);

    await tester.tap(find.text('Local command'));
    await tester.pumpAndSettle();

    expect(find.text('Server URL'), findsNothing);
    expect(find.text('Command'), findsOneWidget);
    expect(find.text('Arguments'), findsOneWidget);
    expect(find.text('Add argument'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Environment variables'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Environment variables'), findsOneWidget);
    expect(find.text('Add variable'), findsOneWidget);
  });

  testWidgets(
    'the auth-type list and the form actions are keyed for the driver',
    (tester) async {
      await pumpForm(tester);

      expect(
        find.byKey(const Key('mcp_form_auth_type_dropdown')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('mcp_form_back_btn')), findsOneWidget);
      expect(find.byKey(const Key('mcp_form_cancel_btn')), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const Key('mcp_form_auth_type_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('mcp_form_auth_type_dropdown')));
      await tester.pumpAndSettle();
      for (final type in McpAuthType.values) {
        expect(
          find.byKey(Key('mcp_form_auth_type_${type.name}')),
          findsWidgets,
          reason: 'the ${type.name} row must be reachable by key, not coordinates',
        );
      }
    },
  );

  testWidgets('edit projects configured secrets without exposing values', (
    tester,
  ) async {
    await pumpForm(
      tester,
      initialConfig: McpServerConfig(
        name: 'secure',
        serverUrl: 'https://example.test/mcp',
        authType: McpAuthType.bearer,
        bearerConfigured: true,
      ),
    );

    expect(find.text('Edit custom server'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Bearer token configured'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Bearer token configured'), findsOneWidget);
    expect(find.text('Replace bearer token'), findsOneWidget);
    expect(find.textContaining('secret-value'), findsNothing);
    expect(find.text('Remove'), findsOneWidget);
  });

  testWidgets('a blocked save says in one line what is missing', (
    tester,
  ) async {
    await pumpForm(
      tester,
      initialConfig: McpServerConfig(
        name: 'oauth74',
        serverUrl: 'http://127.0.0.1:59080/mcp',
        authType: McpAuthType.oauth,
      ),
    );
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final hint = find.byKey(const Key('mcp_form_save_hint'));
    // Editing an address clears the inspection, so the form has to say why
    // Save changes will not do anything instead of only flashing a toast.
    expect(hint, findsOneWidget);
    expect(tester.widget<Text>(hint).data, l10n.mcpTestSuccessNote);

    await tester.tap(find.byKey(const Key('mcp_form_save_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(AddMcpServerScreen), findsOneWidget);
    expect(hint, findsOneWidget);
  });

  testWidgets('an address change drops the saved sign-in and starts a new one', (
    tester,
  ) async {
    final launches = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async {
            launches.add(call.arguments);
            return true;
          },
        );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/url_launcher'),
            null,
          ),
    );
    final commandClient = _RecordingCommandClient(coordinator);
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
      commandClient: commandClient,
    );
    await pumpForm(
      tester,
      initialConfig: McpServerConfig(
        name: 'oauth74b',
        serverUrl: 'http://127.0.0.1:59080/mcp',
        authType: McpAuthType.oauth,
        oauthConfigured: true,
        oauthClientId: 'old-client-74',
        oauthAuthUrl: 'http://127.0.0.1:59080/authorize',
        oauthTokenUrl: 'http://127.0.0.1:59080/token',
      ),
    );
    final testButton = find.byKey(const Key('mcp_form_test_btn'));
    Future<void> tapTest() async {
      await tester.scrollUntilVisible(
        testButton,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(testButton);
      await tester.pumpAndSettle();
    }

    // The saved sign-in still belongs to the unchanged address.
    await tapTest();
    expect(commandClient.commands, ['inspect_mcp_server']);

    // Editing the address makes it a different connector: Test Connection must
    // sign in for the new address instead of offering the old sign-in, and the
    // draft must carry neither the stored client id nor its endpoints.
    await tester.enterText(
      find.byKey(const Key('mcp_form_url_input')),
      'http://127.0.0.1:59082/mcp',
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      testButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Authorize & Test'), findsOneWidget);
    await tester.tap(testButton);
    await tester.pumpAndSettle();

    expect(
      commandClient.commands.last,
      'start_mcp_oauth',
      reason: 'the changed address needs its own sign-in, not an inspection',
    );
    final start = commandClient.payloads.last;
    final config = Map<String, dynamic>.from(start['config'] as Map);
    expect(config['url'], 'http://127.0.0.1:59082/mcp');
    expect(
      config['oauth'],
      isNull,
      reason: 'no client id or endpoint of the old address reaches the new one',
    );
    expect(launches, hasLength(1));
  });

  testWidgets('the connector recipe can save a description-only OAuth edit', (
    tester,
  ) async {
    final commands = _RecordingCommandClient(coordinator);
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
      commandClient: commands,
    );
    await pumpForm(
      tester,
      initialConfig: McpServerConfig(
        name: 'signed-in',
        serverUrl: 'https://example.test/mcp',
        authType: McpAuthType.oauth,
        oauthConfigured: true,
      ),
    );
    final recipe = jsonDecode(
      File('test/interactive/recipes/connector-add-sign-in-edit.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    final editSteps = (recipe['steps'] as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .skipWhile((step) => step['key'] != 'connectors_detail_edit_{{connector_id}}')
        .skip(1)
        .takeWhile((step) => step['key'] != 'connectors_detail_close');
    const description = 'Edited in the recorded recipe';
    for (final step in editSteps) {
      final target = find.byKey(Key(step['key'] as String));
      switch (step['action']) {
        case 'enter_text':
          await tester.enterText(target, description);
        case 'scroll':
          await tester.scrollUntilVisible(
            find.byKey(Key(step['until_visible'] as String)),
            200,
            scrollable: find
                .descendant(of: target, matching: find.byType(Scrollable))
                .first,
          );
        case 'tap':
          expect(target, findsOneWidget, reason: 'the driver needs a mounted target');
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
        case 'wait_for':
          expect(step['absent'], isTrue);
          expect(target, findsNothing, reason: 'the recipe must reach Save');
        default:
          fail('Unsupported edit-form recipe step: ${step['action']}');
      }
      await tester.pumpAndSettle();
    }
    expect(commands.savedName, 'signed-in');
    expect(commands.payloads.last['config']['description'], description);
  });

  testWidgets('a tested connector saves from the add form', (tester) async {
    final commandClient = _RecordingCommandClient(coordinator);
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
      commandClient: commandClient,
    );
    await pumpForm(tester);

    await tester.enterText(
      find.byKey(const Key('mcp_form_name_input')),
      'plain74',
    );
    await tester.enterText(
      find.byKey(const Key('mcp_form_url_input')),
      'http://127.0.0.1:59083/mcp',
    );
    await tester.pump();

    final testButton = find.byKey(const Key('mcp_form_test_btn'));
    await tester.scrollUntilVisible(
      testButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(testButton);
    await tester.pumpAndSettle();

    final risk = find.byKey(const Key('mcp_form_accept_risks_checkbox'));
    await tester.scrollUntilVisible(
      risk,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(risk);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('mcp_form_save_btn')));
    await tester.pumpAndSettle();

    expect(commandClient.savedName, 'plain74');
    expect(commandClient.savedUrl, 'http://127.0.0.1:59083/mcp');
    expect(find.byType(AddMcpServerScreen), findsNothing);
  });

  testWidgets('import is secondary and requires preview before draft use', (
    tester,
  ) async {
    await pumpForm(tester);

    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();

    expect(find.text('Import configuration'), findsOneWidget);
    expect(find.text('Preview'), findsOneWidget);
    final useDraft = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Use draft'),
    );
    expect(useDraft.onPressed, isNull);
  });

  testWidgets('an older Agent answer with a non-web address is not launched', (
    tester,
  ) async {
    final launches = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async {
            launches.add(call.arguments);
            return true;
          },
        );
    final errors = <String>[];
    ToastUtils.debugOnShowError = errors.add;
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/url_launcher'),
            null,
          );
      ToastUtils.debugOnShowError = null;
    });
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
      commandClient: _OAuthAnswerCommandClient(coordinator),
    );
    await pumpForm(
      tester,
      initialConfig: McpServerConfig(
        name: 'legacy',
        serverUrl: 'https://example.test/mcp',
        authType: McpAuthType.oauth,
      ),
    );

    final testButton = find.byKey(const Key('mcp_form_test_btn'));
    await tester.scrollUntilVisible(
      testButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(testButton);
    await tester.pumpAndSettle();

    expect(launches, isEmpty);
    expect(errors, isNotEmpty);
  });

  testWidgets('a refused OAuth start is shown where a failed test is shown, '
      'in both languages', (tester) async {
    final commandClient = _OAuthRefusedCommandClient(coordinator);
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
      commandClient: commandClient,
    );
    final errors = <String>[];
    ToastUtils.debugOnShowError = errors.add;
    addTearDown(() => ToastUtils.debugOnShowError = null);
    final config = McpServerConfig(
      name: 'oauth74',
      serverUrl: 'http://127.0.0.1:59076/mcp',
      authType: McpAuthType.oauth,
    );

    for (final locale in const [Locale('en'), Locale('ar')]) {
      await pumpForm(tester, initialConfig: config, locale: locale);
      final l10n = await AppLocalizations.delegate.load(locale);
      final testButton = find.byKey(const Key('mcp_form_test_btn'));
      await tester.scrollUntilVisible(
        testButton,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(testButton);
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.connectorsErrorAuthorizationUnavailable),
        findsOneWidget,
        reason: 'the refusal must render in the inspection area for $locale',
      );
      expect(find.textContaining('no-such-host-74.invalid'), findsNothing);
      expect(find.textContaining('fake-token-74'), findsNothing);
      expect(find.textContaining('Failed to run MCP command'), findsNothing);
      expect(errors, isEmpty);

      final retry = Completer<void>();
      commandClient.beforeRefusal = retry.future;
      await tester.tap(testButton);
      await tester.pump();
      expect(
        find.text(l10n.connectorsErrorAuthorizationUnavailable),
        findsNothing,
      );
      retry.complete();
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.connectorsErrorAuthorizationUnavailable),
        findsOneWidget,
      );
      commandClient.beforeRefusal = null;
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a timed-out inspection shows one localized line with retry in '
      'both languages, never raw exception or enum values', (tester) async {
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
      commandClient: _TimeoutCommandClient(coordinator),
    );
    final errors = <String>[];
    ToastUtils.debugOnShowError = errors.add;
    addTearDown(() => ToastUtils.debugOnShowError = null);
    final config = McpServerConfig(
      name: 'slow74',
      serverUrl: 'http://127.0.0.1:59085/mcp',
      authType: McpAuthType.none,
    );

    for (final locale in const [Locale('en'), Locale('ar')]) {
      final l10n = await AppLocalizations.delegate.load(locale);
      await pumpForm(tester, initialConfig: config, locale: locale);
      final testButton = find.byKey(const Key('mcp_form_test_btn'));
      await tester.scrollUntilVisible(
        testButton,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(testButton);
      await tester.pumpAndSettle();

      expect(find.text(l10n.mcpServerTimedOut), findsOneWidget);
      expect(
        find.text(
          l10n.mcpInspectionAuthentication(l10n.mcpAuthStateNotRequired),
        ),
        findsOneWidget,
      );
      expect(
        find.text(l10n.mcpInspectionTransport(l10n.mcpUnknown)),
        findsOneWidget,
      );
      expect(find.textContaining('Bad state:'), findsNothing);
      expect(find.textContaining('Timed out waiting for'), findsNothing);
      expect(find.textContaining('inspect_mcp_server'), findsNothing);
      expect(find.textContaining('not_required'), findsNothing);
      if (locale.languageCode == 'ar') {
        expect(find.textContaining('Auto-detect'), findsNothing);
        expect(find.text(l10n.mcpAutoDetect), findsOneWidget);
        expect(find.text(l10n.mcpAuthTypeNone), findsOneWidget);
      }
      expect(errors, isEmpty);
      expect(tester.widget<FilledButton>(testButton).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets(
    'changing the program empties stored secret fields and Test asks for '
    'the value in both languages',
    (tester) async {
      client = McpRuntimeClient(
        connectionCoordinator: coordinator,
        defaultDevice: () => device,
        commandClient: _SecretRequiredCommandClient(coordinator),
      );
      final config = McpServerConfig(
        name: 'progcli',
        transport: McpTransportType.stdio,
        command: 'myserver',
        args: const ['serve', '--api-key', '<secret>'],
        secretEnvConfigured: const {'API_TOKEN'},
      );
      List<String> fieldTexts() => tester
          .widgetList<TextFormField>(find.byType(TextFormField))
          .map((field) => field.controller?.text ?? '')
          .toList();

      for (final locale in const [Locale('en'), Locale('ar')]) {
        final l10n = await AppLocalizations.delegate.load(locale);
        await pumpForm(tester, initialConfig: config, locale: locale);
        await tester.scrollUntilVisible(
          find.text(l10n.mcpEnvVariables),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.mcpConfiguredEnterReplacement), findsOneWidget);
        expect(fieldTexts(), contains('<secret>'));

        await tester.enterText(
          find.byKey(const Key('mcp_form_command_input')),
          'otherserver',
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text(l10n.mcpEnvVariables),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(
          find.text(l10n.mcpConfiguredEnterReplacement),
          findsNothing,
          reason: 'the env secret no longer reads as configured for $locale',
        );
        expect(find.text(l10n.mcpValueLabel), findsWidgets);
        expect(fieldTexts(), isNot(contains('<secret>')));
        expect(fieldTexts(), contains('API_TOKEN'));

        final testButton = find.byKey(const Key('mcp_form_test_btn'));
        await tester.scrollUntilVisible(
          testButton,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(testButton);
        await tester.pumpAndSettle();
        expect(find.text(l10n.mcpSecretArgumentRequired), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  List<String> fieldTextsOf(WidgetTester tester) => tester
      .widgetList<TextFormField>(find.byType(TextFormField))
      .map((field) => field.controller?.text ?? '')
      .toList();

  testWidgets('deleting a cleared stored env row sends its removal', (
    tester,
  ) async {
    final commands = _RecordingCommandClient(coordinator);
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
      commandClient: commands,
    );
    await pumpForm(
      tester,
      initialConfig: McpServerConfig(
        name: 'progcli',
        transport: McpTransportType.stdio,
        command: 'myserver',
        secretEnvConfigured: const {'API_TOKEN'},
      ),
    );
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.enterText(
      find.byKey(const Key('mcp_form_command_input')),
      'otherserver',
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text(l10n.mcpEnvVariables),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(fieldTextsOf(tester), contains('API_TOKEN'));
    await tester.tap(find.byTooltip(l10n.mcpRemoveRow));
    await tester.pumpAndSettle();

    final testButton = find.byKey(const Key('mcp_form_test_btn'));
    await tester.scrollUntilVisible(
      testButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(testButton);
    await tester.pumpAndSettle();
    final secrets = Map<String, dynamic>.from(
      commands.payloads.last['secrets'] as Map,
    );
    expect(secrets['remove_secret_env'], contains('API_TOKEN'));
  });

  testWidgets('a cleared argument secret keeps its empty slot in the draft', (
    tester,
  ) async {
    final commands = _RecordingCommandClient(coordinator);
    client = McpRuntimeClient(
      connectionCoordinator: coordinator,
      defaultDevice: () => device,
      commandClient: commands,
    );
    await pumpForm(
      tester,
      initialConfig: McpServerConfig(
        name: 'progcli',
        transport: McpTransportType.stdio,
        command: 'myserver',
        args: const ['serve', '--api-key', '<secret>', '--verbose'],
      ),
    );
    await tester.enterText(
      find.byKey(const Key('mcp_form_command_input')),
      'otherserver',
    );
    await tester.pumpAndSettle();
    final testButton = find.byKey(const Key('mcp_form_test_btn'));
    await tester.scrollUntilVisible(
      testButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(testButton);
    await tester.pumpAndSettle();
    await tester.tap(testButton);
    await tester.pumpAndSettle();
    final config = Map<String, dynamic>.from(
      commands.payloads.last['config'] as Map,
    );
    expect(config['args'], ['serve', '--api-key', '', '--verbose']);
  });

  testWidgets(
    'a launcher argument change clears stored secrets and putting the '
    'command back restores them',
    (tester) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await pumpForm(
        tester,
        initialConfig: McpServerConfig(
          name: 'launchcli',
          transport: McpTransportType.stdio,
          command: 'npx',
          args: const ['pkg@1', '--api-key', '<secret>'],
          secretEnvConfigured: const {'API_TOKEN'},
        ),
      );
      Finder fieldWith(String text) => find.byWidgetPredicate(
        (widget) =>
            widget is TextFormField && widget.controller?.text == text,
      );
      await tester.scrollUntilVisible(
        find.text(l10n.mcpEnvVariables),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.mcpConfiguredEnterReplacement), findsOneWidget);
      expect(fieldTextsOf(tester), contains('<secret>'));

      await tester.enterText(fieldWith('pkg@1'), 'pkg@2');
      await tester.pumpAndSettle();
      expect(find.text(l10n.mcpConfiguredEnterReplacement), findsNothing);
      expect(fieldTextsOf(tester), isNot(contains('<secret>')));

      await tester.enterText(fieldWith('pkg@2'), 'pkg@1');
      await tester.pumpAndSettle();
      expect(find.text(l10n.mcpConfiguredEnterReplacement), findsOneWidget);
      expect(fieldTextsOf(tester), contains('<secret>'));

      final command = find.byKey(const Key('mcp_form_command_input'));
      await tester.enterText(command, 'uvx');
      await tester.pumpAndSettle();
      expect(find.text(l10n.mcpConfiguredEnterReplacement), findsNothing);
      await tester.enterText(command, 'npx');
      await tester.pumpAndSettle();
      expect(find.text(l10n.mcpConfiguredEnterReplacement), findsOneWidget);
      expect(fieldTextsOf(tester), contains('<secret>'));
    },
  );

  testWidgets(
    'switching the server type there and back keeps remote header '
    'secrets configured',
    (tester) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await pumpForm(
        tester,
        initialConfig: McpServerConfig(
          name: 'remotehdr',
          serverUrl: 'https://example.test/mcp',
          authType: McpAuthType.customHeaders,
          secretHeadersConfigured: const {'X-Key'},
        ),
      );
      await tester.tap(find.text(l10n.mcpLocalCommand));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('mcp_form_command_input')),
        'myserver',
      );
      await tester.pumpAndSettle();
      final segment = find.byKey(const Key('mcp_form_segment_btn'));
      await tester.ensureVisible(segment);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: segment, matching: find.text(l10n.mcpRemoteServer)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text(l10n.mcpConfiguredEnterReplacement),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.mcpConfiguredEnterReplacement), findsOneWidget);
      expect(fieldTextsOf(tester), contains('X-Key'));
    },
  );

  testWidgets(
    'removing or pasting launcher arguments refreshes the stored-secret '
    'marks at once',
    (tester) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      McpServerConfig launchConfig() => McpServerConfig(
        name: 'launchcli',
        transport: McpTransportType.stdio,
        command: 'npx',
        args: const ['pkg@1', '--api-key', '<secret>'],
        secretEnvConfigured: const {'API_TOKEN'},
      );

      await pumpForm(tester, initialConfig: launchConfig());
      await tester.scrollUntilVisible(
        find.text(l10n.mcpEnvVariables),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.mcpConfiguredEnterReplacement), findsOneWidget);
      final removeFirst = find.byTooltip(l10n.mcpRemoveArgument).first;
      await tester.scrollUntilVisible(
        removeFirst,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(removeFirst);
      await tester.pumpAndSettle();
      await tester.tap(removeFirst);
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.mcpConfiguredEnterReplacement),
        findsNothing,
        reason: 'removing a launcher argument is a program change',
      );
      expect(fieldTextsOf(tester), isNot(contains('<secret>')));
      await tester.pumpWidget(const SizedBox());

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return {'text': 'pkg@2 --api-key <secret>'};
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await pumpForm(tester, initialConfig: launchConfig());
      await tester.scrollUntilVisible(
        find.text(l10n.mcpEnvVariables),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.mcpConfiguredEnterReplacement), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text(l10n.mcpPaste),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text(l10n.mcpPaste));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.mcpPaste));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.mcpConfiguredEnterReplacement),
        findsNothing,
        reason: 'pasting launcher arguments is a program change',
      );
      expect(fieldTextsOf(tester), isNot(contains('<secret>')));
    },
  );

  testWidgets(
    'switching a local connector to remote tests without the hidden '
    'local secret',
    (tester) async {
      final commands = _RecordingCommandClient(coordinator);
      client = McpRuntimeClient(
        connectionCoordinator: coordinator,
        defaultDevice: () => device,
        commandClient: commands,
      );
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await pumpForm(
        tester,
        initialConfig: McpServerConfig(
          name: 'switchcli',
          transport: McpTransportType.stdio,
          command: 'myserver',
          args: const ['serve', '--api-key', '<secret>'],
          secretEnvConfigured: const {'API_TOKEN'},
        ),
      );
      final segment = find.byKey(const Key('mcp_form_segment_btn'));
      await tester.ensureVisible(segment);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: segment, matching: find.text(l10n.mcpRemoteServer)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('mcp_form_url_input')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('mcp_form_url_input')),
        'https://example.test/mcp',
      );
      await tester.pumpAndSettle();
      final testButton = find.byKey(const Key('mcp_form_test_btn'));
      await tester.scrollUntilVisible(
        testButton,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(testButton);
      await tester.pumpAndSettle();
      await tester.tap(testButton);
      await tester.pumpAndSettle();
      expect(commands.commands, contains('inspect_mcp_server'));
      final config = Map<String, dynamic>.from(
        commands.payloads.last['config'] as Map,
      );
      expect(config['url'], 'https://example.test/mcp');
      expect(config['env'], isNull);
      expect(find.text(l10n.mcpSecretArgumentRequired), findsNothing);
    },
  );

  testWidgets(
    'argument rows and required fields show ARB copy in both languages',
    (tester) async {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      final l10n = await AppLocalizations.delegate.load(locale);
      await pumpForm(tester, locale: locale);

      await tester.tap(find.byKey(const Key('mcp_form_save_btn')));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.mcpFieldRequired(l10n.mcpServerName)),
        findsOneWidget,
        reason: 'an empty required field names itself in $locale',
      );

      await tester.tap(find.text(l10n.mcpLocalCommand));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.mcpArgumentNumber(1)),
        findsOneWidget,
        reason: 'the first argument row is labelled from the ARB files for $locale',
      );
        expect(
          find.text('Argument 1'),
          locale.languageCode == 'en' ? findsOneWidget : findsNothing,
        );

      await tester.pumpWidget(const SizedBox());
    }
    },
  );

  testWidgets('machine-text fields stay LTR in Arabic; name/description automatic', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final name = TextEditingController();
    final description = TextEditingController();
    final url = TextEditingController();
    final command = TextEditingController(text: '/tmp/tools/server.py');
    final bearer = TextEditingController();
    final oauthId = TextEditingController();
    final oauthSecret = TextEditingController();
    final args = [TextEditingController(text: '--port')];
    final env = [McpKeyValueRowState(key: 'API_TOKEN', value: 'x')];
    final headers = [McpKeyValueRowState(key: 'X-Key', value: 'y')];
    addTearDown(() {
      for (final c in [
        name, description, url, command, bearer, oauthId, oauthSecret,
        ...args,
      ]) {
        c.dispose();
      }
      for (final r in [...env, ...headers]) {
        r.dispose();
      }
    });

    Future<void> pumpFields(
      McpServerFormType type, {
      McpAuthType auth = McpAuthType.none,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: Scaffold(
            body: SingleChildScrollView(
              child: McpServerFormFields(
                name: name,
                description: description,
                url: url,
                command: command,
                bearer: bearer,
                oauthClientId: oauthId,
                oauthClientSecret: oauthSecret,
                args: args,
                env: env,
                headers: headers,
                serverType: type,
                authType: auth,
                transport: McpTransportType.auto,
                isEditing: false,
                bearerConfigured: false,
                oauthConfigured: false,
                removeBearer: false,
                obscureBearer: false,
                obscureOAuthSecret: false,
                onServerTypeChanged: (_) {},
                onTransportChanged: (_) {},
                onAuthTypeChanged: (_) {},
                onRemoveBearer: () {},
                onToggleObscureBearer: () {},
                onToggleObscureOAuthSecret: () {},
                onPasteArguments: () {},
                onAddArgument: () {},
                onRemoveArgument: (_) {},
                onAddEnvRow: () {},
                onAddHeaderRow: () {},
                onRowSecretToggled: (_) {},
                onRowRemoved: (_) {},
                onFieldChanged: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    List<TextDirection?> fieldDirections() => tester
        .widgetList<TextFormField>(find.byType(TextFormField))
        .map(
          (f) => tester
              .widget<EditableText>(
                find
                    .descendant(
                      of: find.byWidget(f),
                      matching: find.byType(EditableText),
                    )
                    .first,
              )
              .textDirection,
        )
        .toList();

    // Remote: name, description, URL, header key, header value.
    await pumpFields(
      McpServerFormType.remote,
      auth: McpAuthType.customHeaders,
    );
    var dirs = fieldDirections();
    expect(dirs[0], isNull, reason: 'name keeps automatic direction');
    expect(dirs[1], isNull, reason: 'description keeps automatic direction');
    expect(
      dirs.sublist(2),
      everyElement(TextDirection.ltr),
      reason: 'URL/header fields are LTR: $dirs',
    );

    // Local: name, description, command, argument, env key, env value.
    await pumpFields(McpServerFormType.stdio);
    dirs = fieldDirections();
    expect(dirs[0], isNull, reason: 'name keeps automatic direction');
    expect(dirs[1], isNull, reason: 'description keeps automatic direction');
    expect(
      dirs.sublist(2),
      everyElement(TextDirection.ltr),
      reason: 'command/argument/env fields are LTR: $dirs',
    );
  });
}

/// Answers a successful test and records the save the form sends.
class _RecordingCommandClient extends DeviceCommandClient {
  _RecordingCommandClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  String? savedName;
  String? savedUrl;
  final commands = <String>[];
  final payloads = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async {
    commands.add(command);
    payloads.add(payload);
    if (command == 'inspect_mcp_server') {
      return {
        'name': payload['server_name'] ?? '',
        'success': true,
        'tools': const [],
        'transport': 'streamableHttp',
        'auth_state': 'not_required',
        'scope': 'global',
      };
    }
    if (command == 'start_mcp_oauth') {
      return {
        'flow_id': 'flow-1',
        'status': 'cancelled',
        'authorization_url': 'https://auth.example/authorize',
      };
    }
    final config = Map<String, dynamic>.from(payload['config'] as Map);
    savedName = config['name']?.toString();
    savedUrl = config['url']?.toString();
    return {'global': const {}, 'workspace': const {}, 'effective': const {}};
  }
}

/// Refuses the OAuth start the way the daemon does when discovery is refused.
class _OAuthRefusedCommandClient extends DeviceCommandClient {
  _OAuthRefusedCommandClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  Future<void>? beforeRefusal;

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async {
    await beforeRefusal;
    throw DeviceCommandException(
      'Failed to run MCP command: The OAuth metadata endpoint at '
      'http://no-such-host-74.invalid:59079 must use HTTPS. fake-token-74',
    );
  }
}

/// Answers the OAuth start with an address the platform handler must refuse.
class _OAuthAnswerCommandClient extends DeviceCommandClient {
  _OAuthAnswerCommandClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async => {
    'flow_id': 'flow-1',
    'status': 'error',
    'error': 'provider refused',
    'authorization_url': 'javascript:alert(1)',
  };
}

/// Refuses an inspection the way the daemon does when a changed program
/// has no secret value for a stored field.
class _SecretRequiredCommandClient extends DeviceCommandClient {
  _SecretRequiredCommandClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async {
    throw DeviceCommandException(
      'A secret value for API_TOKEN is required; enter it again.',
      code: 'secret_argument_required',
      command: command,
    );
  }
}

/// Simulates a command timeout matching [DeviceCommandClient].
class _TimeoutCommandClient extends DeviceCommandClient {
  _TimeoutCommandClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async {
    throw DeviceCommandException(
      'Timed out waiting for $command on ${device.name}.',
      code: 'timeout',
      command: command,
    );
  }
}
