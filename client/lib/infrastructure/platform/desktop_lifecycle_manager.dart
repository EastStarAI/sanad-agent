import 'dart:async';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/infrastructure/platform/window_manager_service.dart';
import 'package:window_manager/window_manager.dart';

abstract class DesktopWindowManagerAdapter {
  Future<void> hide();
  Future<void> show();
  Future<void> focus();
  Future<void> setPreventClose(bool prevent);
  Future<void> destroy();
}

class DefaultDesktopWindowManagerAdapter implements DesktopWindowManagerAdapter {
  const DefaultDesktopWindowManagerAdapter();

  @override
  Future<void> hide() => WindowManagerService.hide();

  @override
  Future<void> show() => WindowManagerService.show();

  @override
  Future<void> focus() => WindowManagerService.focus();

  @override
  Future<void> setPreventClose(bool prevent) => windowManager.setPreventClose(prevent);

  @override
  Future<void> destroy() => WindowManagerService.closeOrDestroy();
}

/// Coordinates desktop application lifecycle (hide to background, restore, and explicit quit).
class DesktopLifecycleManager with WidgetsBindingObserver {
  static final _logger = Logger('DesktopLifecycleManager');

  final DesktopWindowManagerAdapter _windowAdapter;
  final Future<void> Function()? _onDisposeTray;
  final Future<void> Function()? _onStopCliHost;
  final Future<void> Function()? _onFlushCache;
  final void Function()? _onDisposeAppState;
  final void Function()? _onExitProcess;

  bool _isQuitting = false;
  bool _isWindowHidden = false;
  final StreamController<bool> _windowVisibility = StreamController<bool>.broadcast();

  DesktopLifecycleManager({
    DesktopWindowManagerAdapter windowAdapter = const DefaultDesktopWindowManagerAdapter(),
    Future<void> Function()? onDisposeTray,
    Future<void> Function()? onStopCliHost,
    Future<void> Function()? onFlushCache,
    void Function()? onDisposeAppState,
    void Function()? onExitProcess,
  })  : _windowAdapter = windowAdapter,
        _onDisposeTray = onDisposeTray,
        _onStopCliHost = onStopCliHost,
        _onFlushCache = onFlushCache,
        _onDisposeAppState = onDisposeAppState,
        _onExitProcess = onExitProcess;

  bool get isQuitting => _isQuitting;

  bool get isWindowHidden => _isWindowHidden;

  /// Whether the window is currently presented.
  ///
  /// This is the Client's own deterministic record: it flips exactly when
  /// [hideWindow] or [showWindow] runs, so it does not depend on the platform
  /// emitting a lifecycle transition for a tray hide or a restore.
  bool get isWindowVisible => !_isWindowHidden;

  /// Emits [isWindowVisible] whenever a hide or a show changes it.
  ///
  /// Notification presence consumes this instead of inferring visibility from
  /// [AppLifecycleState], which desktop platforms do not update on every hide
  /// the app itself performs.
  Stream<bool> get windowVisibilityChanges => _windowVisibility.stream;

  Future<void> hideWindow() async {
    _setWindowHidden(true);
    _logger.info('Hiding desktop window to background');
    await _windowAdapter.hide();
  }

  Future<void> showWindow() async {
    _setWindowHidden(false);
    _logger.info('Restoring desktop window from background');
    await _windowAdapter.show();
    await _windowAdapter.focus();
  }

  void _setWindowHidden(bool hidden) {
    if (_isWindowHidden == hidden) return;
    _isWindowHidden = hidden;
    if (!_windowVisibility.isClosed) _windowVisibility.add(!hidden);
  }

  /// Releases the visibility stream. Used by tests and by a re-initialization;
  /// the app-scoped instance lives until the process exits.
  void dispose() {
    unawaited(_windowVisibility.close());
  }

  /// Background desktop operation is uniform across macOS, Windows, and Linux:
  /// closing the window hides it and keeps sockets, the Agent, and the Client CLI
  /// endpoint alive until the user picks `Quit`.
  Future<void> handleWindowClose() async {
    if (_isQuitting) {
      // An explicit quit already released the close guard and destroys the
      // window itself; never hide while shutting down.
      return;
    }
    _logger.info('Desktop window close intercepted: hiding window without disposing state or sockets');
    await hideWindow();
  }

  /// Native desktop runners forward reopen requests to this owner: macOS Dock
  /// clicks and Finder/Spotlight opens, plus Windows repeated launches whose
  /// single-instance guard signals the running window. The window is restored
  /// through the same Show path the tray item uses instead of being shown by a
  /// native runner, so visibility keeps one authority.
  Future<void> handleReopenRequest() async {
    if (_isQuitting) return;
    await showWindow();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    _logger.info('Platform exit requested: performing explicit quit');
    await quit();
    return AppExitResponse.exit;
  }

  Future<void> quit() async {
    if (_isQuitting) return;
    // Nothing is presented once the process is quitting, and the flag must not
    // outlive the window it describes.
    _setWindowHidden(true);
    _isQuitting = true;
    _logger.info('Explicit quit initiated: executing deterministic shutdown');

    try {
      if (_onDisposeTray != null) {
        await _onDisposeTray();
      }
    } catch (e, st) {
      _logger.warning('Failed to dispose tray during quit', e, st);
    }

    try {
      if (_onStopCliHost != null) {
        await _onStopCliHost();
      }
    } catch (e, st) {
      _logger.warning('Failed to stop ClientCliHost during quit', e, st);
    }

    try {
      if (_onFlushCache != null) {
        await _onFlushCache();
      }
    } catch (e, st) {
      _logger.warning('Failed to flush conversation cache during quit', e, st);
    }

    try {
      _onDisposeAppState?.call();
    } catch (e, st) {
      _logger.warning('Failed to dispose AppState during quit', e, st);
    }

    try {
      await _windowAdapter.setPreventClose(false);
      await _windowAdapter.destroy();
    } catch (e, st) {
      _logger.warning('Failed to destroy window during quit', e, st);
    }

    _onExitProcess?.call();
  }
}
