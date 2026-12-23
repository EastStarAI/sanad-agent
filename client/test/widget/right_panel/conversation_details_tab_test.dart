import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/conversation_details_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// The conversation details tab.
///
/// Covers the four optional sources, omission of missing fields, the clamped
/// context fraction, the ellipsized LTR workspace path, and the 390-wide
/// Arabic RTL surface.
void main() {
  final session = Session(
    id: 's1',
    title: 'Quarterly planning',
    modelDisplay: 'Sanad Savant',
    modelProvider: 'anthropic',
    workspacePath: '/agent/workspaces/quarterly-planning/reports/operations/archive/previous-quarter/drafts',
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 2),
  );
  final device = DeviceConfig(id: 'd1', name: 'Mac Studio', isOnline: true);
  final execution = SessionExecutionSnapshot(
    sessionId: 's1',
    state: SessionExecutionState.running,
    workItemId: null,
    requestId: null,
    revision: 1,
    updatedAt: null,
  );

  Future<void> pumpDetails(
    WidgetTester tester, {
    Session? session,
    DeviceConfig? device,
    SessionExecutionSnapshot? execution,
    LlmUsageSnapshot? usage,
    Map<String, String> providerDisplayNames = const {},
    bool? notificationsEnabled,
    ValueChanged<bool>? onNotificationsChanged,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationDetailsTab(
            session: session,
            device: device,
            execution: execution,
            usage: usage,
            providerDisplayNames: providerDisplayNames,
            notificationsEnabled: notificationsEnabled,
            onNotificationsChanged: onNotificationsChanged,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders each available detail once', (tester) async {
    await pumpDetails(
      tester,
      session: session,
      device: device,
      execution: execution,
      usage: const LlmUsageSnapshot(
        inputTokens: 45000,
        contextWindowTokens: 200000,
      ),
    );

    expect(find.text('Quarterly planning'), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text(session.workspacePath!), findsOneWidget);
    expect(find.text('Sanad Savant'), findsOneWidget);
    expect(find.text('anthropic'), findsNothing);
    expect(find.text('Mac Studio · Connected'), findsOneWidget);
    expect(find.text('23%'), findsOneWidget);
    expect(find.text('45,000 / 200,000 tokens'), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, closeTo(0.225, 0.0001));
  });

  testWidgets('names the model route as the composer does', (tester) async {
    final routed = Session(
      id: 's1',
      title: 'Quarterly planning',
      model: 'opencode-go/deepseek-v4.1-flash',
      metadata: const {'provider': 'opencode-go'},
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 2),
    );

    await pumpDetails(
      tester,
      session: routed,
      providerDisplayNames: const {'opencode-go': 'OpenCode Go'},
    );

    final model = tester.widget<Text>(
      find.byKey(const ValueKey('right-panel-detail-value-model')),
    );
    expect(model.data, 'OpenCode Go | deepseek-v4.1-flash');
  });

  testWidgets('omits every field without a source', (tester) async {
    await pumpDetails(
      tester,
      device: DeviceConfig(id: 'd1', name: 'Mac Studio', isOnline: false),
    );

    expect(find.text('Mac Studio · Disconnected'), findsOneWidget);
    expect(find.text('Conversation'), findsNothing);
    expect(find.text('State'), findsNothing);
    expect(find.text('Model'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('clamps context use above the window', (tester) async {
    await pumpDetails(
      tester,
      usage: const LlmUsageSnapshot(
        inputTokens: 1200,
        contextWindowTokens: 1000,
      ),
    );

    expect(find.text('100%'), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, 1.0);
  });

  testWidgets('keeps a long workspace path readable and LTR', (
    tester,
  ) async {
    await pumpDetails(tester, session: session);

    final pathText = tester.widget<Text>(
      find.byKey(const ValueKey('right-panel-detail-value-workspace')),
    );
    expect(pathText.textDirection, TextDirection.ltr);
    expect(pathText.overflow, TextOverflow.ellipsis);
    expect(pathText.data, session.workspacePath);
    expect(find.byTooltip(session.workspacePath!), findsOneWidget);
  });

  testWidgets('keys each value so the driver can read it', (tester) async {
    for (final language in ['en', 'ar']) {
      await pumpDetails(
        tester,
        session: session,
        device: device,
        execution: execution,
        usage: const LlmUsageSnapshot(
          inputTokens: 45000,
          contextWindowTokens: 200000,
        ),
        locale: Locale(language),
      );

      for (final id in [
        'conversation',
        'state',
        'workspace',
        'device',
        'context-percent',
        'context-tokens',
      ]) {
        expect(
          find.byKey(ValueKey('right-panel-detail-value-$id')),
          findsOneWidget,
          reason: '$id must have a stable key in $language',
        );
      }
    }
  });

  testWidgets('shows the notification switch on and off from the payload', (
    tester,
  ) async {
    await pumpDetails(
      tester,
      session: session,
      notificationsEnabled: true,
      onNotificationsChanged: (_) {},
    );

    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(
      find.text(
        'No notifications from this conversation. Permission requests still show inside the app.',
      ),
      findsNothing,
    );

    await pumpDetails(
      tester,
      session: session,
      notificationsEnabled: false,
      onNotificationsChanged: (_) {},
    );

    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(
      find.text(
        'No notifications from this conversation. Permission requests still show inside the app.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('hides the notification row without a value', (tester) async {
    await pumpDetails(tester, session: session);

    expect(find.text('Notifications'), findsNothing);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('keeps a 48 px switch target on the phone sheet', (
    tester,
  ) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    var changedTo = true;
    await pumpDetails(
      tester,
      session: session,
      notificationsEnabled: false,
      onNotificationsChanged: (value) => changedTo = value,
    );

    final target = find
        .ancestor(of: find.text('Notifications'), matching: find.byType(InkWell))
        .first;
    expect(
      tester.getSize(target).height,
      greaterThanOrEqualTo(RightPanelSheet.minTargetSize),
      reason: 'the row itself is the touch target, not only the Switch',
    );

    // The whole row is the target, not only the switch.
    await tester.tap(find.text('Notifications'));
    await tester.pumpAndSettle();
    expect(changedTo, isTrue);
  });

  testWidgets('renders Arabic RTL on a phone surface', (tester) async {
    await pumpDetails(
      tester,
      session: session,
      device: device,
      execution: execution,
      usage: const LlmUsageSnapshot(
        inputTokens: 45000,
        contextWindowTokens: 200000,
      ),
      notificationsEnabled: false,
      onNotificationsChanged: (_) {},
      locale: const Locale('ar'),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('المحادثة'), findsOneWidget);
    expect(find.text('الجهاز'), findsOneWidget);
    expect(find.text('قيد التشغيل'), findsOneWidget);
    expect(find.text('استخدام السياق'), findsOneWidget);
    expect(find.text('الإشعارات'), findsOneWidget);
    expect(
      find.text('لا إشعارات من هذه المحادثة. تظهر طلبات الإذن داخل التطبيق.'),
      findsOneWidget,
    );
    expect(
      Directionality.of(tester.element(find.text('الإشعارات'))),
      TextDirection.rtl,
    );
  });
}
