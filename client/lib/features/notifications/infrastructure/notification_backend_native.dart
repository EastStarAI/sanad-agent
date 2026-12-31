import 'package:flutter/foundation.dart' show TargetPlatform, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/features/notifications/domain/models/delivered_push_ask.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_notification_catalog.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/features/notifications/infrastructure/darwin_action_categories.dart';
import 'package:sanad_client/features/notifications/infrastructure/notification_action_labels.dart';
import 'package:sanad_client/features/notifications/infrastructure/notification_bundle.dart';
import 'package:sanad_client/features/notifications/infrastructure/web_push_client_unsupported.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:url_launcher/url_launcher.dart';

/// The macOS, Windows, Linux, Android, and iOS implementation of the local
/// notification path.
///
/// This is the only library that imports `flutter_local_notifications`; every
/// consumer talks to [NotificationPlatformAdapter]. The platform facts that
/// shape the implementation are recorded in
/// `docs/technical/desktop_background_and_system_tray.md` and
/// `docs/technical/mobile_push_delivery.md`:
///
/// - macOS is the only desktop target with an OS notification permission, so it
///   is the only desktop platform that can report
///   [NotificationPermissionStatus.unknown] and that can be refused.
///   Initialization deliberately requests nothing on any platform: macOS asks
///   only from Settings, while iOS and Android ask once after sign-in in the
///   foreground when never asked.
/// - Windows reports the payload as the pressed action id and never exposes the
///   pressed button, so this adapter advertises no approval actions there
///   instead of presenting buttons whose decision it cannot read. An unpackaged
///   (NSIS) build also cannot cancel a presented toast, because Windows only
///   lets an app with package identity query its own notifications.
/// - macOS and Linux fix button copy when the platform initializes, so the
///   localized labels arrive once with [initialize]; the English fallback in
///   [NotificationActionLabels] is used only when that map is empty.
/// - Android fixes a channel's importance when the channel is created, so every
///   kind's channel is created high at initialization and is never recreated at
///   a lower importance. Channels are created before any notification can
///   arrive, because a channel created implicitly by a delivery would take the
///   delivery's importance instead of the product default.
/// - iOS fixes the buttons of a notification in the registered category, which
///   includes a notification that arrives while the app is terminated, so the
///   categories are registered here with the same action set the payload
///   contract defines.
class FlutterLocalNotificationsAdapter implements NotificationPlatformAdapter, NativeAskCopyPresenter {
  FlutterLocalNotificationsAdapter({
    FlutterLocalNotificationsPlugin? plugin,
    TargetPlatform? platform,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
       _platform = platform;

  final FlutterLocalNotificationsPlugin _plugin;
  final TargetPlatform? _platform;

  bool get _isAndroid => _platform == TargetPlatform.android || (_platform == null && AppPlatform.isAndroid);
  bool get _isIOS => _platform == TargetPlatform.iOS || (_platform == null && AppPlatform.isIOS);
  bool get _isMacOS => _platform == TargetPlatform.macOS || (_platform == null && AppPlatform.isMacOS);

  static final Logger _logger = Logger('notifications.platform');

  /// Identity used by Windows to associate a toast with this application.
  /// Stable across releases: a changing AUMID orphans every previously
  /// delivered notification.
  static const String appUserModelId = 'com.eaststarai.sanad';
  static const String appDisplayName = 'Sanad';

  /// The activation-callback GUID registered with Windows. Stable on purpose.
  static const String windowsCallbackGuid = '9d0c1e46-5b0a-4f5a-9a4e-1d6f3c2b7a10';

  /// Freedesktop icon used when the session has no themed icon of its own.
  static const String linuxIconName = 'dialog-information';

  /// The white Sanad mark Android uses as the small icon of every
  /// notification this Client raises (never the launcher icon: Android keeps
  /// only its alpha, leaving an empty disc).
  static const String androidIconName = '@drawable/ic_stat_sanad';

  /// The runner's channel; accessibility already answers on it.
  static const MethodChannel _permissionsChannel = MethodChannel('com.eaststarai.sanad/permissions');

  /// The mobile push bridge channel owning the shared ask identity on iOS and
  /// Android.
  static const MethodChannel _pushMethodsChannel = MethodChannel('com.eaststarai.sanad/mobilePush');

  NotificationPlatformResponseCallback? _onResponse;
  String? _lastFailure;

  /// Localized channel names, keyed by channel id, captured when the channels
  /// are created. Android shows the name in the system settings, so it is read
  /// from the same copy the rest of the surface uses.
  Map<String, String> _channelLabels = const <String, String>{};

  bool _initialized = false;

  /// The last platform failure, for diagnostics only. Never user-facing copy.
  String? get lastFailure => _lastFailure;

  @override
  bool get isSupported => AppPlatform.isDesktop || AppPlatform.isMobile;

  @override
  bool get supportsApprovalActions =>
      AppPlatform.isMacOS || AppPlatform.isLinux || AppPlatform.isAndroid || AppPlatform.isIOS;

  @override
  bool get canOpenSystemSettings => AppPlatform.isMacOS || AppPlatform.isIOS;

  @override
  Future<void> initialize({
    NotificationPlatformResponseCallback? onResponse,
    Map<NotificationActionIntent, String> approvalActionLabels = const <NotificationActionIntent, String>{},
    Map<NotificationKind, String> kindLabels = const <NotificationKind, String>{},
  }) async {
    if (!isSupported) return;
    _onResponse = onResponse;
    _channelLabels = <String, String>{
      for (final channel in MobileNotificationCatalog.channels)
        if (kindLabels[channel.kind] != null) channel.id: kindLabels[channel.kind]!,
    };
    if (_initialized) return;

    final settings = buildSettings(approvalActionLabels: approvalActionLabels);

    try {
      await _plugin.initialize(
        settings: settings,
        onDidReceiveNotificationResponse: _handleResponse,
      );
      _initialized = true;
      await _createAndroidChannels();
    } catch (error, stack) {
      _lastFailure = error.toString();
      _logger.warning('notification platform initialize failed', error, stack);
    }
  }

  /// The settings this adapter registers with the platform.
  ///
  /// Built once, because macOS and iOS register their categories and Linux
  /// fixes its default action name at initialization: all three take the
  /// localized labels here and cannot be corrected later. macOS registers one
  /// category per non-empty subset of the approval actions, so a presented
  /// notification can only show the buttons its own payload offered; iOS
  /// registers one category per kind under the Client-owned identity, so a
  /// delivery that reaches a terminated app still resolves its action set.
  /// Android is registered here too, because `@drawable/ic_stat_sanad` is fixed
  /// at the same moment; the channels themselves are created after `initialize`
  /// succeeds.
  @visibleForTesting
  static InitializationSettings buildSettings({
    Map<NotificationActionIntent, String> approvalActionLabels = const <NotificationActionIntent, String>{},
  }) {
    return InitializationSettings(
      macOS: DarwinInitializationSettings(
        // Nothing is requested at startup: the OS prompt may only follow a
        // click in Settings.
        requestAlertPermission: false,
        requestSoundPermission: false,
        requestBadgePermission: false,
        notificationCategories: <DarwinNotificationCategory>[
          for (final actions in DarwinActionCategories.registeredActionSets)
            DarwinNotificationCategory(
              DarwinActionCategories.idFor(actions),
              actions: <DarwinNotificationAction>[
                for (final action in actions)
                  DarwinNotificationAction.plain(
                    action.id,
                    NotificationActionLabels.resolve(approvalActionLabels, action.intent),
                  ),
              ],
            ),
        ],
      ),
      iOS: DarwinInitializationSettings(
        // Nothing is requested at plugin init: phones ask once after sign-in
        // in the foreground when never asked, never as an initialization side effect.
        requestAlertPermission: false,
        requestSoundPermission: false,
        requestBadgePermission: false,
        // One category per kind, registered under the Client-owned identity a
        // delivery names. iOS resolves the category without asking this build
        // for a payload, so a notification that arrives while the app is
        // terminated still presents the contract's action set.
        notificationCategories: <DarwinNotificationCategory>[
          for (final category in MobileNotificationCatalog.categories)
            DarwinNotificationCategory(
              category.id,
              actions: category.offersApprovalActions
                  ? _approvalActions(approvalActionLabels)
                  : const <DarwinNotificationAction>[],
            ),
        ],
      ),
      android: const AndroidInitializationSettings(androidIconName),
      linux: LinuxInitializationSettings(
        defaultActionName: NotificationActionLabels.linuxDefaultActionName(approvalActionLabels),
        defaultIcon: ThemeLinuxIcon(linuxIconName),
      ),
      windows: const WindowsInitializationSettings(
        appName: appDisplayName,
        appUserModelId: appUserModelId,
        guid: windowsCallbackGuid,
      ),
    );
  }

  /// The approval buttons a registered Darwin category fixes.
  ///
  /// iOS fixes a category's buttons when it is registered and cannot correct
  /// them later, so this is the only point where the copy can be supplied. The
  /// labels are the ones [initialize] received; [NotificationActionLabels]
  /// supplies the English fallback, because a raw intent name is protocol
  /// vocabulary and is never user-facing copy.
  ///
  /// Every decision requires the phone to be unlocked: a button pressed on a
  /// locked phone must not answer for the user. The plain tap carries no such
  /// option because it only opens the app.
  static List<DarwinNotificationAction> _approvalActions(
    Map<NotificationActionIntent, String> labels,
  ) {
    return <DarwinNotificationAction>[
      for (final action in DarwinActionCategories.approvalActions)
        DarwinNotificationAction.plain(
          action.id,
          NotificationActionLabels.resolve(labels, action.intent),
          options: const <DarwinNotificationActionOption>{
            DarwinNotificationActionOption.authenticationRequired,
          },
        ),
    ];
  }

  /// Creates every channel this Client owns, before any delivery can reach the
  /// device.
  ///
  /// Android fixes a channel's importance at creation and never raises it again,
  /// so a channel created implicitly by a notification would adopt whatever
  /// that delivery asked for. Creating all of them here at maximum importance is
  /// what makes "every kind is high" true for the life of the installation; the
  /// user may still lower a kind in the system settings, which is their
  /// decision and is never overridden.
  Future<void> _createAndroidChannels() async {
    if (!AppPlatform.isAndroid) return;
    final implementation = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (implementation == null) return;
    for (final channel in MobileNotificationCatalog.channels) {
      final label = _channelLabels[channel.id];
      if (label == null) continue;
      try {
        await implementation.createNotificationChannel(
          AndroidNotificationChannel(
            channel.id,
            label,
            importance: Importance.max,
            playSound: true,
            enableVibration: true,
            showBadge: true,
          ),
        );
      } catch (error) {
        _lastFailure = error.toString();
        _logger.warning('could not create the ${channel.kind.wire} notification channel', error);
      }
    }
  }

  /// The macOS category that presents exactly the actions [request] offers, or
  /// `null` when the request answers no approval.
  @visibleForTesting
  static String? approvalCategoryFor(NotificationPresentationRequest request) {
    if (!request.offersApprovalActions) return null;
    return DarwinActionCategories.categoryFor(request.actions.map((action) => action.id));
  }

  /// Maps a platform response to the Client's interaction shape.
  ///
  /// Pure, so a test can prove the mapping without a channel or a desktop host.
  @visibleForTesting
  static NotificationPlatformResponse responseFrom(NotificationResponse response) {
    return NotificationPlatformResponse(
      payload: response.payload ?? '',
      actionId: response.actionId,
      data: <String, String>{
        for (final entry in response.data.entries) entry.key: entry.value?.toString() ?? '',
      },
    );
  }

  /// Maps the platform's launch details to the Client's interaction shape, or
  /// `null` when this process was not started by a notification interaction.
  @visibleForTesting
  static NotificationPlatformResponse? launchResponseFrom(
    NotificationAppLaunchDetails? details,
  ) {
    if (details == null || !details.didNotificationLaunchApp) return null;
    final response = details.notificationResponse;
    if (response == null) return null;
    return responseFrom(response);
  }

  void _handleResponse(NotificationResponse response) {
    final mapped = responseFrom(response);
    // The Android plugin fallback carries no proof of source, so its action
    // only opens the conversation; approval buttons are never offered there.
    _onResponse?.call(
      _isAndroid ? NotificationPlatformResponse(payload: mapped.payload) : mapped,
    );
  }

  @override
  Future<NotificationPlatformResponse?> readLaunchResponse() async {
    // Only macOS and Windows can report the interaction that started the
    // process; Linux has no launch-time response at all. The caller must still
    // treat a returned interaction as unusable in-memory state.
    if (!_initialized || !(AppPlatform.isMacOS || AppPlatform.isWindows)) return null;
    try {
      return launchResponseFrom(await _plugin.getNotificationAppLaunchDetails());
    } catch (error, stack) {
      _lastFailure = error.toString();
      _logger.warning('could not read the notification launch details', error, stack);
      return null;
    }
  }

  @override
  Future<NotificationPermissionStatus> checkPermission() async {
    if (!isSupported) return NotificationPermissionStatus.unsupported;
    if (_isAndroid || _isIOS || _isMacOS) {
      // Settings and service startup both wait for this read, including fallback.
      return _checkNativePermission().timeout(
        const Duration(seconds: 5),
        onTimeout: () => NotificationPermissionStatus.unavailable,
      );
    }
    if (AppPlatform.isLinux) {
      final implementation = _plugin.resolvePlatformSpecificImplementation<LinuxFlutterLocalNotificationsPlugin>();
      if (implementation == null) return NotificationPermissionStatus.unsupported;
      try {
        // A Linux session without a notification daemon cannot present
        // anything; the D-Bus capability call is the only way to find out.
        await implementation.getCapabilities();
        return NotificationPermissionStatus.granted;
      } catch (error) {
        _lastFailure = error.toString();
        return NotificationPermissionStatus.unavailable;
      }
    }
    // Windows exposes no notification permission; the toast either renders or
    // the user's Focus Assist policy suppresses it.
    return NotificationPermissionStatus.granted;
  }

  Future<NotificationPermissionStatus> _checkNativePermission() async {
    final authorization = await _readNativeAuthorization();
    if (authorization != null) return authorization;
    try {
      if (_isAndroid) {
        final implementation = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        if (implementation == null) return NotificationPermissionStatus.unsupported;
        final enabled = await implementation.areNotificationsEnabled();
        if (enabled == null) return NotificationPermissionStatus.unknown;
        return enabled ? NotificationPermissionStatus.granted : NotificationPermissionStatus.denied;
      }
      final NotificationsEnabledOptions? options;
      if (_isIOS) {
        final implementation = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
        if (implementation == null) return NotificationPermissionStatus.unsupported;
        options = await implementation.checkPermissions();
      } else {
        final implementation = _plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>();
        if (implementation == null) return NotificationPermissionStatus.unsupported;
        options = await implementation.checkPermissions();
      }
      if (options == null) return NotificationPermissionStatus.unknown;
      return options.isEnabled ? NotificationPermissionStatus.granted : NotificationPermissionStatus.denied;
    } catch (error) {
      _lastFailure = error.toString();
      return NotificationPermissionStatus.unavailable;
    }
  }

  /// The native authorization, or `null` when the native answer is missing so
  /// the plugin's answer stays in charge, exactly as before this read existed.
  Future<NotificationPermissionStatus?> _readNativeAuthorization() async {
    try {
      final answer = await _permissionsChannel.invokeMethod<String>(
        'checkNotificationAuthorization',
      );
      return switch (answer) {
        'notDetermined' => NotificationPermissionStatus.unknown,
        'denied' => NotificationPermissionStatus.denied,
        'granted' => NotificationPermissionStatus.granted,
        null => null,
        _ => NotificationPermissionStatus.unavailable,
      };
    } on MissingPluginException {
      return null;
    } catch (error) {
      _lastFailure = error.toString();
      return null;
    }
  }

  @override
  Future<NotificationPermissionStatus> requestPermission() async {
    if (!isSupported) return NotificationPermissionStatus.unsupported;
    if (_isAndroid) {
      final implementation = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (implementation == null) return NotificationPermissionStatus.unsupported;
      try {
        // Android 13 and later ask at runtime; earlier releases answer here
        // without a prompt. Use the direct answer so a refusal never reads back
        // as Android 13+'s pre-prompt `unknown` state.
        final granted = await implementation.requestNotificationsPermission();
        if (granted == true) return NotificationPermissionStatus.granted;
        if (granted == false) return NotificationPermissionStatus.denied;
        return await checkPermission();
      } catch (error) {
        _lastFailure = error.toString();
        return NotificationPermissionStatus.unavailable;
      }
    }
    if (_isIOS) {
      final implementation = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
      if (implementation == null) return NotificationPermissionStatus.unsupported;
      try {
        final granted = await implementation.requestPermissions(
          alert: true,
          sound: true,
          badge: false,
        );
        return granted == true ? NotificationPermissionStatus.granted : NotificationPermissionStatus.denied;
      } catch (error) {
        _lastFailure = error.toString();
        return NotificationPermissionStatus.unavailable;
      }
    }
    if (!_isMacOS) return checkPermission();
    final implementation = _plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>();
    if (implementation == null) return NotificationPermissionStatus.unsupported;
    try {
      final granted = await implementation.requestPermissions(
        alert: true,
        sound: true,
        badge: false,
      );
      return granted == true ? NotificationPermissionStatus.granted : NotificationPermissionStatus.denied;
    } catch (error) {
      _lastFailure = error.toString();
      return NotificationPermissionStatus.unavailable;
    }
  }

  @override
  Future<NotificationAskCopyOutcome?> presentAskCopy(
    NotificationPresentationRequest request,
  ) async {
    if (_isAndroid) return _presentAndroidAskCopy(request);
    final identifier = request.iosIdentifier;
    final envelope = request.nativeEnvelope;
    if (!_isIOS || identifier == null || envelope == null) return null;
    try {
      final answer = await _pushMethodsChannel.invokeMethod<String>(
        'postAskCopy',
        <String, Object?>{
          'identifier': identifier,
          'title': request.title,
          'body': request.body,
          'category': request.iosCategoryId,
          'thread': request.threadId,
          'sound': request.urgency.isInterruptive,
          'envelope': envelope,
        },
      );
      return switch (answer) {
        'posted' => NotificationAskCopyOutcome.posted,
        'cancelled' => NotificationAskCopyOutcome.cancelled,
        'superseded' => NotificationAskCopyOutcome.superseded,
        _ => NotificationAskCopyOutcome.failed,
      };
    } catch (error) {
      _lastFailure = error.toString();
      _logger.fine('native ask copy failed: $error');
      return NotificationAskCopyOutcome.failed;
    }
  }

  /// Posts the Client's copy of an ask under the identity the relay's copy has.
  ///
  /// `flutter_local_notifications` keys tap and action intents by numeric tray
  /// id, so it cannot post a second copy under the relay's id `0` without
  /// retargeting every ask's intents. The bridge builds the copy instead and
  /// returns `posted` or `failed`; a build without the method (or a refused
  /// post) falls back to the plugin presentation.
  Future<NotificationAskCopyOutcome?> _presentAndroidAskCopy(
    NotificationPresentationRequest request,
  ) async {
    final tag = request.tag;
    final envelope = request.nativeEnvelope;
    if (tag == null || envelope == null) return null;
    try {
      final answer = await _pushMethodsChannel.invokeMethod<String>(
        'postAskCopy',
        <String, Object?>{
          'tag': tag,
          'title': request.title,
          'body': request.body,
          'channel_id': request.androidChannelId,
          'group': request.threadId,
          'sound': request.urgency.isInterruptive,
          'actions': <Map<String, String>>[
            for (final action in request.actions)
              <String, String>{'id': action.id, 'label': action.label},
          ],
          'envelope': envelope,
        },
      );
      return answer == 'posted'
          ? NotificationAskCopyOutcome.posted
          : NotificationAskCopyOutcome.failed;
    } on MissingPluginException {
      return null;
    } catch (error) {
      _lastFailure = error.toString();
      _logger.fine('native Android ask copy failed: $error');
      return NotificationAskCopyOutcome.failed;
    }
  }

  @override
  Future<void> removeAskCopies(NotificationAskCopyIdentity identity) async {
    if (!_isIOS) return;
    try {
      await _pushMethodsChannel.invokeMethod<void>('removeAskCopies', <String, Object?>{
        'session_id': identity.sessionId,
        'kind': identity.kind,
        'event_id': identity.eventId,
        'request_id': identity.requestId,
        'device_id': identity.deviceId,
        'allow_whole_session': identity.allowWholeSession,
      });
    } catch (error) {
      _lastFailure = error.toString();
      _logger.fine('could not remove native ask copies: $error');
    }
  }

  @override
  Future<void> show(NotificationPresentationRequest request) async {
    if (!isSupported || !_initialized) {
      throw StateError('notification platform is not initialized');
    }
    await _plugin.show(
      id: request.id,
      title: request.title,
      body: request.body,
      notificationDetails: NotificationDetails(
        android: _androidDetails(request),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBanner: true,
          presentList: true,
          presentSound: request.urgency.isInterruptive,
          threadIdentifier: request.threadId,
          categoryIdentifier: request.iosCategoryId,
        ),
        macOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBanner: true,
          presentList: true,
          presentSound: request.urgency.isInterruptive,
          threadIdentifier: request.threadId,
          categoryIdentifier: request.offersApprovalActions && supportsApprovalActions
              ? approvalCategoryFor(request)
              : null,
        ),
        linux: linuxDetailsFor(request),
        windows: WindowsNotificationDetails(
          duration: request.urgency.isInterruptive
              ? WindowsNotificationDuration.long
              : WindowsNotificationDuration.short,
          actions: <WindowsAction>[
            // Windows is deliberately excluded from approval actions (see the
            // class comment); any action offered here would have to open the
            // session, so no button is presented at all.
            for (final action in request.actions)
              if (supportsApprovalActions) WindowsAction(content: action.label, arguments: action.id),
          ],
        ),
      ),
      payload: request.payload,
    );
  }

