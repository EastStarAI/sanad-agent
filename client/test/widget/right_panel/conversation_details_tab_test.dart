import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/conversation_details_tab.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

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
    thinkingMode: 'auto',
    workspacePath:
        '/Volumes/Storage/development/projects/desktop-agent/sanad-agent/.agent/worktrees/feat-721-right-panel/client/lib/features/right_panel',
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
    WorkspacePermissionMode? permissionMode,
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
            permissionMode: permissionMode,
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
      permissionMode: WorkspacePermissionMode.fullAccess,
    );

    expect(find.text('Quarterly planning'), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text(session.workspacePath!), findsOneWidget);
    expect(find.text('Sanad Savant'), findsOneWidget);
    expect(find.text('Full Access'), findsOneWidget);
    expect(find.text('anthropic'), findsOneWidget);
    expect(find.text('auto'), findsOneWidget);
    expect(find.text('Updated'), findsOneWidget);
    expect(find.text('Mac Studio · Connected'), findsOneWidget);
    expect(find.text('23%'), findsOneWidget);
    expect(find.text('45,000 / 200,000 tokens'), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, closeTo(0.225, 0.0001));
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

  testWidgets('keeps a long workspace path on one ellipsized LTR line', (
    tester,
  ) async {
    await pumpDetails(tester, session: session);

    final pathText = tester.widget<Text>(
      find.text(session.workspacePath!),
    );
    expect(pathText.textDirection, TextDirection.ltr);
    expect(pathText.overflow, TextOverflow.ellipsis);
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
      locale: const Locale('ar'),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('المحادثة'), findsOneWidget);
    expect(find.text('الجهاز'), findsOneWidget);
    expect(find.text('قيد التشغيل'), findsOneWidget);
    expect(find.text('استخدام السياق'), findsOneWidget);
    expect(find.text('آخر تحديث'), findsOneWidget);
  });
}
