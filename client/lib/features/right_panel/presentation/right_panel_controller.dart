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
  double _treeWidth = RightPanelFileTreeWidths.preferred;
  bool _treeVisible = true;
  bool _compactFileOpen = false;

  /// The owner's docked width, kept for the session but never persisted: a
  /// restart starts from [RightPanelWidths.preferred] again.
  double get width => _width;

  /// Records a new docked width above the panel's 320 minimum. The
  /// conversation budget is applied by the workspace, which knows its width.
  void setWidth(double width) {
    final next = width.clamp(RightPanelWidths.minimum, double.infinity).toDouble();
    if (next == _width) return;
    _width = next;
    notifyListeners();
  }

  /// Width of the Files tab's tree column, kept for the session like the
  /// panel width and never persisted: a restart starts from the preferred
  /// width again.
  double get treeWidth => _treeWidth;

  void setTreeWidth(double width) {
    final next = width.clamp(RightPanelFileTreeWidths.minimum, double.infinity).toDouble();
    if (next == _treeWidth) return;
    _treeWidth = next;
    notifyListeners();
  }

  /// Whether the docked Files tab shows its tree column. Session-scoped like
  /// the widths, so a tab switch keeps it and a restart returns to visible.
  bool get treeVisible => _treeVisible;

  void setTreeVisible(bool visible) {
    if (visible == _treeVisible) return;
    _treeVisible = visible;
    notifyListeners();
  }

  /// Whether the single-column Files tab shows its open file over the tree.
  /// Opening a file enters the file view; the back control leaves it.
  bool get compactFileOpen => _compactFileOpen;

  void setCompactFileOpen(bool open) {
    if (open == _compactFileOpen) return;
    _compactFileOpen = open;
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
    // An empty state is the default, so a conversation the owner emptied drops
    // its stored entry: an older open state must not come back on a return.
    if (_deviceId.isNotEmpty || _sessionId.isNotEmpty) {
      final key = (_deviceId, _sessionId);
      if (_tabs.isEmpty && !_isOpen) {
        _states.remove(key);
      } else {
        _states[key] = (
          tabs: List<RightPanelTab>.of(_tabs),
          activeTab: _activeTab,
          isOpen: _isOpen,
        );
      }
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

  /// Drops one deleted conversation's state and closes it when it is current.
  void forgetConversation(String deviceId, String sessionId) {
    final removed = _states.remove((deviceId, sessionId)) != null;
    final isCurrent = deviceId == _deviceId && sessionId == _sessionId;
    if (isCurrent) _clearCurrent();
    if (removed || isCurrent) notifyListeners();
  }

  /// Keeps only the conversations of devices still in the inventory.
  ///
  /// Called by the device owner on every inventory change, so a removed
  /// device leaves nothing behind in this app run.
  void retainDevices(Iterable<String> deviceIds) {
    final live = deviceIds.toSet();
    final previousLength = _states.length;
    _states.removeWhere((key, _) => !live.contains(key.$1));
    final currentGone = _deviceId.isNotEmpty && !live.contains(_deviceId);
    if (currentGone) _clearCurrent();
    if (_states.length != previousLength || currentGone) notifyListeners();
  }

  /// Drops everything after sign-out or an account switch; the next account
  /// starts closed at the default width.
  void clear() {
    final changed =
        _states.isNotEmpty ||
        _tabs.isNotEmpty ||
        _isOpen ||
        _activeTab != null ||
        _width != RightPanelWidths.preferred ||
        _treeWidth != RightPanelFileTreeWidths.preferred ||
        _treeVisible ||
        _compactFileOpen;
    _states.clear();
    _clearCurrent();
    _width = RightPanelWidths.preferred;
    _treeWidth = RightPanelFileTreeWidths.preferred;
    _treeVisible = true;
    _compactFileOpen = false;
    if (changed) notifyListeners();
  }

  void _clearCurrent() {
    _tabs.clear();
    _activeTab = null;
    _isOpen = false;
  }

  /// Opens [tab] and activates it; an already open tab is only activated.
  void open(RightPanelTab tab) {
    if (!_tabs.contains(tab)) _tabs.add(tab);
    _activeTab = tab;
    _isOpen = true;
    if (tab.filePath != null) _compactFileOpen = true;
    notifyListeners();
  }

  /// Opens a workspace file from the conversation: fronts an already open tab
  /// of that file, otherwise opens one new Files tab for it.
  void openFile(String path) {
    final existing = _tabs.where((tab) => tab.filePath == path).firstOrNull;
    open(existing ?? RightPanelTab.file(path));
  }

  /// Opens a file tapped in the tree. A Files tab already showing that file
  /// is fronted (never duplicated); otherwise the active Files tab replaces
  /// its file in place.
  void openFileInActiveTab(String path) {
    final active = _activeTab;
    final next = RightPanelTab.file(path);
    final existing = _tabs.where((tab) => tab.filePath == path).firstOrNull;
    if (existing != null) {
      _activeTab = existing;
      _isOpen = true;
      _compactFileOpen = true;
      notifyListeners();
      return;
    }
    if (active == null || active.kind != RightPanelTabKind.files) {
      open(next);
      return;
    }
    if (active == next) {
      _compactFileOpen = true;
      notifyListeners();
      return;
    }
    final index = _tabs.indexOf(active);
    _tabs[index] = next;
    _activeTab = next;
    _isOpen = true;
    _compactFileOpen = true;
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

  /// Reopens a dismissed panel on the tab that was active when it closed.
  ///
  /// [dismiss] keeps the tabs and their selection, so reopening restores the
  /// owner's place instead of fronting a default tab. An empty panel has
  /// nothing to restore and is left to the caller's default tabs.
  void reopen() {
    if (_isOpen || _tabs.isEmpty) return;
    _isOpen = true;
    notifyListeners();
  }

  /// Whether the active tab holds an open file: the only state a dismiss
  /// intent closes before dismissing the panel. A tree-only Files tab is
  /// dismissed like any other non-file tab.
  bool get canCloseActiveFileTab => activeTab?.filePath != null;

  bool get hasAnotherFileTab => _tabs.where((tab) => tab.filePath != null).length > 1;

  /// Closes the active file tab. Returns false when the active tab holds no file.
  bool closeActiveFileTab() {
    final active = activeTab;
    if (active == null || active.filePath == null) return false;
    close(active);
    return true;
  }
}
