import 'dart:async';

import 'package:path/path.dart' as p;

import '../../../capabilities/mcp/mcp_server_config.dart';
import '../../../capabilities/mcp/sanad_settings_store.dart';
import '../../../capabilities/mcp/workspace_settings_home.dart';
import '../sanad_command.dart';

/// Command to inspect and manage Model Context Protocol (MCP) servers.
class McpCommand extends SanadCommand {
  McpCommand({super.customAction}) {
    addSubcommand(
      McpListCommand(
        customAction: customAction != null ? (cmd) => customAction!(cmd) : null,
      ),
    );
  }

  @override
  String get name => 'mcp';

  @override
  String get description =>
      'Inspect and manage Model Context Protocol (MCP) servers';

  @override
  String get invocation => 'sanad mcp <subcommand> [options]';

  @override
  Future<int> execute() async {
    printUsage();
    return 0;
  }
}

/// `sanad mcp list`: the user-scope MCP servers the selected Home configures.
///
/// The listing reads the same document the daemon reads
/// (`<SANAD_HOME>/mcp_config.json`) and names its path, so the answer always
/// describes the Home that was actually selected.
class McpListCommand extends SanadCommand {
  McpListCommand({super.customAction});

  @override
  String get name => 'list';

  @override
  String get description => 'List configured MCP servers and their status';

  @override
  Future<int> execute() async {
    final home = sanadHome;
    final documentPath = p.join(
      home,
      WorkspaceSettingsHome.connectorDocumentName,
    );
    final List<McpServerConfig> servers;
    try {
      servers = await SanadSettingsStore(
        homeDirectoryPath: home,
      ).readUserMcpServers();
    } catch (error) {
      stderrSink.writeln(
        'Failed to read MCP servers from $documentPath: $error',
      );
      return 1;
    }

    stdoutSink.writeln('External MCP servers ($documentPath):');
    if (servers.isEmpty) {
      stdoutSink.writeln('  (none configured)');
      return 0;
    }
    for (final server in servers) {
      stdoutSink.writeln('  - ${_describe(server)}');
    }
    return 0;
  }

  /// One server on one line: what it is called, whether it may run, how it
  /// connects, and where it points.
  static String _describe(McpServerConfig server) {
    final target = server.serverUrl.trim().isNotEmpty
        ? server.serverUrl.trim()
        : (server.command ?? '').trim();
    return [
      server.name,
      server.enabled ? 'enabled' : 'disabled',
      server.transport.displayName,
      if (target.isNotEmpty) target,
    ].join(', ');
  }
}
