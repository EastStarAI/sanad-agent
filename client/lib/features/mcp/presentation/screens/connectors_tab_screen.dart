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
import 'package:sanad_client/features/mcp/presentation/screens/mcp_server_management_screen.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_authorization_section.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_directory.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// Which secondary surface of the Connectors tab is showing.
enum ConnectorsSection {
  /// The catalog directory: browse, connect, and adjust a connector's tools.
  directory('directory'),

  /// Hand-configured servers: add, edit, import, and one-server Advanced JSON.
  custom('custom');

  const ConnectorsSection(this.id);

  /// Stable, locale-independent identity used by keys and automation.
  final String id;
}

/// The Connectors tab: the catalog directory plus the custom-server section.
///
/// The daemon owns the catalog, the configuration, and every mutation. This
/// screen owns only the presentation of that state: which entry is expanded,
/// which read is in flight, and the bounded failure a user sees. It never reads
/// connector files, never builds a connector from local state, and never sends a
/// command without an explicit target device.
///
/// The custom-server section renders the existing management screen unchanged,
/// except that catalog connectors are hidden there: the directory is their only
/// writable surface, so one connector never shows two switches for one setting.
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

class _ConnectorsTabScreenState extends State<ConnectorsTabScreen> {
  /// The daemon reports approval through a loopback callback, so the Client
  /// polls the opaque flow instead of receiving a redirect itself.
  static const Duration _oauthPollInterval = Duration(seconds: 2);

  /// A bounded wait: ninety polls is three minutes, after which the user is
  /// asked to retry rather than leaving a spinner on screen forever.
  static const int _maxAuthorizationPolls = 90;

  final TextEditingController _searchController = TextEditingController();
  final Map<String, ConnectorEntryState> _states = {};
  final Set<String> _cancelledAuthorizations = {};

  /// Entries with a tool or enablement write in flight.
  ///
  /// A switch write is a read-modify-write of one connector document, so two
  /// in-flight writes for the same entry could lose each other; the second tap
  /// is ignored and its switch stays disabled until the first write lands.
  final Set<String> _writingEntries = {};

