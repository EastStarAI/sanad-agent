/// The permission picker must never decide "nothing changed" from its own copy.
///
/// The Client's copy of a session's mode can be stale (a session event may
/// describe an older authority than the Agent enforces), so selecting a mode
/// always sends the command. The Agent applies it idempotently and answers with
/// the durable mode, which is what makes a stale "Full access" chip repairable
/// instead of a silent no-op.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_color_contrast.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart'
    show WorkspacePolicyChangeFailure;
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_permission_mode_chip.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceConnectionCoordinator resolver;
  late DeviceCapabilitiesStore capabilities;
  late FakeConversationRepository conversationRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;
  late _RecordingInputCubit inputCubit;
  late DeviceConfig agent;

  setUp(() async {
    await getIt.reset();
    socket = FakeSanadSocketService();
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = FakeConversationRepository();
    agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    inputCubit = _RecordingInputCubit(messagesCubit: messagesCubit);
    sessionCubit.markSessionSelectedSync(
      Session(
        id: 'run-session',
        title: 'Run session',
        deviceId: agent.id,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        workspaceId: 'exec_root:/work/root',
        workspacePath: '/work/root',
        workspaceName: 'root',
        metadata: const {
          'execution_root': '/work/root',
          'allow_all_tools': true,
          'permission_mode': 'full_access',
        },
      ),
    );
  });

  tearDown(() async {
    await inputCubit.close();
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    socket.dispose();
  });

  Future<void> pumpChip(
    WidgetTester tester,
    WorkspacePermissionMode mode, {
    String? workspacePath = '/work/root',
    String? deviceId = 'agent-1',
    String? sessionId = 'run-session',
    String? workspaceId = 'exec_root:/work/root',
    bool iconOnly = false,
    bool isLoading = false,
    Locale locale = const Locale('en'),
    ThemeData? theme,
    Future<bool> Function()? onConfirmFullAccess,
  }) async {
    await tester.pumpWidget(
      BlocProvider<ConversationInputCubit>.value(
        value: inputCubit,
        child: MaterialApp(
          theme: theme,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            body: ComposerPermissionModeChip(
              permissionMode: mode,
              isLoadingPermissionMode: isLoading,
              dimTextColor: Colors.black54,
              chipBgColor: Colors.grey.shade200,
              borderColor: Colors.grey,
              workspacePath: workspacePath,
              deviceId: deviceId,
              sessionId: sessionId,
              workspaceId: workspaceId,
              iconOnly: iconOnly,
              onConfirmFullAccess: onConfirmFullAccess ?? () async => true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('selecting the mode the chip already shows still sends it', (
    tester,
  ) async {
    await pumpChip(tester, WorkspacePermissionMode.fullAccess);

    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer_permission_mode_full_access')));
    await tester.pumpAndSettle();

    expect(inputCubit.requestedModes, [WorkspacePermissionMode.fullAccess]);
    expect(conversationRepository.setPermissionModeRequests, hasLength(1));
    expect(
      conversationRepository.setPermissionModeRequests.single['mode'],
      WorkspacePermissionMode.fullAccess,
    );
  });

  // Full Access uses the approved warning amber on every theme, not the old
  // tertiary turquoise; light and sepia take a darker amber so the shield and
  // label stay readable there. A bare ThemeData would hide this fault, so
  // every real theme is pumped.
  testWidgets('Full Access paints the warning amber in every real theme', (
    tester,
  ) async {
    const dim = Color(0xFF123456);
    const expectedWarning = <AppThemeStyle, Color>{
      AppThemeStyle.light: Color(0xFF996B00),
      AppThemeStyle.dark: Color(0xFFFBBF24),
      AppThemeStyle.midnight: Color(0xFFFBBF24),
      AppThemeStyle.sepia: Color(0xFF996B00),
    };
    late ColorScheme scheme;

    Future<void> pumpThemed(
      ThemeData theme,
      WorkspacePermissionMode mode, {
      bool isLoading = false,
      bool iconOnly = false,
    }) async {
      await tester.pumpWidget(
        BlocProvider<ConversationInputCubit>.value(
          value: inputCubit,
          child: MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: kSupportedLocales,
            home: Builder(
              builder: (context) {
                scheme = Theme.of(context).colorScheme;
                return Scaffold(
                  body: ComposerPermissionModeChip(
                    permissionMode: mode,
                    isLoadingPermissionMode: isLoading,
                    iconOnly: iconOnly,
                    dimTextColor: dim,
                    chipBgColor: Colors.grey.shade200,
                    borderColor: Colors.grey,
                    workspacePath: '/work/root',
                    onConfirmFullAccess: () async => true,
                  ),
                );
              },
            ),
          ),
        ),
      );
      // AnimatedTheme tweens between themes; one frame would still show the
      // previous theme's colours.
      await tester.pumpAndSettle();
    }

    Color shieldColor() => tester.widget<Icon>(find.byIcon(Icons.shield_outlined).first).color!;
    Color arrowColor() => tester.widget<Icon>(find.byIcon(Icons.keyboard_arrow_down)).color!;
    Color labelColor(String label) => tester.widget<Text>(find.text(label)).style!.color!;

    BoxDecoration shieldDecoration() =>
        tester
                .widgetList<DecoratedBox>(
                  find.ancestor(of: find.byIcon(Icons.shield_outlined), matching: find.byType(DecoratedBox)),
                )
                .first
                .decoration
            as BoxDecoration;

    void expectNeutralDecoration() {
      expect(shieldDecoration().color, Colors.grey.shade200.withValues(alpha: 0.50));
      expect(shieldDecoration().border, Border.all(color: Colors.grey));
    }

    for (final entry in expectedWarning.entries) {
      final theme = AppThemes.themeForStyle(entry.key);
      await pumpThemed(theme, WorkspacePermissionMode.fullAccess);
      expect(entry.value, isNot(scheme.tertiary), reason: '${entry.key} is no longer the tertiary accent');
      expect(shieldColor(), entry.value, reason: '${entry.key} shield');
      expect(arrowColor(), entry.value, reason: '${entry.key} arrow');
      expect(labelColor('Full Access'), entry.value, reason: '${entry.key} label');
      final chipSurface = Color.alphaBlend(
        theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        theme.colorScheme.surface,
      );
      expect(
        AppColorContrast.ratio(entry.value, chipSurface),
        greaterThanOrEqualTo(AppColorContrast.minimumUi),
        reason: '${entry.key} warning amber is readable on its surface',
      );
      expect(shieldColor(), isNot(dim));
      expectNeutralDecoration();

      await pumpThemed(theme, WorkspacePermissionMode.fullAccess, iconOnly: true);
      expect(shieldColor(), entry.value);
      expect(shieldDecoration().color, entry.value.withValues(alpha: 0.10));
      expect(shieldDecoration().border, Border.all(color: entry.value.withValues(alpha: 0.20)));
      expect(
        AppColorContrast.ratio(entry.value, Color.alphaBlend(shieldDecoration().color!, scheme.surface)),
        greaterThanOrEqualTo(AppColorContrast.minimumUi),
        reason: '${entry.key} warning shield is readable on the actual tinted background',
      );

      await pumpThemed(theme, WorkspacePermissionMode.defaultMode, iconOnly: true);
      expect(shieldColor(), dim);
      expectNeutralDecoration();

      await pumpThemed(theme, WorkspacePermissionMode.defaultMode);
      expect(shieldColor(), dim, reason: '${entry.key} default shield');
      expect(arrowColor(), dim, reason: '${entry.key} default arrow');
      expect(labelColor('Default'), dim, reason: '${entry.key} default label');
    }

    // A pending reload keeps the previous mode styled while its menu is
    // disabled; the loading word never replaces the known mode.
    await pumpThemed(AppThemes.dark, WorkspacePermissionMode.fullAccess, isLoading: true);
    expect(shieldColor(), const Color(0xFFFBBF24));
    expect(arrowColor(), const Color(0xFFFBBF24));
    expect(labelColor('Full Access'), const Color(0xFFFBBF24));

    await pumpThemed(AppThemes.dark, WorkspacePermissionMode.fullAccess, isLoading: true, iconOnly: true);
    expect(shieldColor(), const Color(0xFFFBBF24));
    expect(shieldDecoration().color, const Color(0xFFFBBF24).withValues(alpha: 0.10));
    expect(shieldDecoration().border, Border.all(color: const Color(0xFFFBBF24).withValues(alpha: 0.20)));
  });

  testWidgets('the icon-only chip names its mode even without a path', (tester) async {
    await pumpChip(tester, WorkspacePermissionMode.fullAccess, workspacePath: null, iconOnly: true);

    expect(find.byTooltip('Full Access — Select Permission Mode'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Full Access')), findsOneWidget);
  });

  testWidgets('a pending permission reload keeps the previous mode styled and disabled', (
    tester,
  ) async {
    final theme = AppThemes.themeForStyle(AppThemeStyle.dark, fontFamily: AppFontFamily.cairo);
    Future<void> pump(
      WorkspacePermissionMode mode, {
      required bool isLoading,
    }) async {
      await tester.pumpWidget(
        BlocProvider<ConversationInputCubit>.value(
          value: inputCubit,
          child: MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: kSupportedLocales,
            home: Scaffold(
              body: ComposerPermissionModeChip(
                permissionMode: mode,
                isLoadingPermissionMode: isLoading,
                dimTextColor: Colors.black54,
                chipBgColor: Colors.grey.shade200,
                borderColor: Colors.grey,
                workspacePath: '/work/root',
                onConfirmFullAccess: () async => true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await pump(WorkspacePermissionMode.fullAccess, isLoading: true);
    expect(find.text('Full Access'), findsOneWidget, reason: 'the previous mode stays on screen');
    expect(find.text('Loading…'), findsNothing);
    expect(find.text('Loading...'), findsNothing);
    expect(tester.widget<Text>(find.text('Full Access')).style!.color, const Color(0xFFFBBF24));
    expect(
      tester.widget<Icon>(find.byIcon(Icons.shield_outlined).first).color,
      const Color(0xFFFBBF24),
    );
    expect(
      tester
          .widget<PopupMenuButton<WorkspacePermissionMode>>(
            find.byKey(const Key('permission_mode_selector_button')),
          )
          .enabled,
      isFalse,
      reason: 'the pending reload disables the menu',
    );

    await pump(WorkspacePermissionMode.defaultMode, isLoading: false);
    expect(find.text('Default'), findsOneWidget);
    expect(find.text('Full Access'), findsNothing);
    expect(
      tester
          .widget<PopupMenuButton<WorkspacePermissionMode>>(
            find.byKey(const Key('permission_mode_selector_button')),
          )
          .enabled,
      isTrue,
    );
  });

  testWidgets('a downgrade selection is sent as well', (tester) async {
    await pumpChip(tester, WorkspacePermissionMode.defaultMode);

    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer_permission_mode_default')));
    await tester.pumpAndSettle();

    expect(inputCubit.requestedModes, [WorkspacePermissionMode.defaultMode]);
    expect(
      conversationRepository.setPermissionModeRequests.single['mode'],
      WorkspacePermissionMode.defaultMode,
    );
  });

  testWidgets('compact chip is icon-only with a labelled tooltip and the menu keeps its words', (tester) async {
    await tester.pumpWidget(
      BlocProvider<ConversationInputCubit>.value(
        value: inputCubit,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            body: Center(
              child: ComposerPermissionModeChip(
                permissionMode: WorkspacePermissionMode.fullAccess,
                isLoadingPermissionMode: false,
                iconOnly: true,
                dimTextColor: Colors.black54,
                chipBgColor: Colors.grey.shade200,
                borderColor: Colors.grey,
                workspacePath: '/work/root',
                onConfirmFullAccess: () async => true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(Text), findsNothing);
    expect(
      tester.getSize(find.byKey(const Key('permission_mode_selector_button'))),
      const Size(36, 36),
    );
    expect(find.bySemanticsLabel(RegExp('/work/root')), findsOneWidget);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.shield_outlined)).color,
      const Color(0xFF996B00),
    );

    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    expect(find.text('Full Access'), findsWidgets);
    expect(find.text('Default'), findsWidgets);
  });

  testWidgets('the permission menu is the shared glass menu with a shield and one line per mode', (
    tester,
  ) async {
    await pumpChip(tester, WorkspacePermissionMode.defaultMode);
    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();

    final panel = find.byWidgetPredicate((widget) => widget is AppMenuPanel);
    expect(panel, findsOneWidget);
    expect(tester.getSize(panel).width, 250);
    expect(find.byKey(const Key('composer_permission_menu_title')), findsOneWidget);
    expect(find.text('Permission level'), findsOneWidget);
    expect(find.byType(AppMenuRow<WorkspacePermissionMode>), findsNWidgets(2));
    expect(find.text('Asks before sensitive commands'), findsOneWidget);
    expect(
      find.text('No command approval prompts'),
      findsOneWidget,
    );

    final muted = AppGlass.mutedInk(tester.element(panel));
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const Key('composer_permission_mode_default')),
              matching: find.byIcon(Icons.shield_outlined),
            ),
          )
          .color,
      muted,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const Key('composer_permission_mode_full_access')),
              matching: find.byIcon(Icons.shield_outlined),
            ),
          )
          .color,
      const Color(0xFF996B00), // Light theme warning ink needs contrast.
    );
    expect(find.byKey(const Key('composer_permission_mode_check_default')), findsOneWidget);
    expect(find.byKey(const Key('composer_permission_mode_check_full_access')), findsNothing);
    expect(
      tester
          .widget<AppMenuButton<WorkspacePermissionMode>>(
            find.byKey(const Key('permission_mode_selector_button')),
          )
          .openAboveAlign,
      AppMenuAlign.buttonStartInAnchor,
    );
  });

  testWidgets('a refresh of the same session leaves the permission menu open and actionable', (tester) async {
    await pumpChip(tester, WorkspacePermissionMode.defaultMode);
    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    final session = sessionCubit.state.selectedSession!;
    sessionCubit.applyHistoryRevision(session.id, 42);
    expect(sessionCubit.state.selectedSession?.historyRevision, 42);
    await pumpChip(tester, WorkspacePermissionMode.defaultMode);
    await tester.pumpAndSettle();
    final row = find.byKey(const Key('composer_permission_mode_full_access'));
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(conversationRepository.setPermissionModeRequests.single['workspace_path'], '/work/root');
  });

  testWidgets('an open permission menu closes when its session, workspace or device target changes', (
    tester,
  ) async {
    await pumpChip(tester, WorkspacePermissionMode.defaultMode);
    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('composer_permission_mode_full_access')), findsOneWidget);

    sessionCubit.markSessionSelectedSync(
      Session(
        id: 'replacement-session',
        title: 'Replacement',
        deviceId: agent.id,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        workspaceId: 'exec_root:/work/replacement',
        workspacePath: '/work/replacement',
        workspaceName: 'replacement',
        metadata: const {'execution_root': '/work/replacement'},
      ),
    );
    await pumpChip(
      tester,
      WorkspacePermissionMode.defaultMode,
      workspacePath: '/work/replacement',
      sessionId: 'replacement-session',
      workspaceId: 'exec_root:/work/replacement',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('composer_permission_mode_full_access')), findsNothing);

    // Even if a stale row is reached, it targets the captured workspace only.
    final row = find.byKey(const Key('composer_permission_mode_full_access'));
    if (row.evaluate().isNotEmpty) {
      await tester.tap(row);
      await tester.pumpAndSettle();
    }
    expect(conversationRepository.setPermissionModeRequests, isEmpty);
  });

  testWidgets('the full-access confirmation writes nothing when the captured target changes while it is open', (
    tester,
  ) async {
    final confirmation = Completer<bool>();
    await pumpChip(
      tester,
      WorkspacePermissionMode.defaultMode,
      onConfirmFullAccess: () => confirmation.future,
    );
    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer_permission_mode_full_access')));
    await tester.pump();

    // The session and workspace change while the confirmation waits.
    sessionCubit.markSessionSelectedSync(
      Session(
        id: 'replacement-session',
        title: 'Replacement',
        deviceId: agent.id,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        workspaceId: 'exec_root:/work/replacement',
        workspacePath: '/work/replacement',
        workspaceName: 'replacement',
        metadata: const {'execution_root': '/work/replacement'},
      ),
    );
    // Resolve before the next composer rebuild.
    confirmation.complete(true);
    await tester.pumpAndSettle();

    expect(inputCubit.requestedModes, isEmpty);
    expect(conversationRepository.setPermissionModeRequests, isEmpty);
  });

  testWidgets('the permission menu copy is Arabic and full access keeps the amber shield and check', (
    tester,
  ) async {
    await pumpChip(tester, WorkspacePermissionMode.fullAccess, locale: const Locale('ar'), theme: ThemeData.dark());
    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();

    expect(find.text('مستوى الإذن'), findsOneWidget);
    expect(find.text('يسأل قبل الأوامر الحساسة'), findsOneWidget);
    expect(find.text('لا يطلب إذنًا للأوامر'), findsOneWidget);
    final fullShield = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(const Key('composer_permission_mode_full_access')),
        matching: find.byIcon(Icons.shield_outlined),
      ),
    );
    expect(fullShield.color, const Color(0xFFFBBF24));
    expect(find.byKey(const Key('composer_permission_mode_check_full_access')), findsOneWidget);
    expect(find.byKey(const Key('composer_permission_mode_check_default')), findsNothing);
  });
}

class _RecordingInputCubit extends ConversationInputCubit {
  _RecordingInputCubit({required super.messagesCubit});

  final List<WorkspacePermissionMode> requestedModes = [];

  @override
  Future<WorkspacePolicyChangeFailure?> setWorkspacePermissionMode(
    WorkspacePermissionMode permissionMode,
  ) async {
    requestedModes.add(permissionMode);
    return super.setWorkspacePermissionMode(permissionMode);
  }
}
