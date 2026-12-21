import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../capabilities/mcp/mcp_server_config.dart';
import '../../../capabilities/mcp/sanad_settings_store.dart';
import '../../../core/sanad_home/sanad_home_bootstrap.dart';
import '../sanad_command.dart';

/// The Home document that holds MCP server definitions.
const String mcpConfigDocumentName = 'mcp_config.json';

/// Command to inspect the MCP servers configured in the selected Sanad Home.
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
  String get description => 'Inspect MCP servers configured in the Sanad Home';

  @override
  String get invocation => 'sanad mcp <subcommand> [options]';

  /// This family accepts no positional arguments, so any unrecognized verb is a
  /// caller mistake rather than a request to print usage and succeed.
  @override
  String? unknownSubcommandMessage(String verb) =>
      'Unknown subcommand "$verb" for "sanad mcp". '
      'Run "sanad mcp list" to list configured MCP servers.';

  /// `sanad mcp` without a verb only describes the surface; it never lists.
  /// [McpListCommand] is the one owner of the listing.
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
  McpListCommand({super.customAction}) {
    addCommonOptions(argParser);
  }

  @override
  String get name => 'list';

  @override
  String get description => 'List MCP servers configured in the Sanad Home';

  @override
  Future<int> execute() async {
    final boundary = SanadHomeBootstrap.atRoot(
      sanadHome,
      scope: SanadHomeScope.identity,
    );
    final documentPath = boundary.child(mcpConfigDocumentName);
    final document = File(documentPath);
    final present = document.existsSync();

    final servers = <McpServerConfig>[];
    if (present) {
      final text = document.readAsStringSync();
      if (text.trim().isNotEmpty) {
        final Object? decoded;
        try {
          decoded = jsonDecode(text);
        } on FormatException catch (error) {
          stderrSink.writeln(
            'Error: $documentPath is not valid JSON: ${error.message}',
          );
          return 1;
        }
        if (decoded is! Map) {
          stderrSink.writeln('Error: $documentPath is not a JSON object.');
          return 1;
        }
        servers.addAll(
          const SanadSettingsStore().parseMcpServersDocument(
            Map<String, dynamic>.from(decoded),
          ),
        );
      }
    }

    final out = stdoutSink;
    out.writeln('Configured MCP Servers:');
    out.writeln('  Document: $documentPath${present ? '' : ' (not present)'}');
    if (servers.isEmpty) {
      out.writeln('  No MCP servers are configured in this document.');
      return 0;
    }

    const headers = ['NAME', 'TRANSPORT', 'TARGET'];
    final rows = <List<String>>[
      for (final server in servers)
        [server.name, server.transport.name, _targetOf(server)],
    ];
    final widths = <int>[for (final header in headers) header.length];
    for (final row in rows) {
      for (var index = 0; index < headers.length; index++) {
        if (row[index].length > widths[index]) {
          widths[index] = row[index].length;
        }
      }
    }
    out.writeln(
      '  ${'NAME'.padRight(widths[0])}  '
      '${'TRANSPORT'.padRight(widths[1])}  TARGET',
    );
    for (final row in rows) {
      out.writeln(
        '  ${row[0].padRight(widths[0])}  '
        '${row[1].padRight(widths[1])}  ${row[2]}',
      );
    }
    return 0;
  }

  /// The configured target: the executable of a local command, or the endpoint
  /// of a remote server. Arguments, environment and headers stay out of the
  /// listing so no stored value can reach a terminal or a log.
  static String _targetOf(McpServerConfig server) {
    final command = server.command?.trim() ?? '';
    if (command.isNotEmpty) return command;
    final url = server.serverUrl.trim();
    return url.isEmpty ? '-' : url;
  }
}
