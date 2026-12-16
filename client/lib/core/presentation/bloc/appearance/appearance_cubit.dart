import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'appearance_state.dart';

class AppearanceCubit extends Cubit<AppearanceState> {
  static const String _themeStyleKey = 'appearance_theme_style';
  static const String _primaryColorKey = 'appearance_primary_color';
  static const String _fontFamilyKey = 'appearance_font_family';
  static const String _fontSizeScaleKey = 'appearance_font_size_scale';
  static const String _backgroundOptionKey = 'appearance_background_option';

  static const String _lastActiveThemeStyleKey = 'appearance_last_active_theme_style';
  static const String _lastActivePrimaryColorKey = 'appearance_last_active_primary_color';
  static const String _lastActiveFontFamilyKey = 'appearance_last_active_font_family';
  static const String _lastActiveFontSizeScaleKey = 'appearance_last_active_font_size_scale';
  static const String _lastActiveBackgroundOptionKey = 'appearance_last_active_background_option';

  String? _activeDeviceId;
  DeviceConfig? _activeAgent;
  String? _appearanceDeviceId;
  bool _appearanceDeviceOnline = false;
  DeviceConnectionCoordinator? _connectionCoordinator;
  final List<StreamSubscription> _socketSubscriptions = [];
  int _stateRevision = 0;
  int _episodeToken = 0;
  bool _appearancePullDispatched = false;
  Future<void>? _appearancePullAdmission;

  AppearanceCubit(super.initialState, {DeviceConnectionCoordinator? connectionCoordinator})
      : _connectionCoordinator = connectionCoordinator {
    if (connectionCoordinator != null) {
      _listenToSocketEvents();
    }
  }

  String? get activeDeviceId => _activeDeviceId;
  DeviceConfig? get activeAgent => _activeAgent;

  void bindConnectionCoordinator(DeviceConnectionCoordinator coordinator) {
    _connectionCoordinator = coordinator;
    _listenToSocketEvents();
  }

  void _listenToSocketEvents() {
    for (final sub in _socketSubscriptions) {
      unawaited(sub.cancel());
    }
    _socketSubscriptions.clear();

    final coordinator = _connectionCoordinator;
    if (coordinator == null) return;

    for (final stream in coordinator.eventStreams) {
      _socketSubscriptions.add(stream.listen(_handleSocketEvent));
    }
  }