  /// The freedesktop presentation of one notification.
  ///
  /// The action array is built per notification rather than registered once, so
  /// the open button is the label the Client resolved for the language in use:
  /// a language change inside a running session reaches the OS button without a
  /// restart. A request that carries no label keeps the copy `initialize`
  /// registered, because a blank button would be worse than a stale one.
  static LinuxNotificationDetails linuxDetailsFor(NotificationPresentationRequest request) {
    return LinuxNotificationDetails(
      urgency: _linuxUrgency(request.urgency),
      icon: ThemeLinuxIcon(linuxIconName),
      defaultActionName: request.openActionLabel,
      actions: <LinuxNotificationAction>[
        for (final action in request.actions) LinuxNotificationAction(key: action.id, label: action.label),
      ],
    );
  }

  /// The Android presentation of one notification.
  ///
  /// The channel is the Client-owned one for the kind, which already exists at
  /// high importance; the delivery repeats the same identity and importance so a
  /// build that somehow reaches `show` before the channel exists still cannot
  /// create a quieter channel than the product default.
  AndroidNotificationDetails _androidDetails(NotificationPresentationRequest request) {
    final channelId = request.androidChannelId;
    final channelName = channelId == null ? null : _channelLabels[channelId];
    return AndroidNotificationDetails(
      channelId ?? request.threadId ?? 'sanad_default_high',
      channelName ?? appDisplayName,
      importance: Importance.max,
      priority: Priority.high,
      playSound: request.urgency.isInterruptive,
      enableVibration: request.urgency.isInterruptive,
      autoCancel: true,
      category: AndroidNotificationCategory.message,
      groupKey: request.threadId,
      tag: request.tag,
    );
  }

