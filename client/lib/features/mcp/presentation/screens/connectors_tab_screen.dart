import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/screens/add_mcp_server_screen.dart';
import 'package:sanad_client/features/mcp/presentation/screens/mcp_server_management_screen.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_authorization_section.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_detail_dialog.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_directory.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_entry_state.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_failure_copy.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_snapshot_refresh.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_tool_selection.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// The Connectors tab: one unified list of catalog connectors and custom
/// servers, with state filters, compact rows, and a dedicated detail dialog.
///
/// The daemon owns the catalog, the configuration, and every mutation. This
/// screen owns only the presentation of that state: which row opens the detail,
/// which read or write is in flight, and the bounded failure a user sees. It
/// never reads connector files, never builds a connector from local state, and
/// never sends a command without an explicit target device.
class ConnectorsTabScreen extends StatefulWidget {
  const ConnectorsTabScreen({
    super.key,
    required this.device,
    this.authorizationLauncher,
  });

  final DeviceConfig device;

  /// How this surface opens an authorization address.
  ///
  /// Defaults to the platform's external launch; an injected launcher is how a
  /// host without a browser handler — the case where no installed application
  /// can take the address — is exercised.
  final Future<bool> Function(Uri url)? authorizationLauncher;

  @override
  State<ConnectorsTabScreen> createState() => _ConnectorsTabScreenState();
}

