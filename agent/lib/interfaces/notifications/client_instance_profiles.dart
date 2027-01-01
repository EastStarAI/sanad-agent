/// Plan 174 — the Client-side facts the Agent needs to render and target one
/// notification: the interface locale, whether the instance can notify, its
/// notification choices, and its platform family.
///
/// Both routes register here. A local Client sends them in its authenticated
/// `client.hello`; a cloud Client's connection carries no locale today, so an
/// absent value is a supported state rather than an error. Registration is
/// display metadata only: it never grants permission, changes command
/// execution, or authenticates anything.
library;

import 'notification_copy.dart';
import 'notification_kind.dart';
import 'notification_preferences.dart';

/// The device platform the Agent learned for one Client instance.
///
/// Two facts decide it: the interface platform family a Client announces in
/// its hello or authenticated origin, and the coarse client kind. A desktop
/// receives no system push, so an account-wide step cannot ring it a second
/// time; a phone or the web can, so their escalation names the other devices.
enum ClientDevicePlatform {
  desktop,
  phone,
  web,
  unknown;

  /// Whether this device can receive a system push while its app is closed.
  bool get usesSystemPush => this == phone || this == web;

  /// Resolves the platform from any known fact; null when none is recognized.
  static ClientDevicePlatform? tryResolve({
    Object? clientKind,
    Object? platformFamily,
  }) {
    switch (_token(platformFamily)) {
      case 'web':
        return web;
      case 'macos' || 'windows' || 'linux':
        return desktop;
      case 'ios' || 'android':
        return phone;
    }
    switch (_token(clientKind)) {
      case 'web':
        return web;
      case 'desktop':
        return desktop;
      case 'mobile':
        return phone;
    }
    return null;
  }

  static String _token(Object? value) =>
      value?.toString().trim().toLowerCase() ?? '';
}

/// One registered Client instance.
final class ClientInstanceProfile {
  const ClientInstanceProfile({
    required this.clientInstanceId,
    required this.locale,
    required this.canNotify,
    this.notificationPolicy = false,
    this.preferences = ClientNotificationPreferences.productDefault,
    this.platform = ClientDevicePlatform.unknown,
  });

  final String clientInstanceId;

  /// The interface locale copy is rendered in.
  final NotificationLocale locale;

  /// Whether this instance can raise a notification at all.
  ///
  /// An instance that never declared anything is assumed capable: a running
  /// Sanad Client raises its own OS notification on every platform. Only an
  /// explicit `notification_capable: false` (a headless driver client, a build
  /// without notification support) makes the Agent skip the origin step.
  final bool canNotify;

  /// Whether this instance speaks the notification policy reports
  /// (`notification_policy_v1`): per-item seen changes and last-used device.
  final bool notificationPolicy;

  /// The choices this device declared for itself.
  ///
  /// A device that declared nothing holds the product default, which is the
  /// same answer as a device the Agent has never met.
  final ClientNotificationPreferences preferences;

  /// The device platform learned from its hello or authenticated origin.
  final ClientDevicePlatform platform;
}

/// Bounded, in-memory registry of per-instance display facts.
///
/// Keys are the Client-owned instance ids already used by delivery presence,
/// lowercased. Nothing in this registry is persisted or published: a reconnecting
/// Client re-registers, and an unregistered instance renders in the fallback
/// locale.
///
/// Registration is scoped to the connection that announced it, because instance
/// identity outlives one socket: a Client that reconnects, or two Clients that
/// report the same instance id, share one remembered entry. Releasing a
/// connection's claim keeps the facts: a device that disconnected must still be
/// nameable by the 90-second step, and a later hello replaces the facts. Only
/// the bounded capacity evicts an entry.
class ClientInstanceProfiles {
  ClientInstanceProfiles({this.capacity = defaultCapacity}) {
    if (capacity <= 0) {
      throw ArgumentError.value(capacity, 'capacity', 'must be positive');
    }
  }

  static const int defaultCapacity = 512;