  static LinuxNotificationUrgency _linuxUrgency(NotificationUrgency urgency) {
    return switch (urgency) {
      NotificationUrgency.low => LinuxNotificationUrgency.low,
      NotificationUrgency.normal => LinuxNotificationUrgency.normal,
      NotificationUrgency.high || NotificationUrgency.critical => LinuxNotificationUrgency.critical,
    };
  }

  @override
  Future<bool> cancel(int notificationId, {String? tag}) async {
    if (!isSupported || !_initialized) return false;
    try {
      if (_isAndroid && tag != null) {
        // Both copies of an ask share tray id 0; a plugin fallback copy keeps
        // its numeric id. Retiring both by the same tag covers either one.
        await _plugin.cancel(id: DeliveredPushAsk.trayId, tag: tag);
        if (notificationId != DeliveredPushAsk.trayId) {
          await _plugin.cancel(id: notificationId, tag: tag);
        }
        return true;
      }
      await _plugin.cancel(id: notificationId, tag: tag);
      return true;
    } catch (error) {
      _lastFailure = error.toString();
      return false;
    }
  }

  @override
  Future<bool> openSystemSettings() async {
    if (AppPlatform.isIOS) {
      try {
        // iOS exposes the per-app notification pane through the settings URL
        // its own framework publishes, and offers no second permission prompt.
        return await launchUrl(Uri.parse('app-settings:'));
      } catch (error) {
        _lastFailure = error.toString();
        return false;
      }
    }
    if (!AppPlatform.isMacOS) return false;
    final implementation = _plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>();
    if (implementation == null) return false;
    try {
      return await implementation.openAppNotificationSettings() ?? false;
    } catch (error) {
      _lastFailure = error.toString();
      return false;
    }
  }

  @override
  Future<void> dispose() async {
    _onResponse = null;
    _initialized = false;
  }
}

/// A native build pairs its OS adapter with an inert web push client: desktop
/// and mobile never register a browser endpoint.
NotificationPlatformBundle createNotificationBundle() => NotificationPlatformBundle(
  adapter: FlutterLocalNotificationsAdapter(),
  webPush: const UnsupportedWebPushClient(),
  dispose: () async {},
);