  ConnectorsSection _section = ConnectorsSection.directory;
  List<ConnectorCatalogEntrySummary> _entries = const [];
  Map<String, McpServerConfig> _configs = const {};
  String _query = '';
  bool _loading = true;
  bool _failed = false;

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
      _states.clear();
      _query = '';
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
    super.dispose();
  }

  void _startForDevice() {
    _loading = widget.device.isOnline;
    _failed = false;
    if (_loading) unawaited(_load());
  }

  Future<void> _load() async {
    final client = context.read<McpRuntimeClient>();
    try {
      final results = await Future.wait<Object>([
        client.listConnectorCatalog(device: widget.device),
        client.listServers(device: widget.device),
      ]);
      if (!mounted) return;
      setState(() {
        _applyCatalog(results[0] as ConnectorCatalogSnapshot);
        _applyServerSnapshot(results[1] as McpRuntimeSnapshot);
        _loading = false;
        _failed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _applyCatalog(ConnectorCatalogSnapshot catalog) {
    _entries = catalog.entries;
  }

  void _applyServerSnapshot(McpRuntimeSnapshot snapshot) {
    final configs = {
      for (final entry in snapshot.effective.servers)
        entry.name.trim().toLowerCase(): entry.config,
    };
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
  }

  ConnectorEntryState _state(String entryId) =>
      _states[entryId] ?? ConnectorEntryState.idle;

  void _updateState(
    String entryId,
    ConnectorEntryState Function(ConnectorEntryState state) update,
  ) {
    if (!mounted) return;
    setState(() => _states[entryId] = update(_state(entryId)));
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

  /// Connects or reauthorizes one entry.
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
  Future<void> _connect(ConnectorCatalogEntrySummary entry) async {
    if (_state(entry.id).connecting || _state(entry.id).authorizing) return;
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
    _cancelledAuthorizations.remove(entry.id);
    _updateState(
      entry.id,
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
        await _authorize(entry, result);
        return;
      }
      await _afterConnect(entry);
    } on DeviceCommandException catch (error) {
      _failConnect(entry, _connectFailureMessage(error.code));
    } catch (_) {
      _failConnect(entry, _connectFailedMessage);
    } finally {
      _updateState(
        entry.id,
        (state) => state.copyWith(connecting: false, authorizing: false),
      );
    }
  }

  Future<void> _authorize(
    ConnectorCatalogEntrySummary entry,
    ConnectorConnectResult result,
  ) async {
    final flow = McpOAuthFlow.fromJson(result.oauth ?? const {});
    _updateState(
      entry.id,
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
      await _authorizeFromAddress(entry, result, flow, authorizationUrl);
      return;
    }

    final current = await _pollAuthorization(entry, flow);
    if (!mounted || _cancelledAuthorizations.remove(entry.id)) return;
    await _resolveAuthorization(entry, result, current);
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
    ConnectorCatalogEntrySummary entry,
    ConnectorConnectResult result,
    McpOAuthFlow flow,
    Uri authorizationUrl,
  ) async {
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
      await _abandonAuthorization(entry, flow);
      return;
    }
    await _resolveAuthorization(entry, result, settled);
  }

  /// Ends an authorization the user closed from the address prompt.
  ///
  /// The prompt's address is the only handle the user had on a host without a
  /// browser handler, so cancelling it also cancels the daemon flow instead of
  /// leaving a listener and a pending state nothing here can resolve.
  Future<void> _abandonAuthorization(
    ConnectorCatalogEntrySummary entry,
    McpOAuthFlow flow,
  ) async {
    _updateState(entry.id, (state) => state.copyWith(authorizing: false));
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
    ConnectorCatalogEntrySummary entry,
    McpOAuthFlow flow,
  ) async {
    final client = context.read<McpRuntimeClient>();
    var current = flow;
    var polls = 0;
    while (mounted &&
        !current.isTerminal &&
        !_cancelledAuthorizations.contains(entry.id) &&
        polls < _maxAuthorizationPolls) {
      polls++;
      await Future<void>.delayed(_oauthPollInterval);
      if (!mounted || _cancelledAuthorizations.contains(entry.id)) break;
      current = await client.oauthStatus(
        device: widget.device,
        flowId: current.flowId,
      );
    }
    return current;
  }

  /// Completes a settled flow, or reports its bounded failure.
  Future<void> _resolveAuthorization(
    ConnectorCatalogEntrySummary entry,
    ConnectorConnectResult result,
    McpOAuthFlow flow,
  ) async {
    if (flow.status != McpOAuthStatus.approved) {
      _failConnect(entry, _authorizationFailureMessage(flow.errorCode));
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
      await _afterConnect(entry);
    } catch (_) {
      _failConnect(entry, _connectFailedMessage);
    }
  }

  Future<void> _cancelAuthorization(
    ConnectorCatalogEntrySummary entry,
  ) async {
    _cancelledAuthorizations.add(entry.id);
    _updateState(entry.id, (state) => state.copyWith(authorizing: false));
  }

  Future<void> _afterConnect(ConnectorCatalogEntrySummary entry) async {
    await _load();
    if (!mounted) return;
    _updateState(
      entry.id,
      (state) => state.copyWith(expanded: true, clearFailure: true),
    );
    await _loadTools(entry);
  }

  void _failConnect(ConnectorCatalogEntrySummary entry, String message) {
    if (!mounted) return;
    _updateState(
      entry.id,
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
  Future<void> _revoke(ConnectorCatalogEntrySummary entry) async {
    if (_writingEntries.contains(entry.id)) return;
    final confirmed = await confirmConnectorRevocation(
      context: context,
      entry: entry,
    );
    if (!confirmed || !mounted) return;
    _writingEntries.add(entry.id);
    try {
      await context.read<McpRuntimeClient>().revokeConnectorAuthorization(
        device: widget.device,
        entryId: entry.id,
      );
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      // The entry collapses: its tools are gone with the session, and the
      // card asks to sign in again instead of showing an empty tool list.
      _updateState(
        entry.id,
        (state) => state.copyWith(
          tools: ConnectorToolsView.idle,
          expanded: false,
          clearFailure: true,
        ),
      );
      await _load();
      if (!mounted) return;
      ToastUtils.showSuccess(context, l10n.connectorsRevoked(entry.name));
    } on DeviceCommandException catch (error) {
      if (!mounted) return;
      ToastUtils.showError(context, _revokeFailureMessage(error.code));
      await _reloadTruth();
      await _reloadCatalog();
    } catch (_) {
      if (!mounted) return;
      ToastUtils.showError(context, _revokeFailedMessage);
      await _reloadTruth();
      await _reloadCatalog();
    } finally {
      _writingEntries.remove(entry.id);
    }
  }

  // ------------------------------------------------------------------ tools

  Future<void> _toggleExpanded(ConnectorCatalogEntrySummary entry) async {
    final expanded = _state(entry.id).expanded;
    _updateState(entry.id, (state) => state.copyWith(expanded: !expanded));
    if (!expanded) await _loadTools(entry);
  }

  Future<void> _loadTools(ConnectorCatalogEntrySummary entry) async {
    final previous = _state(entry.id).tools.tools;
    _updateState(
      entry.id,
      (state) => state.copyWith(
        tools: ConnectorToolsView(tools: previous, loading: true),
      ),
    );
    try {
      final inspection = await context.read<McpRuntimeClient>().inspectServer(
        device: widget.device,
        serverName: entry.id,
        scope: McpConfigScope.effective,
      );
      if (!mounted) return;
      _updateState(
        entry.id,
        (state) => state.copyWith(
          tools: inspection.success
              ? ConnectorToolsView(tools: inspection.tools)
              : ConnectorToolsView(tools: previous, failed: true),
        ),
      );
    } catch (_) {
      // The previous tool list and its enable state stay on screen, and the
      // panel disables its switches until a retry succeeds.
      if (!mounted) return;
      _updateState(
        entry.id,
        (state) => state.copyWith(
          tools: ConnectorToolsView(tools: previous, failed: true),
        ),
      );
    }
  }

  Future<void> _toggleTool(
    ConnectorCatalogEntrySummary entry,
    String toolName,
    bool enabled,
  ) async {
    if (_writingEntries.contains(entry.id)) return;
    final config = _configs[entry.id.toLowerCase()];
    if (config == null) return;
    final tools = _state(entry.id).tools.tools;
    final disabledTools = <String>[...config.disabledTools];
    if (enabled) {
      disabledTools.remove(toolName);
    } else if (!disabledTools.contains(toolName)) {
      disabledTools.add(toolName);
    }
    final selection = _selectionAfterEnabling(
      entry: entry,
      config: config,
      tools: tools,
      toolName: toolName,
      enabled: enabled,
      disabledTools: disabledTools,
    );

    final client = context.read<McpRuntimeClient>();
    _writingEntries.add(entry.id);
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
      ToastUtils.showError(context, _toolSaveFailedMessage);
      await _reloadTruth();
      await _reloadCatalog();
    } finally {
      _writingEntries.remove(entry.id);
    }
  }

  /// The selection to send with a tool write, or null to keep the stored one.
  ///
  /// Disabling a tool only adds its exact name to `disabledTools`, so a
  /// connector keeps receiving tools it gains later. Enabling a tool the
  /// selection excludes pins an explicit include list of exactly the tools the
  /// user now sees enabled, because an include pattern can never be widened by
  /// a narrower exclude.
  ConnectorToolSelection? _selectionAfterEnabling({
    required ConnectorCatalogEntrySummary entry,
    required McpServerConfig config,
    required List<McpRuntimeTool> tools,
    required String toolName,
    required bool enabled,
    required List<String> disabledTools,
  }) {
    if (!enabled) return null;
    if (entry.toolSelection.includes(toolName)) return null;
    final enabledNames = <String>{
      for (final tool in tools)
        if (entry.toolSelection.includes(tool.name) &&
            !disabledTools.contains(tool.name))
          tool.name,
      toolName,
    }.toList()..sort();
    return ConnectorToolSelection(include: enabledNames);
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
    ConnectorCatalogEntrySummary entry,
    bool enabled,
  ) async {
    if (_writingEntries.contains(entry.id)) return;
    final config = _configs[entry.id.toLowerCase()];
    if (config == null) return;
    _writingEntries.add(entry.id);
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
      ToastUtils.showError(context, _connectorSaveFailedMessage);
      await _reloadTruth();
      await _reloadCatalog();
    } finally {
      _writingEntries.remove(entry.id);
    }
  }

  Future<void> _remove(ConnectorCatalogEntrySummary entry) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.mcpDeleteServer),
        content: Text(l10n.mcpDeleteConfirm(entry.name)),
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
    if (confirmed != true || !mounted) return;
    try {
      final snapshot = await context.read<McpRuntimeClient>().deleteServer(
        device: widget.device,
        scope: McpConfigScope.global,
        serverName: entry.id,
      );
      if (!mounted) return;
      setState(() {
        _applyServerSnapshot(snapshot);
        _states.remove(entry.id);
      });
      await _reloadCatalog();
      if (!mounted) return;
      ToastUtils.showSuccess(context, l10n.connectorsRemoved(entry.name));
    } catch (_) {
      if (!mounted) return;
      ToastUtils.showError(context, _removeFailedMessage);
      await _reloadTruth();
      await _reloadCatalog();
    }
  }

  // -------------------------------------------------------------- messages

  String _connectFailureMessage(String? code) {
    final l10n = AppLocalizations.of(context)!;
    return switch (code) {
      'connector_not_found' => l10n.connectorsErrorNotFound,
      'connector_client_required' => l10n.connectorsErrorClientRequired,
      'connector_client_invalid' => l10n.connectorsErrorClientInvalid,
      'connector_client_secret_required' =>
        l10n.connectorsErrorClientSecretRequired,
      'connector_registration_unavailable' =>
        l10n.connectorsErrorRegistrationUnavailable,
      'connector_redirect_mismatch' => l10n.connectorsErrorRedirectMismatch,
      'connector_scope_denied' => l10n.connectorsErrorScopeDenied,
      'connector_authorization_expired' =>
        l10n.connectorsErrorAuthorizationExpired,
      'connector_authorization_revoked' =>
        l10n.connectorsErrorAuthorizationRevoked,
      'connector_authorization_missing' =>
        l10n.connectorsErrorAuthorizationMissing,
      'connector_authorization_unavailable' =>
        l10n.connectorsErrorAuthorizationUnavailable,
      'connector_scope_required' => l10n.connectorsErrorScopeRequired,
      _ => l10n.connectorsConnectFailed,
    };
  }

  /// The localized meaning of one bounded flow failure.
  String _authorizationFailureMessage(String? code) {
    final l10n = AppLocalizations.of(context)!;
    return switch (code) {
      'scope_denied' => l10n.connectorsErrorScopeDenied,
      'redirect_mismatch' => l10n.connectorsErrorRedirectMismatch,
      'flow_expired' => l10n.connectorsErrorAuthorizationExpired,
      'authorization_revoked' => l10n.connectorsErrorAuthorizationRevoked,
      'registration_unavailable' => l10n.connectorsErrorRegistrationUnavailable,
      'invalid_client' => l10n.connectorsErrorClientInvalid,
      _ => l10n.connectorsConnectFailed,
    };
  }

  String _revokeFailureMessage(String? code) {
    final l10n = AppLocalizations.of(context)!;
    return switch (code) {
      'connector_authorization_missing' =>
        l10n.connectorsErrorAuthorizationMissing,
      _ => l10n.connectorsRevokeFailed,
    };
  }

  String get _revokeFailedMessage =>
      AppLocalizations.of(context)!.connectorsRevokeFailed;

  String get _connectFailedMessage =>
      AppLocalizations.of(context)!.connectorsConnectFailed;

  String get _toolSaveFailedMessage =>
      AppLocalizations.of(context)!.connectorsToolSaveFailed;

  String get _connectorSaveFailedMessage =>
      AppLocalizations.of(context)!.connectorsConnectorSaveFailed;

  String get _removeFailedMessage =>
      AppLocalizations.of(context)!.connectorsRemoveFailed;

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: SegmentedButton<ConnectorsSection>(
              key: const Key('connectors_section_btn'),
              segments: [
                ButtonSegment(
                  value: ConnectorsSection.directory,
                  icon: const Icon(Icons.apps_outlined, size: 18),
                  label: Text(
                    l10n.connectorsSectionDirectory,
                    key: const Key('connectors_section_directory'),
                  ),
                ),
                ButtonSegment(
                  value: ConnectorsSection.custom,
                  icon: const Icon(Icons.dns_outlined, size: 18),
                  label: Text(
                    l10n.connectorsSectionCustom,
                    key: const Key('connectors_section_custom'),
                  ),
                ),
              ],
              selected: {_section},
              onSelectionChanged: (selection) =>
                  setState(() => _section = selection.first),
            ),
          ),
        ),
        Expanded(
          child: _section == ConnectorsSection.directory
              ? _buildDirectory(context, l10n)
              : _buildCustomServers(context, l10n),
        ),
      ],
    );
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
    final filtered = _entries
        .where((entry) => entry.matchesQuery(_query))
        .toList(growable: false);
    return ConnectorDirectory(
      key: const Key('connectors_tab_directory'),
      entries: filtered,
      states: _states,
      query: _query,
      searchController: _searchController,
      onQueryChanged: (value) => setState(() => _query = value),
      onConnect: (entry) => unawaited(_connect(entry)),
      onToggleExpanded: (entry) => unawaited(_toggleExpanded(entry)),
      onRetryConnect: (entry) => unawaited(_connect(entry)),
      onCancelAuthorization: (entry) =>
          unawaited(_cancelAuthorization(entry)),
      onRetryTools: (entry) => unawaited(_loadTools(entry)),
      onToggleTool: (entry, tool, enabled) =>
          unawaited(_toggleTool(entry, tool, enabled)),
      onToggleEnabled: (entry, enabled) =>
          unawaited(_toggleEnabled(entry, enabled)),
      onRemove: (entry) => unawaited(_remove(entry)),
      onReauthorize: (entry) => unawaited(_connect(entry)),
      onRevoke: (entry) => unawaited(_revoke(entry)),
    );
  }

  Widget _buildCustomServers(BuildContext context, AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
          child: Text(
            l10n.connectorsCustomSectionHint,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: McpServerManagementScreen(
            key: const Key('connectors_custom_servers'),
            device: widget.device,
            embedded: true,
            hiddenServerNames: {
              for (final entry in _entries) entry.id,
            },
          ),
        ),
      ],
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