  /// Maximum number of remembered instances; the oldest entry is evicted.
  final int capacity;

  final Map<String, ClientInstanceProfile> _profiles = {};

  /// Connections holding each registered instance, keyed by the instance id.
  ///
  /// A connection key is the transport's own socket handle; it is carried only
  /// so [forget] can tell "this socket is gone" from "this instance is gone".
  final Map<String, Set<Object>> _connections = {};

  /// Reads a locale, notification capability, and this device's notification
  /// choices from an authenticated `client.hello` envelope and registers them
  /// for [connectionKey].
  ///
  /// The envelope's top-level `locale` is authoritative. `metadata.locale` and
  /// the cloud `origin_client.locale` shape are accepted as the same value so a
  /// transport that nests display metadata does not lose it. Returns the
  /// registered profile, or `null` when the envelope names no valid instance.
  ClientInstanceProfile? registerFromHello(
    Map<String, dynamic> hello, {
    Object? connectionKey,
  }) {
    final instanceId = hello['client_instance_id'];
    if (instanceId is! String || instanceId.trim().isEmpty) return null;
    final metadata = hello['metadata'];
    final nestedLocale = metadata is Map ? metadata['locale'] : null;
    final nestedClientKind = metadata is Map ? metadata['client_kind'] : null;
    final nestedPlatform = metadata is Map ? metadata['platform_family'] : null;
    return register(
      clientInstanceId: instanceId,
      locale: hello['locale'] ?? nestedLocale,
      clientKind: hello['client_kind'] ?? nestedClientKind,
      platformFamily:
          hello['platform_family'] ??
          nestedPlatform ??
          hello['platform'] ??
          (metadata is Map ? metadata['platform'] : null),
      canNotify:
          hello['notification_capable'] ??
          (metadata is Map ? metadata['notification_capable'] : null),
      notifications:
          hello['notifications'] ??
          (metadata is Map ? metadata['notifications'] : null),
      capabilities:
          hello['capabilities'] ??
          (metadata is Map ? metadata['capabilities'] : null),
      connectionKey: connectionKey,
    );
  }

  /// Registers display facts for [clientInstanceId], keeping previously known
  /// values for the fields [locale], [canNotify], and [notifications] leave
  /// unstated.
  ///
  /// [connectionKey] names the connection that announced the facts, when the
  /// caller has one; it is what lets [forget] release one connection without
  /// erasing an instance another connection still holds. A malformed or
  /// unsupported locale is ignored rather than stored, so the instance keeps a
  /// defined fallback.
  ///
  /// [notifications] is the device's own declaration. An absent or unreadable
  /// value keeps the previous choice, while a well-formed but empty declaration
  /// is a deliberate reset to the product default.
  ClientInstanceProfile? register({
    required String clientInstanceId,
    Object? locale,
    Object? canNotify,
    Object? notifications,
    Object? capabilities,
    Object? clientKind,
    Object? platformFamily,
    Object? connectionKey,
  }) {
    final normalizedId = _normalize(clientInstanceId);
    if (normalizedId == null) return null;
    final previous = _profiles[normalizedId];
    final parsedLocale = NotificationLocale.tryParse(locale);
    final parsedCapability = _parseBool(canNotify);
    final parsedPolicy = _declaresNotificationPolicy(capabilities);
    final parsedPlatform = ClientDevicePlatform.tryResolve(
      clientKind: clientKind,
      platformFamily: platformFamily,
    );
    final profile = ClientInstanceProfile(
      clientInstanceId: normalizedId,
      locale: parsedLocale ?? previous?.locale ?? NotificationLocale.fallback,
      canNotify: parsedCapability ?? previous?.canNotify ?? true,
      notificationPolicy:
          parsedPolicy ?? previous?.notificationPolicy ?? false,
      preferences: ClientNotificationPreferences.tryParse(notifications) ??
          previous?.preferences ??
          ClientNotificationPreferences.productDefault,
      platform:
          parsedPlatform ?? previous?.platform ?? ClientDevicePlatform.unknown,
    );
    _profiles.remove(normalizedId);
    _profiles[normalizedId] = profile;
    if (connectionKey != null) {
      _connections
          .putIfAbsent(normalizedId, () => <Object>{})
          .add(connectionKey);
    }
    while (_profiles.length > capacity) {
      final evicted = _profiles.keys.first;
      _profiles.remove(evicted);
      _connections.remove(evicted);
    }
    return profile;
  }

