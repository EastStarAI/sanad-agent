import 'package:flutter/foundation.dart';

import '../domain/right_panel_tab.dart';
import 'right_panel_widths.dart';

typedef _ConversationPanelState = ({
  List<RightPanelTab> tabs,
  RightPanelTab? activeTab,
  bool isOpen,
});

/// In-memory state of the right panel: per-conversation tab states keyed by
/// device and conversation plus the docked width, which belongs to the session
/// and survives conversation switches.
///
/// One instance sits above both presentations (docked host and phone sheet)
/// and above routes so rebuilds, route changes, and resizing keep open intent,
/// tabs, and selection until app restart. It owns no Agent data and starts no
/// requests.
class RightPanelController extends ChangeNotifier {
  final Map<(String, String), _ConversationPanelState> _states = <(String, String), _ConversationPanelState>{};
  final List<RightPanelTab> _tabs = <RightPanelTab>[];
  String _deviceId = '';
  String _sessionId = '';
  RightPanelTab? _activeTab;
  bool _isOpen = false;
  double _width = RightPanelWidths.preferred;

  /// The owner's docked width, kept for the session but never persisted: a
  /// restart starts from [RightPanelWidths.preferred] again.
  double get width => _width;

  /// Records a new docked width inside the panel's own 320-380 range. The
  /// conversation budget is applied by the workspace, which knows its width.
  void setWidth(double width) {
    final next = width.clamp(RightPanelWidths.minimum, RightPanelWidths.preferred).toDouble();
    if (next == _width) return;
    _width = next;
    notifyListeners();
  }

  List<RightPanelTab> get tabs => List<RightPanelTab>.unmodifiable(_tabs);

  RightPanelTab? get activeTab => _activeTab;

  /// Whether the panel is presented; a dismissed panel keeps its tabs.
  bool get isOpen => _isOpen;

  /// Binds the panel to the conversation it belongs to.
  ///
  /// Called from build. Saves the outgoing conversation's state in memory and
  /// restores the incoming conversation's state silently: the subtree builds
  /// from the restored controller in the same frame, so no notification is
  /// needed (and notifying during build would be illegal).
  bool bind({required String? deviceId, required String? sessionId}) {
    final device = deviceId ?? '';
    final session = sessionId ?? '';
    if (device == _deviceId && session == _sessionId) return false;
    if (_deviceId.isNotEmpty || _sessionId.isNotEmpty) {
      _states[(_deviceId, _sessionId)] = (
        tabs: List<RightPanelTab>.of(_tabs),
        activeTab: _activeTab,
        isOpen: _isOpen,
      );
    }
    _deviceId = device;
    _sessionId = session;
    final saved = _states[(device, session)];
    _tabs
      ..clear()
      ..addAll(saved?.tabs ?? const <RightPanelTab>[]);
    _activeTab = saved?.activeTab;
    _isOpen = saved?.isOpen ?? false;
    return true;
  }

  /// Opens [tab] and activates it; an already open tab is only activated.
  void open(RightPanelTab tab) {
    if (!_tabs.contains(tab)) _tabs.add(tab);
    _activeTab = tab;
    _isOpen = true;
    notifyListeners();
  }

  void activate(RightPanelTab tab) {
    if (_activeTab == tab || !_tabs.contains(tab)) return;
    _activeTab = tab;
    notifyListeners();
  }

  /// Closes one tab. Closing the last tab closes the panel; closing the active
  /// tab activates its neighbour so the panel is never left without a body.
  void close(RightPanelTab tab) {
    final index = _tabs.indexOf(tab);
    if (index < 0) return;
    final wasActive = _activeTab == tab;
    _tabs.removeAt(index);
    if (wasActive) {
      if (_tabs.isEmpty) {
        _activeTab = null;
        _isOpen = false;
      } else {
        _activeTab = _tabs[index < _tabs.length ? index : _tabs.length - 1];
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

  bool get hasAnotherFileTab => _tabs.where((tab) => tab.kind == RightPanelTabKind.file).length > 1;

  /// Closes the active file tab. Returns false when the active tab is not one.
  bool closeActiveFileTab() {
    final active = activeTab;
    if (active == null || active.kind != RightPanelTabKind.file) return false;
    close(active);
    return true;
  }
}
