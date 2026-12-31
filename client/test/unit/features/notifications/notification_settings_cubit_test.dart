import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/notifications/data/notification_preferences_store.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/presentation/bloc/notification_settings_cubit.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAdapter implements NotificationPlatformAdapter {
  _FakeAdapter({
    this.permission = NotificationPermissionStatus.unknown,
    this.supported = true,
    this.requestResult = NotificationPermissionStatus.granted,
  });

  NotificationPermissionStatus permission;
  NotificationPermissionStatus requestResult;
  final bool supported;
  int requests = 0;
  int opens = 0;

  @override
  bool get isSupported => supported;

  @override
  bool get supportsApprovalActions => supported;

  @override
  bool get canOpenSystemSettings => false;

  @override
  Future<void> initialize({
    NotificationPlatformResponseCallback? onResponse,
    Map<NotificationActionIntent, String> approvalActionLabels = const <NotificationActionIntent, String>{},
    Map<NotificationKind, String> kindLabels = const <NotificationKind, String>{},
  }) async {}

  @override
  Future<NotificationPermissionStatus> checkPermission() async => permission;

  @override
  Future<NotificationPermissionStatus> requestPermission() async {
    requests++;
    permission = requestResult;
    return requestResult;
  }

  @override
  Future<NotificationPlatformResponse?> readLaunchResponse() async => null;

  @override
  Future<void> show(NotificationPresentationRequest request) async {}

  @override
  Future<bool> cancel(int notificationId, {String? tag}) async => true;

  @override
  Future<bool> openSystemSettings() async {
    opens++;
    return true;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  group('NotificationPreferences', () {
    test('enables every kind except background task done by default', () {
      const preferences = NotificationPreferences();

      for (final kind in NotificationKind.values) {
        expect(
          preferences.isKindEnabled(kind),
          kind != NotificationKind.backgroundTaskDone,
          reason: '${kind.wire} follows its product default',
        );
      }
      expect(preferences.allows(NotificationKind.permissionRequest), isTrue);
      expect(
        preferences.allows(NotificationKind.backgroundTaskDone),
        isFalse,
      );
    });

    test('a disabled kind is recorded and everything else stays enabled', () {
      final preferences = const NotificationPreferences().withKind(NotificationKind.failed, false);

      expect(preferences.isKindEnabled(NotificationKind.failed), isFalse);
      expect(preferences.isKindEnabled(NotificationKind.completed), isTrue);
      expect(preferences.toKindTokenMap(), <String, bool>{'failed': false});
    });

    test('re-enabling a kind removes its stored token', () {
      final disabled = const NotificationPreferences().withKind(NotificationKind.failed, false);
      final reenabled = disabled.withKind(NotificationKind.failed, true);

      expect(reenabled.toKindTokenMap(), isEmpty);
      expect(reenabled.isKindEnabled(NotificationKind.failed), isTrue);
    });

    test('the global switch overrides a per-kind enable', () {
      final preferences = const NotificationPreferences().withEnabled(false);

      expect(preferences.allows(NotificationKind.permissionRequest), isFalse);
    });

    test('stored tokens this build does not know are ignored', () {
      final restored = NotificationPreferences.fromStored(
        enabled: true,
        kindTokens: <String, bool>{'future_kind': false, 'completed': false},
      );

      expect(restored.isKindEnabled(NotificationKind.completed), isFalse);
      expect(restored.toKindTokenMap(), <String, bool>{'completed': false});
    });
  });

  group('NotificationPreferencesStore', () {
    test('defaults to enabled with no stored values', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = NotificationPreferencesStore(await SharedPreferences.getInstance());

      expect(store.read().enabled, isTrue);
      expect(store.read().kindOverrides, isEmpty);
      expect(store.read().isKindEnabled(NotificationKind.backgroundTaskDone), isFalse);
      expect(store.wasPermissionRequested, isFalse);
    });

    test('legacy stored off tokens keep failed off and removed kinds do not break loading', () async {
      for (final legacy in <String>['blocked', 'provider_quota', 'failed']) {
        SharedPreferences.setMockInitialValues(<String, Object>{
          NotificationPreferencesStore.disabledKindsKey: <String>[legacy],
        });
        final store = NotificationPreferencesStore(await SharedPreferences.getInstance());
        expect(store.read().isKindEnabled(NotificationKind.failed), isFalse);
      }
      SharedPreferences.setMockInitialValues(<String, Object>{
        NotificationPreferencesStore.disabledKindsKey: <String>[
          'connection_lost',
          'auth_required',
        ],
      });
      final store = NotificationPreferencesStore(await SharedPreferences.getInstance());
      expect(store.read().isKindEnabled(NotificationKind.failed), isTrue);
    });

    test('explicitly enabled background task done survives a restart', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final raw = await SharedPreferences.getInstance();
      final store = NotificationPreferencesStore(raw);
      await store.write(
        const NotificationPreferences().withKind(
          NotificationKind.backgroundTaskDone,
          true,
        ),
      );

      expect(store.read().isKindEnabled(NotificationKind.backgroundTaskDone), isTrue);
    });

    test('round-trips the global switch and disabled kinds', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final preferences = await SharedPreferences.getInstance();
      final store = NotificationPreferencesStore(preferences);

      await store.write(
        const NotificationPreferences().withEnabled(false).withKind(NotificationKind.failed, false),
      );
      await store.markPermissionRequested();

      final restored = store.read();
      expect(restored.enabled, isFalse);
      expect(restored.isKindEnabled(NotificationKind.failed), isFalse);
      expect(store.wasPermissionRequested, isTrue);
      expect(
        preferences.getStringList(NotificationPreferencesStore.disabledKindsKey),
        <String>['failed'],
      );
    });
  });

  group('NotificationSettingsCubit', () {
    Future<NotificationSettingsCubit> make(
      WidgetTester tester,
      _FakeAdapter adapter, {
      Map<String, Object> stored = const <String, Object>{},
      TargetPlatform? platform,
    }) async {
      SharedPreferences.setMockInitialValues(stored);
      final cubit = NotificationSettingsCubit(
        store: NotificationPreferencesStore(await SharedPreferences.getInstance()),
        adapter: adapter,
        platform: platform,
      );
      addTearDown(cubit.close);
      return cubit;
    }

    testWidgets('load reads the OS permission without prompting', (tester) async {
      final adapter = _FakeAdapter(permission: NotificationPermissionStatus.denied);
      final cubit = await make(tester, adapter);

      await cubit.load();

      expect(cubit.state.permission, NotificationPermissionStatus.denied);
      expect(cubit.state.platformSupported, isTrue);
      expect(cubit.state.loading, isFalse);
      expect(adapter.requests, 0, reason: 'reading permission must never prompt');
      expect(cubit.state.permissionDenied, isTrue);
      expect(
        cubit.state.needsPermissionRequest,
        isFalse,
        reason: 'a refusal with empty preferences is still a refusal',
      );
    });

    testWidgets('a refusal reads the same in a Home that already recorded the ask', (tester) async {
      final adapter = _FakeAdapter(permission: NotificationPermissionStatus.denied);
      final cubit = await make(
        tester,
        adapter,
        stored: <String, Object>{NotificationPreferencesStore.permissionRequestedKey: true},
      );

      await cubit.load();

      expect(cubit.state.permission, NotificationPermissionStatus.denied);
      expect(cubit.state.permissionDenied, isTrue);
      expect(cubit.state.needsPermissionRequest, isFalse);
    });

    testWidgets('a failed macOS question stays askable while the OS is undecided', (tester) async {
      final adapter = _FakeAdapter(requestResult: NotificationPermissionStatus.unavailable);
      final cubit = await make(tester, adapter);
      await cubit.load();
      expect(cubit.state.needsPermissionRequest, isTrue);

      await cubit.requestPermission();
      expect(cubit.state.permission, NotificationPermissionStatus.unavailable);

      // The prompt was interrupted or the request failed: the OS is still
      // undecided on the next read, so Enable must remain.
      adapter.permission = NotificationPermissionStatus.unknown;
      await cubit.refreshPermission();

      expect(cubit.state.permissionRequested, isTrue);
      expect(cubit.state.needsPermissionRequest, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('requestPermission asks once and records the answer', (tester) async {
      final adapter = _FakeAdapter(requestResult: NotificationPermissionStatus.denied);
      final cubit = await make(tester, adapter);
      await cubit.load();

      expect(cubit.state.needsPermissionRequest, isTrue);
      await cubit.requestPermission();

      expect(adapter.requests, 1);
      expect(cubit.state.permission, NotificationPermissionStatus.denied);
      expect(cubit.state.permissionRequested, isTrue);
      expect(cubit.state.needsPermissionRequest, isFalse);
      expect(cubit.state.permissionDenied, isTrue);
    });

    testWidgets('refreshPermission reflects an OS revocation without a restart', (tester) async {
      final adapter = _FakeAdapter(permission: NotificationPermissionStatus.granted);
      final cubit = await make(tester, adapter);
      await cubit.load();
      expect(cubit.state.permission, NotificationPermissionStatus.granted);

      adapter.permission = NotificationPermissionStatus.denied;
      await cubit.refreshPermission();

      expect(cubit.state.permission, NotificationPermissionStatus.denied);
    });

    testWidgets('an unsupported platform never offers a permission ask', (tester) async {
      final adapter = _FakeAdapter(supported: false);
      final cubit = await make(tester, adapter);

      await cubit.load();

      expect(cubit.state.platformSupported, isFalse);
      expect(cubit.state.permission, NotificationPermissionStatus.unsupported);
      expect(cubit.state.needsPermissionRequest, isFalse);
      expect(cubit.state.unavailable, isTrue);
    });

    testWidgets('a failing permission read degrades to unavailable', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final cubit = NotificationSettingsCubit(
        store: NotificationPreferencesStore(await SharedPreferences.getInstance()),
        adapter: _ThrowingAdapter(),
      );
      addTearDown(cubit.close);

      await cubit.load();

      expect(cubit.state.permission, NotificationPermissionStatus.unavailable);
    });

    testWidgets('openSystemSettings delegates to the platform', (tester) async {
      final adapter = _FakeAdapter();
      final cubit = await make(tester, adapter);
      await cubit.load();

      expect(await cubit.openSystemSettings(), isTrue);
      expect(adapter.opens, 1);
    });

    testWidgets(
      'auto-prompts once on iOS after sign-in in foreground, never again after refusal or restart',
      (tester) async {
        final adapter = _FakeAdapter(
          permission: NotificationPermissionStatus.unknown,
          requestResult: NotificationPermissionStatus.denied,
        );
        final cubit = await make(tester, adapter, platform: TargetPlatform.iOS);

        // Before initial load completes.
        await cubit.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: true);
        expect(adapter.requests, 0);

        await cubit.load();
        // Before sign-in.
        await cubit.ensureMobilePermissionPrompted(isAuthenticated: false, isForeground: true);
        expect(adapter.requests, 0);
        // In background.
        await cubit.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: false);
        expect(adapter.requests, 0);

        // First eligible call prompts once.
        await cubit.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: true);
        expect(adapter.requests, 1);
        expect(cubit.state.permission, NotificationPermissionStatus.denied);
        expect(cubit.state.permissionRequested, isTrue);

        // Second call does not re-prompt.
        await cubit.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: true);
        expect(adapter.requests, 1);

        // Simulated restart with persisted preferences and undecided OS status.
        adapter.permission = NotificationPermissionStatus.unknown;
        final restarted = NotificationSettingsCubit(
          store: NotificationPreferencesStore(await SharedPreferences.getInstance()),
          adapter: adapter,
          platform: TargetPlatform.iOS,
        );
        addTearDown(restarted.close);
        await restarted.load();
        await restarted.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: true);
        expect(adapter.requests, 1);
      },
    );

    testWidgets('a failed iOS question stays askable in Settings while the OS is undecided', (tester) async {
      final adapter = _FakeAdapter(requestResult: NotificationPermissionStatus.unavailable);
      final cubit = await make(tester, adapter, platform: TargetPlatform.iOS);
      await cubit.load();
      expect(cubit.state.needsPermissionRequest, isTrue);

      await cubit.requestPermission();
      expect(cubit.state.permission, NotificationPermissionStatus.unavailable);

      adapter.permission = NotificationPermissionStatus.unknown;
      await cubit.refreshPermission();

      expect(cubit.state.permissionRequested, isTrue);
      expect(cubit.state.needsPermissionRequest, isTrue);
    });

    testWidgets(
      'auto-prompts once on Android 13+ after sign-in and reads asked refusal as denied across restart',
      (tester) async {
        final adapter = _FakeAdapter(
          permission: NotificationPermissionStatus.unknown,
          requestResult: NotificationPermissionStatus.denied,
        );
        final cubit = await make(tester, adapter, platform: TargetPlatform.android);
        await cubit.load();
        expect(cubit.state.needsPermissionRequest, isTrue);

        await cubit.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: true);
        expect(adapter.requests, 1);
        expect(cubit.state.permission, NotificationPermissionStatus.denied);

        // Simulated restart: Android 13+ reports unknown again, but the stored
        // ask turns it into denied and prevents another automatic prompt.
        adapter.permission = NotificationPermissionStatus.unknown;
        final restarted = NotificationSettingsCubit(
          store: NotificationPreferencesStore(await SharedPreferences.getInstance()),
          adapter: adapter,
          platform: TargetPlatform.android,
        );
        addTearDown(restarted.close);
        await restarted.load();
        expect(restarted.state.permission, NotificationPermissionStatus.denied);
        expect(restarted.state.permissionDenied, isTrue);
        expect(restarted.state.needsPermissionRequest, isFalse);

        await restarted.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: true);
        expect(adapter.requests, 1);
      },
    );

    testWidgets('never auto-prompts on macOS', (tester) async {
      final adapter = _FakeAdapter(permission: NotificationPermissionStatus.unknown);
      final cubit = await make(tester, adapter, platform: TargetPlatform.macOS);
      await cubit.load();

      await cubit.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: true);

      expect(adapter.requests, 0);
    });

    testWidgets('a throwing automatic prompt degrades cleanly and records the ask', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final cubit = NotificationSettingsCubit(
        store: NotificationPreferencesStore(await SharedPreferences.getInstance()),
        adapter: _ThrowingRequestAdapter(),
        platform: TargetPlatform.iOS,
      );
      addTearDown(cubit.close);
      await cubit.load();

      await cubit.ensureMobilePermissionPrompted(isAuthenticated: true, isForeground: true);

      expect(cubit.state.permission, NotificationPermissionStatus.unavailable);
      expect(cubit.state.permissionRequested, isTrue);
      expect(cubit.state.requestingPermission, isFalse);
    });
  });
}

class _ThrowingAdapter extends _FakeAdapter {
  @override
  Future<NotificationPermissionStatus> checkPermission() async {
    throw StateError('platform channel unavailable');
  }
}

class _ThrowingRequestAdapter extends _FakeAdapter {
  @override
  Future<NotificationPermissionStatus> requestPermission() async {
    throw StateError('prompt failed');
  }
}