  /// The registered profile for [clientInstanceId], or `null` when unknown.
  ClientInstanceProfile? profileFor(String? clientInstanceId) {
    final normalizedId = _normalize(clientInstanceId);
    if (normalizedId == null) return null;
    return _profiles[normalizedId];
  }

  /// The copy locale for [clientInstanceId].
  ///
  /// Falls back to [NotificationLocale.fallback] when the instance is unknown
  /// or registered no supported locale.
  NotificationLocale localeFor(String? clientInstanceId) =>
      profileFor(clientInstanceId)?.locale ?? NotificationLocale.fallback;

  /// Whether [clientInstanceId] can raise a notification.
  ///
  /// An unknown instance is assumed capable: the Agent cannot prove otherwise,
  /// and treating an unregistered origin as incapable would turn every first
  /// ask into an immediate account-wide fan-out.
  bool canNotify(String? clientInstanceId) =>
      profileFor(clientInstanceId)?.canNotify ?? true;

  /// Whether [clientInstanceId] declared the notification policy reports.
  bool supportsNotificationPolicy(String? clientInstanceId) =>
      profileFor(clientInstanceId)?.notificationPolicy ?? false;

  /// Every registered instance that declared the notification policy reports.
  List<String> get policyCapableInstanceIds => [
    for (final entry in _profiles.entries)
      if (entry.value.notificationPolicy) entry.key,
  ]..sort();

  /// Every registered instance, whether or not it declared the policy reports.
  ///
  /// The registry is in memory only: an instance is known after it announced
  /// itself or sent a policy report and stays remembered after its last
  /// connection closes, until the bounded capacity evicts it. A named step can
  /// address only these instances.
  List<String> get registeredInstanceIds => _profiles.keys.toList()
    ..sort();

  /// The device platform remembered for [clientInstanceId]; unknown when the
  /// instance was never seen or announced no recognizable platform.
  ClientDevicePlatform platformFor(String? clientInstanceId) =>
      profileFor(clientInstanceId)?.platform ?? ClientDevicePlatform.unknown;

  /// Replaces the remembered platform of a known instance with newer origin
  /// facts. Returns false for an unknown instance or an unrecognized fact, so
  /// an origin fact never invents a device the Agent has not met.
  bool rememberPlatform(
    String? clientInstanceId, {
    Object? clientKind,
    Object? platformFamily,
  }) {
    final parsed = ClientDevicePlatform.tryResolve(
      clientKind: clientKind,
      platformFamily: platformFamily,
    );
    if (parsed == null) return false;
    final id = _normalize(clientInstanceId);
    if (id == null) return false;
    final previous = _profiles[id];
    if (previous == null) return false;
    _profiles.remove(id);
    _profiles[id] = ClientInstanceProfile(
      clientInstanceId: id,
      locale: previous.locale,
      canNotify: previous.canNotify,
      notificationPolicy: previous.notificationPolicy,
      preferences: previous.preferences,
      platform: parsed,
    );
    return true;
  }

