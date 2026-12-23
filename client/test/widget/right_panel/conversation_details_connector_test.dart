import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/conversation_details_connector.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The conversation details connector.
///
/// Covers the single device+conversation identity shared by binding and
/// content: a delayed cold switch and the same session id on another device
/// never show the previous conversation's execution or usage.
void main() {
  final deviceOne = DeviceConfig(id: 'd1', name: 'Device One', isOnline: true);
  final deviceTwo = DeviceConfig(id: 'd2', name: 'Device Two', isOnline: true);

  Session sessionOn(String deviceId, String id) => Session(
    id: id,
    deviceId: deviceId,
    title: 'Quarterly planning',
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 2),
  );

  SessionExecutionSnapshot executionOf(String sessionId) => SessionExecutionSnapshot(
    sessionId: sessionId,
    state: SessionExecutionState.running,
    workItemId: null,
    requestId: null,
    revision: 1,
    updatedAt: null,
  );

  CanonicalEvent usageEvent() => CanonicalEvent(
    id: 'm1',
    kind: EventKind.finalAnswer,
    timestamp: DateTime(2026, 1, 1),
    text: 'answer',
    contextUsage: const LlmUsageSnapshot(inputTokens: 45000, contextWindowTokens: 200000),
  );

  late _StubSessionCubit sessionCubit;
  late _StubDeviceCubit deviceCubit;
  late _StubMessagesCubit messagesCubit;
  late _StubCapabilitiesCubit capabilitiesCubit;

  setUp(() {
    sessionCubit = _StubSessionCubit();
    deviceCubit = _StubDeviceCubit(DeviceActive(activeAgent: deviceOne, agents: [deviceOne, deviceTwo]));
    messagesCubit = _StubMessagesCubit();
    capabilitiesCubit = _StubCapabilitiesCubit();
  });

  Future<void> pumpConnector(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MultiProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: sessionCubit),
            BlocProvider<DeviceCubit>.value(value: deviceCubit),
            BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
            BlocProvider<DeviceCapabilitiesCubit>.value(value: capabilitiesCubit),
            BlocProvider<ProviderUsageCubit>.value(value: _FakeProviderUsageCubit()),
          ],
          child: const Scaffold(body: ConversationDetailsConnector()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('hides the notification switch when the Agent does not advertise it', (tester) async {
    sessionCubit.select(sessionOn(deviceOne.id, 's1'));

    await pumpConnector(tester);

    expect(find.text('Notifications'), findsNothing);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('sends only the switch when it is toggled', (tester) async {
    capabilitiesCubit.emitState(
      const DeviceCapabilitiesState(
        capabilitiesByAgentId: {
          'd1': Capability(supportsSessionNotifications: true),
        },
      ),
    );
    sessionCubit.select(sessionOn(deviceOne.id, 's1'));

    await pumpConnector(tester);

    expect(find.text('Notifications'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(messagesCubit.notificationRequests, [false]);
  });

  testWidgets('hides execution and usage while a cold history switch hydrates', (tester) async {
    sessionCubit.select(sessionOn(deviceOne.id, 's2'));
    messagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 's1',
        requestedSessionId: 's2',
        isHistoryLoading: true,
        executionSnapshot: executionOf('s1'),
        messages: [usageEvent()],
      ),
    );

    await pumpConnector(tester);

    expect(find.text('Quarterly planning'), findsOneWidget, reason: 'metadata is the new session');
    expect(find.text('Running'), findsNothing, reason: 'no old execution under new metadata');
    expect(find.byType(LinearProgressIndicator), findsNothing, reason: 'no old usage under new metadata');

    messagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 's2',
        executionSnapshot: executionOf('s2'),
        messages: [usageEvent()],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Running'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  testWidgets('the same session id on another device stays hidden until that device hydrates', (tester) async {
    sessionCubit.select(sessionOn(deviceTwo.id, 's1'));
    messagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 's1',
        executionSnapshot: executionOf('s1'),
        messages: [usageEvent()],
      ),
    );

    await pumpConnector(tester);

    expect(find.text('Device Two · Connected'), findsOneWidget);
    expect(find.text('Running'), findsNothing, reason: 's1 belongs to device one here');
    expect(find.byType(LinearProgressIndicator), findsNothing);

    deviceCubit.emitState(DeviceActive(activeAgent: deviceTwo, agents: [deviceOne, deviceTwo]));
    messagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 's1',
        requestedSessionId: 's1',
        isHistoryLoading: true,
        executionSnapshot: executionOf('s1'),
        messages: [usageEvent()],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Running'), findsNothing, reason: 'still hydrating on device two');

    messagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 's1',
        executionSnapshot: executionOf('s1'),
        messages: [usageEvent()],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Running'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  testWidgets('prefers the authoritative session when selectedSession is a Loading placeholder', (tester) async {
    final placeholder = Session(
      id: 's1',
      deviceId: deviceOne.id,
      title: 'Loading...',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    sessionCubit.select(
      placeholder,
      agentSessions: {
        deviceOne.id: [sessionOn(deviceOne.id, 's1')],
      },
    );

    await pumpConnector(tester);

    expect(find.text('Loading...'), findsNothing);
    expect(find.text('Quarterly planning'), findsOneWidget);
  });
}

class _StubSessionCubit extends Cubit<SessionState> implements SessionCubit {
  _StubSessionCubit() : super(const SessionState());

  void select(Session? session, {Map<String, List<Session>> agentSessions = const {}}) =>
      emit(SessionState(selectedSession: session, agentSessions: agentSessions));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubDeviceCubit extends Cubit<DeviceState> implements DeviceCubit {
  _StubDeviceCubit(super.state);

  void emitState(DeviceState state) => emit(state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubMessagesCubit extends Cubit<SessionMessagesState> implements SessionMessagesCubit {
  _StubMessagesCubit() : super(const SessionMessagesState());

  final List<bool> notificationRequests = [];

  void emitState(SessionMessagesState state) => emit(state);

  @override
  Future<String?> setNotificationsEnabled(bool enabled) async {
    notificationRequests.add(enabled);
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubCapabilitiesCubit extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
  _StubCapabilitiesCubit() : super(const DeviceCapabilitiesState());

  void emitState(DeviceCapabilitiesState state) => emit(state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeProviderUsageCubit extends Fake implements ProviderUsageCubit {
  @override
  ProviderUsageState get state => const ProviderUsageState();

  @override
  Stream<ProviderUsageState> get stream => const Stream.empty();

  @override
  String get localDeviceId => 'local-device';
}
