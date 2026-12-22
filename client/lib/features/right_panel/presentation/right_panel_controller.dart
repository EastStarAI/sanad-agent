import 'package:flutter/foundation.dart';

import '../domain/right_panel_tab.dart';

/// In-memory tab state of the right panel for one device and conversation.
///
/// One instance sits above both presentations (docked host and phone sheet) so
/// swapping the presentation on resize keeps the open intent, the tabs and the
/// selection. It owns no Agent data and starts no requests.
class RightPanelController extends ChangeNotifier {
  final List<RightPanelTab> _tabs = <RightPanelTab>[];
  String _deviceId = '';
  String _sessionId = '';
  String? _activeTabId;
  bool _isOpen = false;

  List<RightPanelTab> get tabs => List<RightPanelTab>.unmodifiable(_tabs);

  String? get activeTabId => _activeTabId;

  RightPanelTab? get activeTab {
    for (final tab in _tabs) {
      if (tab.id == _activeTabId) return tab;
    }
    return null;
  }

  /// Whether the panel is presented; a dismissed panel keeps its tabs.
  bool get isOpen => _isOpen;

  /// Binds the panel to the conversation it belongs to.
  ///
  /// Called from build. A changed device or conversation silently resets the
  /// panel to closed because its state is per conversation: the subtree builds
  /// from the cleared controller in the same frame, so no notification is
  /// needed (and notifying during build would be illegal).
  bool bind({required String? deviceId, required String? sessionId}) {
    final device = deviceId ?? '';
    final session = sessionId ?? '';
    if (device == _deviceId && session == _sessionId) return false;
    _deviceId = device;
    _sessionId = session;
    _tabs.clear();
    _activeTabId = null;
    _isOpen = false;
    return true;
  }

  /// Opens [tab] and activates it; an already open tab is only activated.
  void open(RightPanelTab tab) {
    final index = _tabs.indexOf(tab);
    if (index >= 0) {
      _activeTabId = _tabs[index].id;
    } else {
      _tabs.add(tab);
      _activeTabId = tab.id;
    }
    _isOpen = true;
    notifyListeners();
  }

  void activate(String id) {
    if (_activeTabId == id || !_tabs.any((tab) => tab.id == id)) return;
    _activeTabId = id;
    notifyListeners();
  }

  /// Closes one tab. Closing the last tab closes the panel; closing the active
  /// tab activates its neighbour so the panel is never left without a body.
  void close(String id) {
    final index = _tabs.indexWhere((tab) => tab.id == id);
    if (index < 0) return;
    final wasActive = _activeTabId == id;
    _tabs.removeAt(index);
    if (wasActive) {
      if (_tabs.isEmpty) {
        _activeTabId = null;
        _isOpen = false;
      } else {
        _activeTabId = _tabs[index < _tabs.length ? index : _tabs.length - 1].id;
      }
    }
    notifyListeners();
  }

  /// Closes the panel while keeping its tabs, so a dismiss never loses them.
  void dismiss() {
    if (!_isOpen) return;
    _isOpen = false;
    notifyListeners();
  }

  /// Whether the active tab is a file tab, the only kind a dismiss intent
  /// closes before dismissing the panel.
  bool get canCloseActiveFileTab => activeTab?.kind == RightPanelTabKind.file;

  bool get hasAnotherFileTab =>
      _tabs.where((tab) => tab.kind == RightPanelTabKind.file).length > 1;

  /// Closes the active file tab. Returns false when the active tab is not one.
  bool closeActiveFileTab() {
    final active = activeTab;
    if (active == null || active.kind != RightPanelTabKind.file) return false;
    close(active.id);
    return true;
  }
}
