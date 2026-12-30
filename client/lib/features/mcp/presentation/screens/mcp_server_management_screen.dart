import 'dart:async';
import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_failure_copy.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/mcp_advanced_json_dialog.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/mcp_server_card.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/utils/toast_utils.dart';

enum _McpConfigSource { global, workspace, effective }

enum _McpTransportFilter { all, stdio, remote }

class McpServerManagementScreen extends StatefulWidget {
  const McpServerManagementScreen({
    super.key,
    this.device,
    this.workspaceId,
    this.workspaceName,
    this.embedded = false,
    this.hiddenServerNames = const <String>{},
    this.initialSnapshot,
  });

  final DeviceConfig? device;
  final String? workspaceId;
  final String? workspaceName;
  final bool embedded;

  /// An authoritative snapshot the host already holds.
  ///
  /// The Connectors tab passes its current projection (device-scoped or
  /// workspace-scoped), read for the same scope this screen opens for, so
  /// opening management shows the same daemon truth without a second
  /// `list_mcp_servers` round trip.
  final McpRuntimeSnapshot? initialSnapshot;

  /// Server names another surface already owns.
  ///
  /// The Connectors tab passes its catalog entry ids so a catalog connector has
  /// exactly one writable card: the directory card. The default is empty, so
  /// every other host renders the unchanged list.
  final Set<String> hiddenServerNames;

  @override
  State<McpServerManagementScreen> createState() => _McpServerManagementScreenState();
}

class _McpServerManagementScreenState extends State<McpServerManagementScreen> {
  final WorkspaceToolRuntimeContext _workspaceRuntimeContext = getIt<WorkspaceToolRuntimeContext>();

  final Map<String, bool> _activeConnections = {};
  final Map<String, List<McpRuntimeTool>> _serverTools = {};
  final Map<String, String> _connectionErrors = {};
  final Map<String, bool> _isConnecting = {};
  final Set<String> _expandedServerIds = {};
  final Map<String, _McpConfigSource> _effectiveOrigins = {};

  _McpConfigSource _source = _McpConfigSource.global;
  _McpTransportFilter _transportFilter = _McpTransportFilter.all;

  bool _isLoading = true;
  bool _mutating = false;
  bool _mutated = false;
  int _connectionRefreshCycle = 0;

  String? _workspaceId;
  String? _workspaceName;
  List<McpServerConfig> _globalServers = const [];
  List<McpServerConfig> _workspaceServers = const [];
  List<McpServerConfig> _effectiveServers = const [];
  McpRuntimeSnapshot? _snapshot;

  @override
  void initState() {
    super.initState();
    if (widget.workspaceId != null) {
      _source = _McpConfigSource.workspace;
    }
    final initial = widget.initialSnapshot;
    // The caller's snapshot was loaded for the same workspace this screen was
    // opened for, so it is already the projection to show. Re-reading it would
    // make a plain open-and-back reload the whole connectors surface.
    if (initial != null &&
        (widget.workspaceId != null ||
            _workspaceRuntimeContext.activeWorkspace == null)) {
      _workspaceId = widget.workspaceId ?? initial.workspaceId;
      _workspaceName =
          widget.workspaceName ?? _workspaceRuntimeContext.activeWorkspace?.name;
      _applySnapshot(initial);
      _isLoading = false;
      return;
    }
    unawaited(_loadData());
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);

