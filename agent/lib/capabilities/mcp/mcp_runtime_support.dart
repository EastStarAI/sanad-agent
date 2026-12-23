import 'dart:async';
import 'dart:convert';

import 'package:mcp_client/mcp_client.dart';

import '../../engine/runtime/run_cancellation_scope.dart';
import '../models/local_tool_spec.dart';
import 'mcp_server_config.dart';

/// Raised when a run-scoped cancellation ends a managed MCP operation.
class McpToolCancelled implements Exception {
  const McpToolCancelled();

  @override
  String toString() => 'MCP tool execution was cancelled.';
}

/// Completes with [future] unless [scope] closes first.
///
/// The underlying MCP transport future may settle later, but the serialized
/// call no longer waits for it, so a cancelled run can release its per-server
/// execution tail immediately.
Future<T> raceMcpCancellation<T>(
  Future<T> future,
  RunCancellationScope? scope,
) {
  if (scope == null) return future;
  if (!scope.isPublicationOpen) {
    return Future<T>.error(const McpToolCancelled());
  }
  return Future.any<T>([
    future,
    scope.whenCancelled.then<T>((_) => throw const McpToolCancelled()),
  ]);
}

/// Returns true when two connector configs cannot share a live connection.
bool isMcpConnectionConfigChanged(
  McpServerConfig oldConfig,
  McpServerConfig newConfig,
) {
  if (oldConfig.command != newConfig.command ||
      oldConfig.serverUrl != newConfig.serverUrl ||
      oldConfig.transport != newConfig.transport ||
      oldConfig.protocolEra != newConfig.protocolEra ||
      oldConfig.authType != newConfig.authType ||
      oldConfig.bearerTokenRef != newConfig.bearerTokenRef ||
      oldConfig.oauthAccessTokenRef != newConfig.oauthAccessTokenRef ||
      oldConfig.oauthRefreshTokenRef != newConfig.oauthRefreshTokenRef ||
      oldConfig.oauthClientSecretRef != newConfig.oauthClientSecretRef) {
    return true;
  }
  Map<String, String> encodableSecretArgs(Map<int, String> values) => {
    for (final entry in values.entries) entry.key.toString(): entry.value,
  };
  return jsonEncode(oldConfig.args) != jsonEncode(newConfig.args) ||
      jsonEncode(encodableSecretArgs(oldConfig.secretArgs)) !=
          jsonEncode(encodableSecretArgs(newConfig.secretArgs)) ||
      jsonEncode(oldConfig.env) != jsonEncode(newConfig.env) ||
      jsonEncode(oldConfig.secretEnv) != jsonEncode(newConfig.secretEnv) ||
      jsonEncode(oldConfig.headers) != jsonEncode(newConfig.headers) ||
      jsonEncode(oldConfig.secretHeaders) !=
          jsonEncode(newConfig.secretHeaders);
}

/// Cached tool offerings for one connector under its configuration fingerprint.
final class McpServerToolSpecsCacheEntry {
  const McpServerToolSpecsCacheEntry({
    required this.fingerprint,
    required this.specs,
    this.failed = false,
  });

  final String fingerprint;
  final List<LocalToolSpec> specs;

  /// True when the last discovery for this configuration failed, so the empty
  /// [specs] is an error answer rather than a connector exposing no tools.
  final bool failed;
}

/// Projects one connector's discovered tools into the per-turn tool specs.
///
/// A tool the connector selection excludes is absent from the offering, so the
/// model-facing catalog and executor see the same set.
List<LocalToolSpec> mcpToolSpecsForServer(
  McpServerConfig server,
  List<Tool> tools,
) => [
  for (final tool in tools)
    if (server.isToolSelected(tool.name))
      LocalToolSpec(
        name: 'mcp__${server.name}__${tool.name}',
        displayName: tool.name,
        description: tool.description ?? '',
        inputSchema: Map<String, dynamic>.from(tool.inputSchema),
        source: {
          'type': 'mcp_server',
          'id': server.name,
          'original_name': tool.name,
        },
        category: 'mcp',
        workspaceRequired: false,
        approval: const {'mode': 'default', 'sensitive': true},
        execution: const {'target': 'local_runtime', 'timeout_ms': 60000},
        serverName: server.name,
      ),
];

/// Splits `mcp__<server>__<tool>` into its server and tool names.
({String serverName, String toolName}) resolveMcpToolName(
  String namespacedToolName,
) {
  if (!namespacedToolName.startsWith('mcp__')) {
    throw FormatException(
      'Expected an MCP tool name, got: $namespacedToolName',
    );
  }

  final segments = namespacedToolName.split('__');
  if (segments.length < 3) {
    throw FormatException('Invalid MCP tool namespace: $namespacedToolName');
  }

  return (serverName: segments[1], toolName: segments.sublist(2).join('__'));
}

/// Formats a tool result content list into text or compact JSON metadata.
String formatMcpToolResult(
  dynamic result,
  String toolName,
  String serverName,
) {
  final buffer = StringBuffer();
  for (final chunk in result.content) {
    String? text;
    try {
      text = (chunk as dynamic).text?.toString();
    } catch (_) {}
    text ??= chunk.toString();
    final cleanText = text.trim();
    if (cleanText.isNotEmpty) {
      if (buffer.isNotEmpty) {
        buffer.writeln();
      }
      buffer.write(cleanText);
    }
  }

  if (buffer.isEmpty) {
    return jsonEncode({
      'ok': result.isError != true,
      'tool': toolName,
      'server': serverName,
    });
  }
  return buffer.toString().trimRight();
}

final RegExp _credentialPattern = RegExp(
  r'(ghp_[A-Za-z0-9_]{1,255}|sk-[A-Za-z0-9_]{1,255}|Bearer\s+\S+|token=[^\s&,;"]+|password=[^\s&,;"]+|API_KEY=[^\s&,;"]+|secret=[^\s&,;"]+)',
  caseSensitive: false,
);

/// Replaces credential-looking substrings in [error] with `[REDACTED]`.
String sanitizeMcpError(dynamic error) {
  final text = error.toString();
  return text.replaceAll(_credentialPattern, '[REDACTED]');
}

/// Bounded, credential-sanitized description of an underlying failure.
///
/// Never surfaces a server's arbitrary `data` payload: it can echo answer
/// values. Keeps the runtime type, protocol code, and message only.
String describeMcpFailureCause(
  Object error, {
  required int maxLength,
}) {
  final raw = error is McpError
      ? '${error.code != null ? '${error.code} ' : ''}${error.message}'
      : error.toString();
  final sanitized = sanitizeMcpError(
    raw,
  ).replaceAll(RegExp(r'\s+'), ' ').trim();
  return '${error.runtimeType}: ${_boundCauseText(sanitized, maxLength)}';
}

String _boundCauseText(String value, int maxLength) {
  if (value.isEmpty) return '(no message)';
  if (value.length <= maxLength) return value;
  final buffer = StringBuffer();
  final limit = maxLength - 3;
  var length = 0;
  for (final rune in value.runes) {
    final runeLength = rune > 0xFFFF ? 2 : 1;
    if (length + runeLength > limit) break;
    buffer.writeCharCode(rune);
    length += runeLength;
  }
  return '${buffer.toString().trimRight()}...';
}