  static Future<void> _persistLastActiveAppearance(AppearanceState state) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastActiveThemeStyleKey, state.themeStyle.id);
    await prefs.setString(_lastActivePrimaryColorKey, state.primaryColor.id);
    await prefs.setString(_lastActiveFontFamilyKey, state.fontFamily.id);
    await prefs.setString(_lastActiveFontSizeScaleKey, state.fontSizeScale.id);
    await prefs.setString(_lastActiveBackgroundOptionKey, state.backgroundOption.id);
  }

  void _handleSocketEvent(Map<String, dynamic> event) {
    final messageType = event['message_type'] ?? event['event'] ?? event['type'];
    if (messageType == 'appearance_snapshot' || messageType == 'appearance_updated') {
      final payload = event['payload'];
      if (payload is Map) {
        final rawAppearance = payload['appearance'] ?? payload;
        if (rawAppearance is Map) {
          final deviceId = event['device_id'] as String? ?? _activeDeviceId;
          final hardwareId = event['hardware_id'] as String?;
          final matchesActive = (deviceId != null &&
                  (_activeDeviceId == deviceId || _activeAgent?.representsDeviceId(deviceId) == true)) ||
              (hardwareId != null &&
                  (_activeDeviceId == hardwareId ||
                      _activeAgent?.representsDeviceId(hardwareId) == true ||
                      _activeAgent?.hardwareId == hardwareId));
          if (matchesActive) {
            final next = AppearanceState.fromJson(Map<String, dynamic>.from(rawAppearance));
            if (next != state) {
              unawaited(_persistStateLocally(next, deviceId: deviceId ?? _activeDeviceId));
              unawaited(_persistLastActiveAppearance(next));
              _emitState(next);
            }
          }
        }
      }
    }
  }

  static String _key(String prefix, String? deviceId) =>
      deviceId != null && deviceId.isNotEmpty ? '${prefix}_$deviceId' : prefix;

  void _emitState(AppearanceState nextState) {
    if (isClosed) return;
    _stateRevision++;
    emit(nextState);
  }

  bool _isCurrentActivation(DeviceConfig agent, int expectedRevision) =>
      !isClosed &&
      _activeDeviceId == agent.id &&
      _appearanceDeviceId == agent.id &&
      _stateRevision == expectedRevision;

  bool _isStillActiveDevice(DeviceConfig agent) =>
      !isClosed && _activeDeviceId == agent.id && _appearanceDeviceId == agent.id;

  Future<void> setActiveAgent(DeviceConfig agent, {Map<String, dynamic>? remoteAppearance}) async {
    final isNewDevice = _appearanceDeviceId != agent.id;
    final wasOnline = _appearanceDeviceOnline;
    final cameOnline = !isNewDevice && !wasOnline && agent.isOnline;
    final wentOffline = !isNewDevice && wasOnline && !agent.isOnline;

    _activeDeviceId = agent.id;
    _activeAgent = agent;
    if (isNewDevice || cameOnline || wentOffline) {
      _appearanceDeviceId = agent.id;
      _appearanceDeviceOnline = agent.isOnline;
      _episodeToken++;
      _appearancePullDispatched = false;
      _appearancePullAdmission = null;
    } else {
      _appearanceDeviceOnline = agent.isOnline;
    }

    if (isNewDevice || cameOnline) {
      final revision = _stateRevision;
      if (remoteAppearance != null && remoteAppearance.isNotEmpty) {
        final remoteState = AppearanceState.fromJson(remoteAppearance);
        await _persistStateLocally(remoteState, deviceId: agent.id);
        if (_isCurrentActivation(agent, revision)) {
          unawaited(_persistLastActiveAppearance(remoteState));
          _emitState(remoteState);
        }
      } else {
        // Load from device-scoped local cache, falling back to default appearance
        final cached = await getSavedAppearance(
          deviceId: agent.id,
          fallbackDeviceId: agent.cloudDeviceId,
        );
        if (_isCurrentActivation(agent, revision)) {
          unawaited(_persistLastActiveAppearance(cached));
          _emitState(cached);
        }
      }
      if (!_isStillActiveDevice(agent)) return;
    }

    if (agent.isOnline || isNewDevice) {
      await _admitAppearancePull(agent, _episodeToken);
    }
  }

  Future<void> onCapabilitiesReceived(String deviceId, Map<String, dynamic>? remoteAppearance) async {
    if (remoteAppearance == null || remoteAppearance.isEmpty) return;
    bool matchesActive() =>
        _activeDeviceId == deviceId || _activeAgent?.representsDeviceId(deviceId) == true;
    if (!matchesActive()) return;

    final remoteState = AppearanceState.fromJson(remoteAppearance);
    if (remoteState == state) return;
    final revision = _stateRevision;
    await _persistStateLocally(remoteState, deviceId: deviceId);
    if (isClosed || !matchesActive() || revision != _stateRevision || remoteState == state) return;
    unawaited(_persistLastActiveAppearance(remoteState));
    _emitState(remoteState);
  }

  Future<void> updateThemeStyle(AppThemeStyle style) async {
    final updated = state.copyWith(themeStyle: style);
    await _applyAndSync(updated);
  }

  Future<void> updatePrimaryColor(AppPrimaryColor color) async {
    final updated = state.copyWith(primaryColor: color);
    await _applyAndSync(updated);
  }

  Future<void> updateFontFamily(AppFontFamily family) async {
    final updated = state.copyWith(fontFamily: family);
    await _applyAndSync(updated);
  }

  Future<void> updateFontSizeScale(AppFontSizeScale scale) async {
    final updated = state.copyWith(fontSizeScale: scale);
    await _applyAndSync(updated);
  }

  Future<void> updateBackgroundOption(AppBackgroundOption option) async {
    final updated = state.copyWith(backgroundOption: option);
    await _applyAndSync(updated);
  }

  Future<void> importAppearance(Map<String, dynamic> json) async {
    final imported = AppearanceState.fromJson(json);
    await _applyAndSync(imported);
  }

  Future<void> _applyAndSync(AppearanceState nextState) async {
    await _persistStateLocally(nextState, deviceId: _activeDeviceId);
    unawaited(_persistLastActiveAppearance(nextState));
    _emitState(nextState);
    final agent = _activeAgent;
    if (agent != null) {
      unawaited(_syncAppearanceToAgent(agent, nextState));
    }
  }

  Future<void> _persistStateLocally(AppearanceState appearance, {String? deviceId}) async {
    final prefs = await SharedPreferences.getInstance();
    if (deviceId != null && deviceId.isNotEmpty) {
      await prefs.setString(_key(_themeStyleKey, deviceId), appearance.themeStyle.id);
      await prefs.setString(_key(_primaryColorKey, deviceId), appearance.primaryColor.id);
      await prefs.setString(_key(_fontFamilyKey, deviceId), appearance.fontFamily.id);
      await prefs.setString(_key(_fontSizeScaleKey, deviceId), appearance.fontSizeScale.id);
      await prefs.setString(_key(_backgroundOptionKey, deviceId), appearance.backgroundOption.id);

      final fallbackId = _activeAgent?.cloudDeviceId;
      if (fallbackId != null && fallbackId.isNotEmpty && fallbackId != deviceId) {
        await prefs.setString(_key(_themeStyleKey, fallbackId), appearance.themeStyle.id);
        await prefs.setString(_key(_primaryColorKey, fallbackId), appearance.primaryColor.id);
        await prefs.setString(_key(_fontFamilyKey, fallbackId), appearance.fontFamily.id);
        await prefs.setString(_key(_fontSizeScaleKey, fallbackId), appearance.fontSizeScale.id);
        await prefs.setString(_key(_backgroundOptionKey, fallbackId), appearance.backgroundOption.id);
      }

      final activeId = _activeDeviceId;
      if (activeId != null && activeId.isNotEmpty && activeId != deviceId && activeId != fallbackId) {
        await prefs.setString(_key(_themeStyleKey, activeId), appearance.themeStyle.id);
        await prefs.setString(_key(_primaryColorKey, activeId), appearance.primaryColor.id);
        await prefs.setString(_key(_fontFamilyKey, activeId), appearance.fontFamily.id);
        await prefs.setString(_key(_fontSizeScaleKey, activeId), appearance.fontSizeScale.id);
        await prefs.setString(_key(_backgroundOptionKey, activeId), appearance.backgroundOption.id);
      }
    } else {
      // Global fallback only (cold start before any device is selected)
      await prefs.setString(_themeStyleKey, appearance.themeStyle.id);
      await prefs.setString(_primaryColorKey, appearance.primaryColor.id);
      await prefs.setString(_fontFamilyKey, appearance.fontFamily.id);
      await prefs.setString(_fontSizeScaleKey, appearance.fontSizeScale.id);
      await prefs.setString(_backgroundOptionKey, appearance.backgroundOption.id);
      await prefs.setInt('theme_mode', appearance.themeStyle.themeMode.index);
    }
  }

  Future<void> _syncAppearanceToAgent(DeviceConfig agent, AppearanceState appearance) async {
    final coordinator = _connectionCoordinator;
    if (coordinator == null) return;
    try {
      final endpoint = await coordinator.ensureConnectedEndpointForAgent(agent);
      if (endpoint.socketService.isConnected) {
        endpoint.socketService.sendDeviceCommand(
          deviceId: endpoint.protocolDeviceId,
          command: 'update_appearance',
          payload: {
            'appearance': appearance.toJson(),
          },
        );
      }
    } catch (_) {
      // Best-effort remote synchronization
    }
  }

  Future<void> _admitAppearancePull(DeviceConfig agent, int episodeToken) {
    if (episodeToken != _episodeToken || _appearancePullDispatched) {
      return Future<void>.value();
    }
    final pending = _appearancePullAdmission;
    if (pending != null) return pending;
    final admission = _fetchAppearanceFromAgent(agent, episodeToken);
    _appearancePullAdmission = admission;
    return admission.whenComplete(() {
      if (identical(_appearancePullAdmission, admission)) {
        _appearancePullAdmission = null;
      }
    });
  }

  Future<void> _fetchAppearanceFromAgent(DeviceConfig agent, int episodeToken) async {
    final coordinator = _connectionCoordinator;
    if (coordinator == null) return;
    try {
      final endpoint = await coordinator.ensureConnectedEndpointForAgent(agent);
      if (isClosed || episodeToken != _episodeToken || _appearancePullDispatched) return;
      if (endpoint.socketService.isConnected) {
        endpoint.socketService.sendDeviceCommand(
          deviceId: endpoint.protocolDeviceId,
          command: 'get_appearance',
          payload: {},
        );
        if (episodeToken == _episodeToken) {
          _appearancePullDispatched = true;
        }
      }
    } catch (_) {
      // Best-effort remote fetch
    }
  }

  static Future<AppearanceState> getSavedAppearance({
    String? deviceId,
    String? fallbackDeviceId,
  }) async {
    final prefs = await SharedPreferences.getInstance();

    if (deviceId != null && deviceId.isNotEmpty) {
      String? themeStyleId = prefs.getString(_key(_themeStyleKey, deviceId));
      String? primaryColorId = prefs.getString(_key(_primaryColorKey, deviceId));
      String? fontFamilyId = prefs.getString(_key(_fontFamilyKey, deviceId));
      String? fontSizeScaleId = prefs.getString(_key(_fontSizeScaleKey, deviceId));
      String? backgroundOptionId = prefs.getString(_key(_backgroundOptionKey, deviceId));

      if (themeStyleId == null && fallbackDeviceId != null && fallbackDeviceId.isNotEmpty) {
        themeStyleId = prefs.getString(_key(_themeStyleKey, fallbackDeviceId));
        primaryColorId ??= prefs.getString(_key(_primaryColorKey, fallbackDeviceId));
        fontFamilyId ??= prefs.getString(_key(_fontFamilyKey, fallbackDeviceId));
        fontSizeScaleId ??= prefs.getString(_key(_fontSizeScaleKey, fallbackDeviceId));
        backgroundOptionId ??= prefs.getString(_key(_backgroundOptionKey, fallbackDeviceId));
      }

      // If this device has no saved preferences, strictly return initial defaults!
      // NEVER fall back to global keys or legacy theme_mode when querying a specific device.
      return AppearanceState(
        themeStyle: themeStyleId != null ? AppThemeStyle.fromId(themeStyleId) : AppThemeStyle.dark,
        primaryColor: AppPrimaryColor.fromId(primaryColorId),
        fontFamily: AppFontFamily.fromId(fontFamilyId),
        fontSizeScale: AppFontSizeScale.fromId(fontSizeScaleId),
        backgroundOption: AppBackgroundOption.fromId(backgroundOptionId),
      );
    }

    // When deviceId == null (app cold start before any device is selected):
    // 1. First, check if the previously active agent has a saved appearance:
    final activeDeviceId = prefs.getString('active_agent_id');
    if (activeDeviceId != null && activeDeviceId.isNotEmpty) {
      final themeStyleId = prefs.getString(_key(_themeStyleKey, activeDeviceId));
      if (themeStyleId != null) {
        return getSavedAppearance(deviceId: activeDeviceId);
      }
    }

    // 2. Otherwise, check the last active appearance that was displayed before closing:
    final lastThemeStyleId = prefs.getString(_lastActiveThemeStyleKey);
    if (lastThemeStyleId != null) {
      final lastPrimaryColorId = prefs.getString(_lastActivePrimaryColorKey);
      final lastFontFamilyId = prefs.getString(_lastActiveFontFamilyKey);
      final lastFontSizeScaleId = prefs.getString(_lastActiveFontSizeScaleKey);
      final lastBackgroundOptionId = prefs.getString(_lastActiveBackgroundOptionKey);

      return AppearanceState(
        themeStyle: AppThemeStyle.fromId(lastThemeStyleId),
        primaryColor: AppPrimaryColor.fromId(lastPrimaryColorId),
        fontFamily: AppFontFamily.fromId(lastFontFamilyId),
        fontSizeScale: AppFontSizeScale.fromId(lastFontSizeScaleId),
        backgroundOption: AppBackgroundOption.fromId(lastBackgroundOptionId),
      );
    }

    // 3. Fallback to clean initial default (Dark theme, default blue, system font, no wallpaper)
    return const AppearanceState();
  }

  @override
  Future<void> close() async {
    for (final sub in _socketSubscriptions) {
      await sub.cancel();
    }
    _socketSubscriptions.clear();
    return super.close();
  }
}