class _ConnectorsTabScreenState extends State<ConnectorsTabScreen>
    with AutomaticKeepAliveClientMixin {
  /// The daemon reports approval through a loopback callback, so the Client
  /// polls the opaque flow instead of receiving a redirect itself.
  static const Duration _oauthPollInterval = Duration(seconds: 2);

  /// A bounded wait: ninety polls is three minutes, after which the user is
  /// asked to retry rather than leaving a spinner on screen forever.
  static const int _maxAuthorizationPolls = 90;

  final TextEditingController _searchController = TextEditingController();
  final Map<String, ConnectorEntryState> _states = {};
  final Set<String> _cancelledAuthorizations = {};
  final ValueNotifier<int> _detailRevision = ValueNotifier<int>(0);

  /// Entries with a tool or enablement write in flight.
  ///
  /// A switch write is a read-modify-write of one connector document, so two
  /// in-flight writes for the same entry could lose each other; the second tap
  /// is ignored and its switch stays disabled until the first write lands.
  final Set<String> _writingEntries = {};

  ConnectorStateFilter _filter = ConnectorStateFilter.all;
  List<ConnectorCatalogEntrySummary> _entries = const [];
  Map<String, McpServerConfig> _configs = const {};
  McpRuntimeSnapshot? _snapshot;
  Future<void>? _loadInFlight;
  String _query = '';
  bool _loading = true;
  bool _failed = false;
  String? _openDetailKey;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _startForDevice();
  }

  @override
  void didUpdateWidget(ConnectorsTabScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id) {
      _entries = const [];
      _configs = const {};
      _snapshot = null;
      _loadInFlight = null;
      _states.clear();
      _query = '';
      _filter = ConnectorStateFilter.all;
      _searchController.clear();
      _startForDevice();
      return;
    }
    if (!oldWidget.device.isOnline && widget.device.isOnline) {
      // A reconnected device invalidates the previous projection instead of
      // presenting it as current.
      setState(() {
        _loading = true;
        _failed = false;
      });
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _detailRevision.dispose();
    super.dispose();
  }

  void _startForDevice() {
    _loading = widget.device.isOnline;
    _failed = false;
    if (_loading) unawaited(_load());
  }

  Future<void> _load() => _dedupeReload(_loadOnce);

  Future<void> _dedupeReload(Future<void> Function() action) {
    final inFlight = _loadInFlight;
    if (inFlight != null) return inFlight;
    final future = action();
    _loadInFlight = future;
    unawaited(future.whenComplete(() {
      if (identical(_loadInFlight, future)) _loadInFlight = null;
    }));
    return future;
  }

  Future<void> _loadOnce() async {
    final client = context.read<McpRuntimeClient>();
    final device = widget.device;
    try {
      final results = await Future.wait<Object>([
        client.listConnectorCatalog(device: device),
        client.listServers(device: device),
      ]);
      if (!mounted || widget.device.id != device.id) return;
      setState(() {
        _applyCatalog(results[0] as ConnectorCatalogSnapshot);
        _applyServerSnapshot(results[1] as McpRuntimeSnapshot);
        _loading = false;
        _failed = false;
      });
      unawaited(_loadToolsForInstalled());
    } catch (_) {
      if (!mounted || widget.device.id != device.id) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _applyCatalog(ConnectorCatalogSnapshot catalog) {
    _entries = catalog.entries;
    _bumpDetailRevision();
  }

  void _applyServerSnapshot(McpRuntimeSnapshot snapshot) {
    _snapshot = snapshot;
    final configs = connectorConfigsByKey(snapshot);
    _configs = configs;
    // The daemon snapshot is the only owner of a connector configuration, so
    // every per-entry state follows it instead of caching an enable switch.
    final states = <String, ConnectorEntryState>{};
    for (final entry in _states.entries) {
      final config = configs[entry.key];
      states[entry.key] = entry.value.copyWith(
        config: config,
        clearConfig: config == null,
      );
    }
    for (final name in configs.keys) {
      states.putIfAbsent(
        name,
        () => ConnectorEntryState.idle.copyWith(config: configs[name]),
      );
    }
    _states
      ..clear()
      ..addAll(states);
    _bumpDetailRevision();
  }

  void _bumpDetailRevision() {
    if (mounted) _detailRevision.value++;
  }

  String _keyOf(String id) => id.trim().toLowerCase();

  ConnectorEntryState _state(String key) =>
      _states[_keyOf(key)] ?? ConnectorEntryState.idle;

  void _updateState(
    String key,
    ConnectorEntryState Function(ConnectorEntryState state) update,
  ) {
    if (!mounted) return;
    final normalized = _keyOf(key);
    setState(() => _states[normalized] = update(_state(normalized)));
    _bumpDetailRevision();
  }

  List<ConnectorListItem> _allItems() =>
      buildConnectorItems(entries: _entries, configs: _configs);

  ConnectorListItem? _itemByKey(String key) {
    final normalized = _keyOf(key);
    for (final item in _allItems()) {
      if (item.key == normalized) return item;
    }
    return null;
  }

  List<ConnectorListItem> _orderedItems() => orderConnectorItems(
    items: _allItems(),
    query: _query,
    filter: _filter,
    stateOf: _state,
  );

  Future<void> _loadToolsForInstalled() async {
    final items = _allItems().where(shouldLoadConnectorTools).toList(growable: false);
    await Future.wait([
      for (final item in items)
        if (!_state(item.key).tools.loading &&
            !(_state(item.key).tools.loaded &&
                !_state(item.key).tools.failed))
          _loadTools(item),
    ]);
  }

  Future<void> _retry() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    await _load();
  }

  Future<void> _reloadTruth() async {
    try {
      final result = await context.read<McpRuntimeClient>().listServers(
        device: widget.device,
      );
      if (!mounted) return;
      setState(() => _applyServerSnapshot(result));
    } catch (_) {
      // The category of failure a reload must not hide: the caller already
      // showed a bounded message, and the previous projection stays on screen.
    }
  }

  // ---------------------------------------------------------------- connect

  /// Connects or reauthorizes one catalog connector.
  ///
  /// The application ID is asked for once per connector: an entry that already
  /// has a configuration keeps the client the daemon stored, so reauthorizing
  /// never repeats the form. Reauthorizing is the same daemon command, which
  /// updates the one configuration instead of creating a second one.
  ///
  /// An entry that declares a client secret asks for it after the ID, masked.
  /// Both prompts are collected before any command is sent, so cancelling
  /// either one aborts with no partial connector state and no network call. The
  /// secret prompt is driven by the requirement and by whether the Agent already
  /// holds one, never by the connection state: a revocation deletes the secret
  /// while keeping the client ID, so an installed entry can need it again.
  Future<void> _connect(ConnectorListItem item) async {
    final entry = item.catalogEntry;
    if (entry == null) return;
    if (_state(item.key).connecting || _state(item.key).authorizing) return;
    String? clientId;
    String? clientSecret;
    if (entry.needsClientId && !entry.connectionState.isInstalled) {
      clientId = await _promptClientId(entry);
      if (clientId == null || clientId.isEmpty) return;
    }
    if (entry.needsClientSecret) {
      clientSecret = await _promptClientSecret(entry);
      if (clientSecret == null || clientSecret.isEmpty) return;
    }
    if (!mounted) return;
    _cancelledAuthorizations.remove(item.key);
    _updateState(
      item.key,
      (state) => state.copyWith(connecting: true, clearFailure: true),
    );
    try {
      final result = await context.read<McpRuntimeClient>().connectConnector(
        device: widget.device,
        entryId: entry.id,
        clientId: clientId,
        clientSecret: clientSecret,
      );
      if (!mounted) return;
      if (result.connectionState ==
          ConnectorConnectionState.authorizationRequired) {
        await _authorize(item, result);
        return;
      }
      await _afterConnect(item);
    } on DeviceCommandException catch (error) {
      _failConnect(item, _l10n.connectFailureMessage(error.code));
    } catch (_) {
      _failConnect(item, _l10n.connectorsConnectFailed);
    } finally {
      _updateState(
        item.key,
        (state) => state.copyWith(connecting: false, authorizing: false),
      );
    }
  }

  Future<void> _authorize(
    ConnectorListItem item,
    ConnectorConnectResult result,
  ) async {
    final flow = McpOAuthFlow.fromJson(result.oauth ?? const {});
    _updateState(
      item.key,
      (state) => state.copyWith(
        connecting: false,
        authorizing: true,
        clearFailure: true,
      ),
    );

    final authorizationUrl = flow.authorizationUrl;
    if (authorizationUrl != null &&
        !await _openAuthorizationUrl(authorizationUrl)) {
      // The host has no browser handler for the address. Aborting here would
      // make a connectable connector unreachable on that host, so the address
      // is handed to the user instead and the daemon flow stays pending for
      // its own timeout.
      if (!mounted) return;
      await _authorizeFromAddress(item, result, flow, authorizationUrl);
      return;
    }

    final current = await _pollAuthorization(item, flow);
    if (!mounted || _cancelledAuthorizations.remove(item.key)) return;
    await _resolveAuthorization(item, result, current);
  }

  /// Opens the authorization address in the host's browser.
  ///
  /// A launcher that answers false, or throws because no installed handler can
  /// take the address, is the same fact for this surface: the browser step has
  /// to happen outside the Client's control.
  Future<bool> _openAuthorizationUrl(Uri url) async {
    final launcher = widget.authorizationLauncher ?? _launchInBrowser;
    try {
      return await launcher(url);
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _launchInBrowser(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  /// Runs the sign-in when the browser could not be started.
  ///
  /// The flow is never re-started: the daemon keeps the pending flow this
  /// connect already began, the address is shown, and every check re-reads
  /// that same flow. Cancelling ends the daemon flow, so no pending
  /// authorization outlives the prompt.
  Future<void> _authorizeFromAddress(
    ConnectorListItem item,
    ConnectorConnectResult result,
    McpOAuthFlow flow,
    Uri authorizationUrl,
  ) async {
    final entry = item.catalogEntry!;
    final client = context.read<McpRuntimeClient>();
    final settled = await showDialog<McpOAuthFlow>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => ConnectorAuthorizationUrlDialog(
        entryId: entry.id,
        authorizationUrl: authorizationUrl,
        onCheck: () => client.oauthStatus(
          device: widget.device,
          flowId: flow.flowId,
        ),
      ),
    );
    if (!mounted) return;
    if (settled == null) {
      await _abandonAuthorization(item, flow);
      return;
    }
    await _resolveAuthorization(item, result, settled);
  }

  /// Ends an authorization the user closed from the address prompt.
  ///
  /// The prompt's address is the only handle the user had on a host without a
  /// browser handler, so cancelling it also cancels the daemon flow instead of
  /// leaving a listener and a pending state nothing here can resolve.
  Future<void> _abandonAuthorization(
    ConnectorListItem item,
    McpOAuthFlow flow,
  ) async {
    _updateState(item.key, (state) => state.copyWith(authorizing: false));
    try {
      await context.read<McpRuntimeClient>().cancelOAuth(
        device: widget.device,
        flowId: flow.flowId,
      );
    } catch (_) {
      // The daemon already dropped the flow (expired or cancelled elsewhere);
      // this surface has stopped waiting, and there is nothing left to end.
    }
  }

  /// Reads the daemon flow until it settles, the user cancels, or the bounded
  /// wait ends. The caller consumes the cancellation marker.
  Future<McpOAuthFlow> _pollAuthorization(
    ConnectorListItem item,
    McpOAuthFlow flow,
  ) async {
    final client = context.read<McpRuntimeClient>();
    var current = flow;
    var polls = 0;
    while (mounted &&
        !current.isTerminal &&
        !_cancelledAuthorizations.contains(item.key) &&
        polls < _maxAuthorizationPolls) {
      polls++;
      await Future<void>.delayed(_oauthPollInterval);
      if (!mounted || _cancelledAuthorizations.contains(item.key)) break;
      current = await client.oauthStatus(
        device: widget.device,
        flowId: current.flowId,
      );
    }
    return current;
  }

  /// Completes a settled flow, or reports its bounded failure.
  Future<void> _resolveAuthorization(
    ConnectorListItem item,
    ConnectorConnectResult result,
    McpOAuthFlow flow,
  ) async {
    final entry = item.catalogEntry!;
    if (flow.status != McpOAuthStatus.approved) {
      _failConnect(item, _l10n.authorizationFailureMessage(flow.errorCode));
      return;
    }
    try {
      await context.read<McpRuntimeClient>().completeOAuth(
        device: widget.device,
        flowId: flow.flowId,
        config: McpServerConfig.fromJson({
          ...result.config,
          'name': entry.id,
        }),
        scope: McpConfigScope.global,
        // The completion writes the configuration the daemon then stores, so it
        // returns the selection the daemon resolved: a completed entry keeps the
        // tools it was allowed before consent instead of widening to all of them.
        toolSelection: result.toolSelection.isAll ? null : result.toolSelection,
      );
      await _afterConnect(item);
    } catch (_) {
      _failConnect(item, _l10n.connectorsConnectFailed);
    }
  }

  Future<void> _cancelAuthorization(ConnectorListItem item) async {
    _cancelledAuthorizations.add(item.key);
    _updateState(item.key, (state) => state.copyWith(authorizing: false));
  }

  Future<void> _afterConnect(ConnectorListItem item) async {
    await _load();
    if (!mounted) return;
    _updateState(item.key, (state) => state.copyWith(clearFailure: true));
    final current = _itemByKey(item.key);
    if (current == null) return;
    if (_openDetailKey == item.key) {
      if (shouldLoadConnectorTools(current)) unawaited(_loadTools(current));
      return;
    }
    unawaited(_showDetail(item.key));
  }

  void _failConnect(ConnectorListItem item, String message) {
    if (!mounted) return;
    _updateState(
      item.key,
      (state) => state.copyWith(
        connecting: false,
        authorizing: false,
        failure: message,
      ),
    );
  }

  Future<String?> _promptClientId(ConnectorCatalogEntrySummary entry) {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => ConnectorClientIdDialog(entry: entry),
    );
  }

  /// Asks for the client secret a provider issued beside the client ID.
  ///
  /// The value is masked on screen and is handed straight to the daemon, which
  /// stores it in the Agent vault: it is never written to connector state, a
  /// log line, or a failure message on this surface.
  Future<String?> _promptClientSecret(ConnectorCatalogEntrySummary entry) {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => ConnectorClientSecretDialog(entry: entry),
    );
  }

  /// Removes one connector's saved sign-in after an explicit confirmation.
  ///
  /// The daemon owns the removal; the surface reloads daemon truth afterwards,
  /// so the entry reads disconnected and its tools are gone on the same turn.
  /// Returns whether the revocation was applied.
  Future<bool> _revoke(ConnectorListItem item) async {
    final entry = item.catalogEntry;
    if (entry == null) return false;
    if (_writingEntries.contains(item.key)) return false;
    final confirmed = await confirmConnectorRevocation(
      context: context,
      entry: entry,
    );
    if (!confirmed || !mounted) return false;
    _writingEntries.add(item.key);
    try {
      await context.read<McpRuntimeClient>().revokeConnectorAuthorization(
        device: widget.device,
        entryId: entry.id,
      );
      if (!mounted) return false;
      final l10n = AppLocalizations.of(context)!;
      _updateState(
        item.key,
        (state) => state.copyWith(
          tools: ConnectorToolsView.idle,
          clearFailure: true,
        ),
      );
      await _load();
      if (!mounted) return false;
      ToastUtils.showSuccess(context, l10n.connectorsRevoked(entry.name));
      return true;
    } on DeviceCommandException catch (error) {
      if (!mounted) return false;
      ToastUtils.showError(context, _l10n.revokeFailureMessage(error.code));
      await _reloadTruth();
      await _reloadCatalog();
      return false;
    } catch (_) {
      if (!mounted) return false;
      ToastUtils.showError(context, _l10n.connectorsRevokeFailed);
      await _reloadTruth();
      await _reloadCatalog();
      return false;
    } finally {
      _writingEntries.remove(item.key);
    }
  }

  // ------------------------------------------------------------------ tools

  Future<void> _loadTools(ConnectorListItem item) async {
    if (_state(item.key).tools.loading) return;
    final previousView = _state(item.key).tools;
    final previous = previousView.tools;
    _updateState(
      item.key,
      (state) => state.copyWith(
        tools: ConnectorToolsView(
          tools: previous,
          loading: true,
          loaded: previousView.loaded,
        ),
      ),
    );
    try {
      final inspection = await context.read<McpRuntimeClient>().inspectServer(
        device: widget.device,
        serverName: item.serverName,
        scope: McpConfigScope.effective,
      );
      if (!mounted) return;
      _updateState(
        item.key,
        (state) => state.copyWith(
          tools: inspection.success
              ? ConnectorToolsView(tools: inspection.tools, loaded: true)
              : ConnectorToolsView(
                  tools: previous,
                  failed: true,
                  loaded: state.tools.loaded,
                ),
        ),
      );
    } catch (_) {
      // The previous tool list and its enable state stay on screen, and the
      // panel disables its switches until a retry succeeds.
      if (!mounted) return;
      _updateState(
        item.key,
        (state) => state.copyWith(
          tools: ConnectorToolsView(
            tools: previous,
            failed: true,
            loaded: state.tools.loaded,
          ),
        ),
      );
    }
  }

  Future<void> _toggleTool(
    ConnectorListItem item,
    String toolName,
    bool enabled,
  ) async {
    if (_writingEntries.contains(item.key)) return;
    final config = _configs[item.key] ?? item.config;
    if (config == null) return;
    final tools = _state(item.key).tools.tools;
    final disabledTools = <String>[...config.disabledTools];
    if (enabled) {
      disabledTools.remove(toolName);
    } else if (!disabledTools.contains(toolName)) {
      disabledTools.add(toolName);
    }
    final selection = selectionAfterEnabling(
      toolSelection: item.toolSelection,
      tools: tools,
      toolName: toolName,
      enabled: enabled,
      disabledTools: disabledTools,
    );

    final client = context.read<McpRuntimeClient>();
    _writingEntries.add(item.key);
    try {
      final snapshot = await client.saveServer(
        device: widget.device,
        scope: McpConfigScope.global,
        config: config.copyWith(disabledTools: disabledTools),
        toolSelection: selection,
      );
      final catalog = await client.listConnectorCatalog(
        device: widget.device,
      );
      if (!mounted) return;
      setState(() {
        _applyServerSnapshot(snapshot);
        _applyCatalog(catalog);
      });
    } catch (_) {
      if (!mounted) return;
      ToastUtils.showError(context, _l10n.connectorsToolSaveFailed);
      await _reloadTruth();
      await _reloadCatalog();
    } finally {
      _writingEntries.remove(item.key);
    }
  }

  Future<void> _reloadCatalog() async {
    try {
      final catalog = await context.read<McpRuntimeClient>()
          .listConnectorCatalog(device: widget.device);
      if (!mounted) return;
      setState(() => _applyCatalog(catalog));
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  Future<void> _toggleEnabled(
    ConnectorListItem item,
    bool enabled,
  ) async {
    if (_writingEntries.contains(item.key)) return;
    final config = _configs[item.key] ?? item.config;
    if (config == null) return;
    _writingEntries.add(item.key);
    try {
      final snapshot = await context.read<McpRuntimeClient>().saveServer(
        device: widget.device,
        scope: McpConfigScope.global,
        config: config.copyWith(enabled: enabled),
      );
      if (!mounted) return;
      setState(() => _applyServerSnapshot(snapshot));
      await _reloadCatalog();
    } catch (_) {
      if (!mounted) return;
      ToastUtils.showError(context, _l10n.connectorsConnectorSaveFailed);
      await _reloadTruth();
      await _reloadCatalog();
    } finally {
      _writingEntries.remove(item.key);
    }
  }

  /// Removes one connector configuration after an explicit confirmation.
  ///
  /// Returns whether the server was removed.
  Future<bool> _remove(ConnectorListItem item) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.mcpDeleteServer),
        content: Text(l10n.mcpDeleteConfirm(item.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.mcpCancel),
          ),
          TextButton(
            key: const Key('connectors_remove_confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.mcpDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;
    try {
      final snapshot = await context.read<McpRuntimeClient>().deleteServer(
        device: widget.device,
        scope: McpConfigScope.global,
        serverName: item.serverName,
      );
      if (!mounted) return false;
      setState(() {
        _applyServerSnapshot(snapshot);
        _states.remove(item.key);
        _bumpDetailRevision();
      });
      await _reloadCatalog();
      if (!mounted) return false;
      ToastUtils.showSuccess(context, l10n.connectorsRemoved(item.name));
      return true;
    } catch (_) {
      if (!mounted) return false;
      ToastUtils.showError(context, _l10n.connectorsRemoveFailed);
      await _reloadTruth();
      await _reloadCatalog();
      return false;
    }
  }

  // ------------------------------------------------------------- navigation

  Future<void> _showDetail(String key, {bool focusTools = false}) async {
    if (!mounted || _openDetailKey != null) return;
    final initial = _itemByKey(key);
    if (initial == null) return;
    _openDetailKey = initial.key;
    try {
      if (shouldLoadConnectorTools(initial)) unawaited(_loadTools(initial));
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => ConnectorDetailDialog(
          key: Key('connectors_detail_${initial.key}'),
          entryId: initial.id,
          read: () {
            final current = _itemByKey(initial.key);
            if (current == null) return null;
            return ConnectorDetailData(
              item: current,
              state: _state(initial.key),
            );
          },
          revision: _detailRevision,
          focusTools: focusTools,
          onConnect: () {
            final current = _itemByKey(initial.key);
            if (current != null) unawaited(_connect(current));
          },
          onReauthorize: () {
            final current = _itemByKey(initial.key);
            if (current != null) unawaited(_connect(current));
          },
          onRevoke: () {
            final current = _itemByKey(initial.key);
            return current == null ? Future.value(false) : _revoke(current);
          },
          onRetryConnect: () {
            final current = _itemByKey(initial.key);
            if (current != null) unawaited(_connect(current));
          },
          onCancelAuthorization: () {
            final current = _itemByKey(initial.key);
            if (current != null) unawaited(_cancelAuthorization(current));
          },
          onToggleEnabled: (enabled) {
            final current = _itemByKey(initial.key);
            if (current != null) unawaited(_toggleEnabled(current, enabled));
          },
          onToggleTool: (toolName, enabled) {
            final current = _itemByKey(initial.key);
            if (current != null) {
              unawaited(_toggleTool(current, toolName, enabled));
            }
          },
          onRetryTools: () {
            final current = _itemByKey(initial.key);
            if (current != null) unawaited(_loadTools(current));
          },
          onRemove: () {
            final current = _itemByKey(initial.key);
            return current == null ? Future.value(false) : _remove(current);
          },
          onEditCustom: initial.isCustom
              ? () {
                  final current = _itemByKey(initial.key);
                  if (current != null) unawaited(_editCustomServer(current));
                }
              : null,
        ),
      );
    } finally {
      _openDetailKey = null;
    }
  }

  Future<void> _addCustomServer() async {
    if (!widget.device.isOnline) return;
    final result = await Navigator.of(context).push<dynamic>(
      MaterialPageRoute<dynamic>(
        builder: (_) => AddMcpServerScreen(
          device: widget.device,
          scopeLabel: 'Device',
          scope: McpConfigScope.global,
        ),
      ),
    );
    if (result != null && mounted) await _load();
  }

  Future<void> _manageServers() async {
    if (!widget.device.isOnline) return;
    final mutated = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => McpServerManagementScreen(
          device: widget.device,
          hiddenServerNames: {for (final entry in _entries) entry.id},
          initialSnapshot: _snapshot,
        ),
      ),
    );
    if (mutated == true && mounted) await _refreshAfterServerMutation();
  }

  Future<void> _refreshAfterServerMutation() =>
      _dedupeReload(_refreshAfterServerMutationOnce);

  Future<void> _refreshAfterServerMutationOnce() async {
    final client = context.read<McpRuntimeClient>();
    final device = widget.device;
    try {
      final snapshot = await client.listServers(device: device);
      if (!mounted || widget.device.id != device.id) return;
      final catalogAffected = prepareConnectorStatesForMutation(
        previousConfigs: _configs,
        snapshot: snapshot,
        states: _states,
        catalogKeys: {for (final entry in _entries) _keyOf(entry.id)},
      );
      setState(() => _applyServerSnapshot(snapshot));
      unawaited(_loadToolsForInstalled());
      if (catalogAffected) await _reloadCatalog();
    } catch (_) {
      // The previous projection stays on screen; no false failure is shown.
    }
  }

  Future<void> _editCustomServer(ConnectorListItem item) async {
    final config = item.config;
    if (config == null) return;
    final result = await Navigator.of(context).push<dynamic>(
      MaterialPageRoute<dynamic>(
        builder: (_) => AddMcpServerScreen(
          device: widget.device,
          scopeLabel: 'Device',
          scope: McpConfigScope.global,
          initialConfig: config,
        ),
      ),
    );
    if (result != null && mounted) await _load();
  }

  // -------------------------------------------------------------- messages

  AppLocalizations get _l10n => AppLocalizations.of(context)!;

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return _buildDirectory(context, AppLocalizations.of(context)!);
  }

  Widget _buildDirectory(BuildContext context, AppLocalizations l10n) {
    if (!widget.device.isOnline) {
      return _message(context, l10n.connectorsOffline);
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 20),
        child: LinearProgressIndicator(),
      );
    }
    if (_failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.connectorsDirectoryFailed),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const Key('connectors_directory_retry'),
              onPressed: _retry,
              child: Text(l10n.retry),
            ),
          ],
        ),
      );
    }
    return ConnectorDirectory(
      key: const Key('connectors_tab_directory'),
      items: _orderedItems(),
      states: _states,
      query: _query,
      searchController: _searchController,
      filter: _filter,
      onQueryChanged: (value) => setState(() => _query = value),
      onFilterChanged: (value) => setState(() => _filter = value),
      onAddCustomServer: () => unawaited(_addCustomServer()),
      onManageServers: () => unawaited(_manageServers()),
      onOpenDetail: (item) => unawaited(_showDetail(item.key)),
      onShowTools: (item) => unawaited(_showDetail(item.key, focusTools: true)),
      onConnect: (item) => unawaited(_connect(item)),
      onRetryConnect: (item) => unawaited(_connect(item)),
      onCancelAuthorization: (item) =>
          unawaited(_cancelAuthorization(item)),
      onToggleEnabled: (item, enabled) =>
          unawaited(_toggleEnabled(item, enabled)),
      onRevoke: (item) => unawaited(_revoke(item)),
      onRemove: (item) => unawaited(_remove(item)),
    );
  }

  Widget _message(BuildContext context, String message) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    ),
  );
}
