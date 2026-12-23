import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';

/// The tools state the host owns for one connector.
class ConnectorToolsView {
  const ConnectorToolsView({
    this.tools = const <McpRuntimeTool>[],
    this.loading = false,
    this.failed = false,
    this.loaded = false,
  });

  static const ConnectorToolsView idle = ConnectorToolsView();

  final List<McpRuntimeTool> tools;
  final bool loading;
  final bool failed;

  /// Whether a successful read has produced this tool list at least once.
  final bool loaded;
}

/// Everything the connector surfaces need to render one entry, besides the item.
class ConnectorEntryState {
  const ConnectorEntryState({
    this.config,
    this.tools = ConnectorToolsView.idle,
    this.connecting = false,
    this.authorizing = false,
    this.failure,
  });

  static const ConnectorEntryState idle = ConnectorEntryState();

  /// The daemon configuration backing this entry, when it is installed.
  final McpServerConfig? config;

  final ConnectorToolsView tools;
  final bool connecting;

  /// Whether a browser sign-in is in flight for this entry.
  final bool authorizing;

  /// A bounded, already-localized failure message for this entry.
  final String? failure;

  ConnectorEntryState copyWith({
    McpServerConfig? config,
    ConnectorToolsView? tools,
    bool? connecting,
    bool? authorizing,
    String? failure,
    bool clearFailure = false,
    bool clearConfig = false,
  }) => ConnectorEntryState(
    config: clearConfig ? null : config ?? this.config,
    tools: tools ?? this.tools,
    connecting: connecting ?? this.connecting,
    authorizing: authorizing ?? this.authorizing,
    failure: clearFailure ? null : failure ?? this.failure,
  );
}