  /// Records that [clientInstanceId] sent a policy report or capability, so
  /// the Agent knows it speaks the report path even when the registration
  /// envelope did not carry a capabilities list.
  bool markNotificationPolicyCapable(String? clientInstanceId) {
    final id = _normalize(clientInstanceId);
    if (id == null) return false;
    final previous = _profiles[id];
    if (previous?.notificationPolicy == true) return true;
    _profiles.remove(id);
    _profiles[id] = ClientInstanceProfile(
      clientInstanceId: id,
      locale: previous?.locale ?? NotificationLocale.fallback,
      canNotify: previous?.canNotify ?? true,
      notificationPolicy: true,
      preferences:
          previous?.preferences ?? ClientNotificationPreferences.productDefault,
      platform: previous?.platform ?? ClientDevicePlatform.unknown,
    );
    while (_profiles.length > capacity) {
      final evicted = _profiles.keys.first;
      if (evicted == id) break;
      _profiles.remove(evicted);
      _connections.remove(evicted);
    }
    return true;
  }

  static bool? _declaresNotificationPolicy(Object? capabilities) {
    if (capabilities == null) return null;
    if (capabilities is List) {
      return capabilities.any(
        (value) => value?.toString().trim() == 'notification_policy_v1',
      );
    }
    if (capabilities is Map) {
      final value = capabilities['notification_policy_v1'];
      if (value is bool) return value;
      if (value != null) return true;
    }
    return null;
  }

  /// Whether [clientInstanceId] wants a notification of [kind].
  ///
  /// An unregistered instance gets the product default: enabled for the five
  /// standard kinds and off for [NotificationKind.backgroundTaskDone]. An older
  /// Client that never declared a choice keeps that same product default.
  bool allows(
    String? clientInstanceId,
    NotificationKind kind,
  ) =>
      profileFor(clientInstanceId)?.preferences.allowsKind(kind) ??
      kind.isEnabledByDefault;

  /// Whether [clientInstanceId] explicitly opted into a default-off [kind].
  ///
  /// Only a registered, notifiable device whose own declaration turns this
  /// kind on qualifies. An unregistered, older, or defaulted device never does.
  bool explicitlyOptedIn(String? clientInstanceId, NotificationKind kind) {
    final profile = profileFor(clientInstanceId);
    if (profile == null || !profile.canNotify) return false;
    return profile.preferences.enabled &&
        profile.preferences.enabledKinds.contains(kind.value) &&
        !profile.preferences.mutedKinds.contains(kind.value);
  }

  /// Every registered, notifiable instance that explicitly opted into [kind].
  List<String> explicitlyOptedInInstances(NotificationKind kind) => [
    for (final entry in _profiles.entries)
      if (explicitlyOptedIn(entry.key, kind)) entry.key,
  ]..sort();

  /// The urgency to dispatch [kind] to [clientInstanceId] with.
  ///
  /// The Agent's own decision is the ceiling for a device with no declaration,
  /// and a declared preference can only lower it.
  NotificationUrgency urgencyFor(
    String? clientInstanceId,
    NotificationKind kind,
    NotificationUrgency fromAgent,
  ) {
    final profile = profileFor(clientInstanceId);
    if (profile == null) return fromAgent;
    return profile.preferences.urgencyFor(kind, fromAgent);
  }

  /// Releases the connection claim held for [clientInstanceId].
  ///
  /// When [connectionKey] is supplied, only that connection's claim is
  /// released. The remembered facts survive a disconnect on purpose: the
  /// 90-second step must still be able to name a device whose app is closed.
  /// A later hello replaces them, and only the bounded capacity evicts an entry.
  void forget(String? clientInstanceId, {Object? connectionKey}) {
    final normalizedId = _normalize(clientInstanceId);
    if (normalizedId == null) return;
    final holders = _connections[normalizedId];
    if (holders == null) return;
    if (connectionKey != null) holders.remove(connectionKey);
    if (holders.isEmpty) _connections.remove(normalizedId);
  }

  static String? _normalize(String? value) {
    final normalized = value?.trim().toLowerCase() ?? '';
    if (normalized.isEmpty || normalized.length > 64) return null;
    return normalized;
  }

  static bool? _parseBool(Object? value) {
    if (value is bool) return value;
    if (value == null) return null;
    final normalized = value.toString().trim().toLowerCase();
    if (normalized == 'true') return true;
    if (normalized == 'false') return false;
    return null;
  }
}