    if (!_deviceOnline) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    try {
      final workspace = _workspaceRuntimeContext.activeWorkspace;
      _workspaceId = widget.workspaceId ?? (workspace?.id.trim().isNotEmpty == true ? workspace!.id.trim() : null);
      _workspaceName = widget.workspaceName ?? workspace?.name;
      _applySnapshot(
        await context.read<McpRuntimeClient>().listServers(
          device: _targetDevice,
          workspaceId: _workspaceId,
        ),
      );
      _clearConnections();
      _inspectExpandedServers();
    } catch (error) {
      if (mounted) {
        ToastUtils.showError(
          context,
          AppLocalizations.of(context)!.inspectionFailureMessage(
            error is DeviceCommandException ? error.code : null,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _rebuildEffectiveOrigins() {
    _effectiveOrigins.clear();
    final effectiveSection = _snapshot?.effective;
    if (effectiveSection == null) {
      return;
    }

    for (final server in effectiveSection.servers) {
      switch (server.source) {
        case 'workspace':
          _effectiveOrigins[server.name] = _McpConfigSource.workspace;
          break;
        case 'global':
          _effectiveOrigins[server.name] = _McpConfigSource.global;
          break;
      }
    }
  }

  void _applySnapshot(McpRuntimeSnapshot snapshot) {
    _snapshot = snapshot;
    _workspaceId = snapshot.workspaceId ?? _workspaceId;
    // A daemon snapshot carries no server id, so each parse mints a new
    // one. Keep the previous id for a server the same section still names:
    // expansion and inspection state key on it, and losing it would leave
    // an expanded card showing no inspection after a reload.
    List<McpServerConfig> preserved(
      List<McpRuntimeServerEntry> entries,
      List<McpServerConfig> previous,
    ) {
      final previousIds = <String, String>{
        for (final server in previous)
          server.name.trim().toLowerCase(): server.id,
      };
      return entries.map((entry) {
        final config = entry.config;
        final previousId = previousIds[config.name.trim().toLowerCase()];
        return previousId == null || previousId == config.id
            ? config
            : config.copyWith(id: previousId);
      }).toList(growable: false);
    }

    _globalServers = preserved(snapshot.global.servers, _globalServers);
    _workspaceServers = preserved(snapshot.workspace.servers, _workspaceServers);
    _effectiveServers = preserved(snapshot.effective.servers, _effectiveServers);
    _rebuildEffectiveOrigins();
  }

  List<McpServerConfig> get _currentServers {
    final base = switch (_source) {
      _McpConfigSource.global => _globalServers,
      _McpConfigSource.workspace => _workspaceServers,
      _McpConfigSource.effective => _effectiveServers,
    };

    final hidden = {
      for (final name in widget.hiddenServerNames) name.trim().toLowerCase(),
    };
    return base
        .where((server) => !hidden.contains(server.name.trim().toLowerCase()))
        .where(_matchesTransportFilter)
        .toList(growable: false);
  }

  bool _matchesTransportFilter(McpServerConfig server) {
    return switch (_transportFilter) {
      _McpTransportFilter.all => true,
      _McpTransportFilter.stdio => server.detectedTransport == McpTransportType.stdio,
      _McpTransportFilter.remote =>
        server.detectedTransport == McpTransportType.sse || server.detectedTransport == McpTransportType.streamableHttp,
    };
  }

  void _clearConnections() {
    _connectionRefreshCycle++;
    _activeConnections.clear();
    _serverTools.clear();
    _connectionErrors.clear();
    _isConnecting.clear();
  }

  /// Re-inspects only the cards the user has open, so a reload after a
  /// mutation keeps an expanded card's tools without probing every enabled
  /// server again.
  void _inspectExpandedServers() {
    if (!_deviceOnline) return;
    for (final server in _currentServers) {
      if (!server.enabled || !_expandedServerIds.contains(server.id)) continue;
      unawaited(_connectToServer(server));
    }
  }

  Future<void> _connectToServer(McpServerConfig config) async {
    if (!config.enabled || _isConnecting[config.id] == true) {
      return;
    }
    final cycle = _connectionRefreshCycle;
    if (mounted) {
      setState(() {
        _isConnecting[config.id] = true;
        _connectionErrors.remove(config.id);
      });
    }

    try {
      final result = await context.read<McpRuntimeClient>().inspectServer(
        device: _targetDevice,
        serverName: config.name,
        scope: _currentScope,
        workspaceId: _workspaceId,
      );

      if (mounted && cycle == _connectionRefreshCycle) {
        setState(() {
          if (result.success) {
            _activeConnections[config.id] = true;
            _serverTools[config.id] = result.tools;
          } else {
            _activeConnections.remove(config.id);
            _serverTools.remove(config.id);
            _connectionErrors[config.id] = AppLocalizations.of(context)!
                .inspectionFailureMessage(result.errorCode);
          }
          _isConnecting[config.id] = false;
        });
      }
    } catch (e) {
      if (mounted && cycle == _connectionRefreshCycle) {
        setState(() {
          _connectionErrors[config.id] = AppLocalizations.of(context)!
              .inspectionFailureMessage(
                e is DeviceCommandException ? e.code : null,
              );
          _isConnecting[config.id] = false;
        });
      }
    }
  }

  void _toggleExpanded(McpServerConfig server) {
    final expanding = !_expandedServerIds.contains(server.id);
    setState(() {
      if (expanding) {
        _expandedServerIds.add(server.id);
      } else {
        _expandedServerIds.remove(server.id);
      }
    });
    if (expanding &&
        server.enabled &&
        !_activeConnections.containsKey(server.id) &&
        _isConnecting[server.id] != true &&
        !_connectionErrors.containsKey(server.id)) {
      unawaited(_connectToServer(server));
    }
  }

  Future<void> _disconnectServer(String serverId) async {
    if (mounted) {
      setState(() {
        _activeConnections.remove(serverId);
        _serverTools.remove(serverId);
        _connectionErrors.remove(serverId);
        _isConnecting.remove(serverId);
      });
    }
  }

  Future<void> _persistServer(McpServerConfig server) async {
    final snapshot = await context.read<McpRuntimeClient>().saveServer(
      device: _targetDevice,
      scope: _currentScope,
      workspaceId: _editableWorkspacePath,
      config: server,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _mutated = true;
      _applySnapshot(snapshot);
    });
  }

  Future<void> _toggleServerEnabled(McpServerConfig server, bool enabled) async {
    if (!_canEditCurrentSource) {
      return;
    }
    await _persistServer(server.copyWith(enabled: enabled));
    if (!enabled) {
      await _disconnectServer(server.id);
    }
    await _loadData();
  }

  Future<void> _toggleToolEnabled(McpServerConfig server, String toolName, bool enabled) async {
    if (!_canEditCurrentSource) {
      return;
    }

    final disabledTools = List<String>.from(server.disabledTools);
    if (enabled) {
      disabledTools.remove(toolName);
    } else if (!disabledTools.contains(toolName)) {
      disabledTools.add(toolName);
    }

    await _persistServer(server.copyWith(disabledTools: disabledTools));
    await _loadData();
  }

  Future<void> _deleteServer(McpServerConfig server) async {
    if (!_canEditCurrentSource || _mutating || !_deviceOnline) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(AppLocalizations.of(context)!.mcpDeleteServer),
        content: Text(AppLocalizations.of(context)!.mcpDeleteConfirm(server.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppLocalizations.of(context)!.mcpCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(AppLocalizations.of(context)!.mcpDelete),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) {
      return;
    }

    setState(() => _mutating = true);
    try {
      final snapshot = await context.read<McpRuntimeClient>().deleteServer(
        device: _targetDevice,
        scope: _currentScope,
        workspaceId: _editableWorkspacePath,
        serverName: server.name,
      );
      await _disconnectServer(server.id);
      if (mounted) {
        setState(() {
          _mutated = true;
          _applySnapshot(snapshot);
        });
      }
    } catch (error) {
      await _loadData();
      if (mounted) {
        ToastUtils.showError(
          context,
          AppLocalizations.of(context)!.inspectionFailureMessage(
            error is DeviceCommandException ? error.code : null,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  Future<void> _openEditServer(McpServerConfig server) async {
    final source = _source == _McpConfigSource.effective
        ? _effectiveOrigins[server.name] ?? _McpConfigSource.global
        : _source;
    final result = await context.push(
      AppRoutes.addMcpServer,
      extra: {..._extraForSource(source), 'initialConfig': server},
    );
    if (result != null) {
      _mutated = true;
      await _loadData();
    }
  }

  Future<void> _exportServer(McpServerConfig server) async {
    try {
      final result = await context.read<McpRuntimeClient>().exportServers(
        device: _targetDevice,
        serverNames: [server.name],
        scope: _currentScope,
        workspaceId: _workspaceId,
      );
      await Clipboard.setData(ClipboardData(text: result.json));
      if (mounted) {
        ToastUtils.showSuccess(
          context,
          AppLocalizations.of(context)!.mcpCopiedRedacted,
        );
      }
    } catch (error) {
      if (mounted) {
        ToastUtils.showError(
          context,
          AppLocalizations.of(context)!.inspectionFailureMessage(
            error is DeviceCommandException ? error.code : null,
          ),
        );
      }
    }
  }

  Future<void> _editAdvancedJson(McpServerConfig server) async {
    final source = _source == _McpConfigSource.effective
        ? _effectiveOrigins[server.name] ?? _McpConfigSource.global
        : _source;
    final scope = source == _McpConfigSource.workspace ? McpConfigScope.workspace : McpConfigScope.global;
    final workspaceId = source == _McpConfigSource.workspace ? _workspaceId : null;
    try {
      final document = await context.read<McpRuntimeClient>().readAdvanced(
        device: _targetDevice,
        serverName: server.name,
        scope: scope,
        workspaceId: workspaceId,
      );
      if (!mounted) return;
      final saved = await showMcpAdvancedJsonDialog(
        context: context,
        device: _targetDevice,
        server: server,
        scope: scope,
        workspaceId: workspaceId,
        document: document,
      );
      if (saved == true) {
        _mutated = true;
        await _loadData();
      }
    } catch (error) {
      if (mounted) {
        ToastUtils.showError(
          context,
          AppLocalizations.of(context)!.inspectionFailureMessage(
            error is DeviceCommandException ? error.code : null,
          ),
        );
      }
    }
  }

  Future<void> _openAddServer() async {
    if (!_deviceOnline || _mutating) {
      return;
    }
    if (_source == _McpConfigSource.effective) {
      if (_workspaceId == null) {
        final result = await context.push(
          AppRoutes.addMcpServer,
          extra: _extraForSource(_McpConfigSource.global),
        );
        if (result != null) {
          _mutated = true;
          await _loadData();
        }
        return;
      }

      final choice = await showModalBottomSheet<_McpConfigSource>(
        context: context,
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.public),
                title: Text(AppLocalizations.of(context)!.mcpAddToDevice),
                onTap: () => Navigator.pop(context, _McpConfigSource.global),
              ),
              ListTile(
                leading: const Icon(Icons.workspaces_outline),
                title: Text(
                  AppLocalizations.of(context)!.mcpAddToScope(
                    _workspaceName ?? AppLocalizations.of(context)!.workspaceLabel,
                  ),
                ),
                onTap: () => Navigator.pop(context, _McpConfigSource.workspace),
              ),
            ],
          ),
        ),
      );

      if (choice == null) {
        return;
      }

      final result = await context.push(
        AppRoutes.addMcpServer,
        extra: _extraForSource(choice),
      );
      if (result != null) {
        _mutated = true;
        await _loadData();
      }
      return;
    }

    final result = await context.push(
      AppRoutes.addMcpServer,
      extra: _extraForSource(_source),
    );
    if (result != null) {
      _mutated = true;
      await _loadData();
    }
  }

  Map<String, dynamic> _extraForSource(_McpConfigSource source) {
    return switch (source) {
      _McpConfigSource.global => {
        'device': _targetDevice,
        'scope': McpConfigScope.global,
      },
      _McpConfigSource.workspace => {
        'device': _targetDevice,
        'workspaceId': _workspaceId,
        'scope': McpConfigScope.workspace,
      },
      _McpConfigSource.effective => {
        'device': _targetDevice,
        'scope': McpConfigScope.global,
      },
    };
  }

  bool get _canEditCurrentSource {
    if (_source == _McpConfigSource.effective) {
      return false;
    }
    if (_source == _McpConfigSource.workspace && (_workspaceId == null || _workspaceId!.isEmpty)) {
      return false;
    }
    return true;
  }

  String? get _editableWorkspacePath {
    return _source == _McpConfigSource.workspace ? _workspaceId : null;
  }

  McpConfigScope get _currentScope {
    return switch (_source) {
      _McpConfigSource.global => McpConfigScope.global,
      _McpConfigSource.workspace => McpConfigScope.workspace,
      _McpConfigSource.effective => McpConfigScope.effective,
    };
  }

  DeviceConfig get _targetDevice {
    final explicit = widget.device;
    if (explicit != null) return explicit;
    final state = context.read<DeviceCubit>().state;
    if (state is DeviceActive) return state.activeAgent;
    throw StateError(AppLocalizations.of(context)!.mcpSelectDeviceFirst);
  }

  bool get _deviceOnline {
    try {
      return _targetDevice.isOnline;
    } catch (_) {
      return false;
    }
  }

  bool get _canMutate => _deviceOnline && !_mutating && _canEditCurrentSource;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = Stack(
      children: [
        Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.embedded)
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        key: const ValueKey('add-mcp-server'),
                        onPressed: _deviceOnline && !_mutating ? _openAddServer : null,
                        icon: const Icon(Icons.add),
                        label: Text(AppLocalizations.of(context)!.mcpAddToList),
                      ),
                    ),
                  if (widget.embedded && _workspaceId != null) const SizedBox(height: 12),
                  if (_workspaceId != null)
                    SegmentedButton<_McpConfigSource>(
                      key: const Key('mcp_scope_segment_btn'),
                      segments: [
                        ButtonSegment(
                          value: _McpConfigSource.global,
                          label: Text(AppLocalizations.of(context)!.mcpScopeDevice),
                          icon: const Icon(Icons.computer_outlined),
                        ),
                        ButtonSegment(
                          value: _McpConfigSource.workspace,
                          label: Text(
                            _workspaceName ??
                                AppLocalizations.of(context)!.workspaceLabel,
                          ),
                          icon: const Icon(Icons.workspaces_outline),
                          enabled: _workspaceId != null,
                        ),
                        ButtonSegment(
                          value: _McpConfigSource.effective,
                          label: Text(AppLocalizations.of(context)!.mcpEffective),
                          icon: Icon(Icons.merge_type),
                        ),
                      ],
                      selected: {_source},
                      onSelectionChanged: (selection) {
                        setState(() {
                          _source = selection.first;
                          _clearConnections();
                        });
                        _inspectExpandedServers();
                      },
                    ),
                  if (_source == _McpConfigSource.effective && _overriddenDeviceServers.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      AppLocalizations.of(context)!.mcpOverriddenServers(
                        _overriddenDeviceServers.join(', '),
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  SegmentedButton<_McpTransportFilter>(
                    segments: [
                      ButtonSegment(
                        value: _McpTransportFilter.all,
                        label: Text(AppLocalizations.of(context)!.mcpFilterAll),
                      ),
                      ButtonSegment(
                        value: _McpTransportFilter.stdio,
                        label: Text(AppLocalizations.of(context)!.mcpFilterStdio),
                      ),
                      ButtonSegment(
                        value: _McpTransportFilter.remote,
                        label: Text(AppLocalizations.of(context)!.mcpRemote),
                      ),
                    ],
                    selected: {_transportFilter},
                    onSelectionChanged: (selection) {
                      setState(() {
                        _transportFilter = selection.first;
                        _clearConnections();
                      });
                      _inspectExpandedServers();
                    },
                  ),
                ],
              ),
            ),
            Expanded(child: _buildServerPane(context)),
          ],
        ),
        if (_isLoading)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                color: theme.colorScheme.surface.withValues(alpha: 0.72),
                alignment: Alignment.center,
                child: const AppProgressIndicator(),
              ),
            ),
          ),
      ],
    );
    if (widget.embedded) return body;
    final canPop = Navigator.of(context).canPop();
    final scaffold = Scaffold(
      key: const Key('mcp_server_management_screen'),
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        leading: canPop
            ? BackButton(
                key: const Key('mcp_server_management_back'),
                onPressed: () => Navigator.of(context).maybePop(),
              )
            : null,
        title: Text(
          AppLocalizations.of(context)!.connectorsSectionCustom,
        ),
        actions: [
          IconButton(
            onPressed: _deviceOnline && !_mutating ? _openAddServer : null,
            icon: const Icon(Icons.add),
            tooltip: AppLocalizations.of(context)!.mcpAddServerTitle,
          ),
        ],
      ),
      body: body,
    );
    if (!canPop) return scaffold;
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !mounted) return;
        Navigator.of(context).pop(_mutated);
      },
      child: scaffold,
    );
  }

  Widget _buildServerPane(BuildContext context) {
    if (!_deviceOnline) {
      return _buildEmptyMessage(
        context,
        AppLocalizations.of(context)!.mcpDeviceOffline,
      );
    }
    if (_source == _McpConfigSource.workspace && _workspaceId == null) {
      return _buildEmptyMessage(
        context,
        AppLocalizations.of(context)!.mcpSelectWorkspaceFirst,
      );
    }

    final servers = _currentServers;
    if (servers.isEmpty) {
      return _buildEmptyMessage(
        context,
        AppLocalizations.of(context)!.mcpNoServers,
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: servers.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) => _buildServerCard(context, servers[index]),
    );
  }

  Widget _buildServerCard(BuildContext context, McpServerConfig server) {
    final isExpanded = _expandedServerIds.contains(server.id);
    return McpServerCard(
      server: server,
      isConnected: _activeConnections.containsKey(server.id),
      isConnecting: _isConnecting[server.id] == true,
      error: _connectionErrors[server.id],
      inspected:
          _activeConnections.containsKey(server.id) ||
          _connectionErrors.containsKey(server.id),
      tools: _serverTools[server.id] ?? const <McpRuntimeTool>[],
      isExpanded: isExpanded,
      originLabel: _source == _McpConfigSource.effective
          ? _originLabel(context, server)
          : null,
      showEdit: _source != _McpConfigSource.effective || _effectiveOrigins.containsKey(server.name),
      canEditCurrentSource: _canEditCurrentSource,
      canTestOrEdit: _deviceOnline && !_mutating,
      canMutate: _canMutate,
      onToggleExpanded: () => _toggleExpanded(server),
      onToggleEnabled: (value) => _toggleServerEnabled(server, value),
      onToggleTool: (toolName, value) => _toggleToolEnabled(server, toolName, value),
      onTest: () => _connectToServer(server),
      onEdit: () => _openEditServer(server),
      onExport: () => unawaited(_exportServer(server)),
      onEditJson: () => unawaited(_editAdvancedJson(server)),
      onDelete: () => _deleteServer(server),
    );
  }

  Widget _buildEmptyMessage(BuildContext context, String message) {
    return Center(
      child: Text(
        message,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  String _originLabel(BuildContext context, McpServerConfig server) {
    final l10n = AppLocalizations.of(context)!;
    return switch (_effectiveOrigins[server.name]) {
      _McpConfigSource.workspace => l10n.workspaceLabel,
      _McpConfigSource.global => l10n.mcpScopeDevice,
      _ => l10n.mcpUnknown,
    };
  }

  Set<String> get _overriddenDeviceServers {
    final workspaceNames = _workspaceServers.map((server) => server.name.trim().toLowerCase()).toSet();
    return _globalServers
        .where((server) => workspaceNames.contains(server.name.trim().toLowerCase()))
        .map((server) => server.name)
        .toSet();
  }
}
