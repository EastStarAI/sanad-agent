import 'dart:convert';

import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';

import 'connector_entry_state.dart';

/// The installed server configurations keyed by normalized server name.
Map<String, McpServerConfig> connectorConfigsByKey(
  McpRuntimeSnapshot snapshot,
) => {
  for (final entry in snapshot.effective.servers)
    entry.name.trim().toLowerCase(): entry.config,
};

/// Prepares cached connector state for an authoritative server snapshot
/// received after a custom-server mutation.
///
/// Only servers whose configuration changed or appeared lose their cached tool
/// list, so the following tools pass inspects just those affected servers.
/// Removed custom servers drop their state; catalog entries keep theirs because
/// they are still rendered from the catalog. Returns whether a catalog entry
/// was affected, which is when the catalog itself must be re-read.
bool prepareConnectorStatesForMutation({
  required Map<String, McpServerConfig> previousConfigs,
  required McpRuntimeSnapshot snapshot,
  required Map<String, ConnectorEntryState> states,
  required Set<String> catalogKeys,
}) {
  final nextConfigs = connectorConfigsByKey(snapshot);
  var catalogAffected = false;
  for (final entry in nextConfigs.entries) {
    final previous = previousConfigs[entry.key];
    if (previous == null || !_sameConfig(previous, entry.value)) {
      if (catalogKeys.contains(entry.key)) catalogAffected = true;
      final state = states[entry.key];
      if (state != null) {
        states[entry.key] = state.copyWith(tools: ConnectorToolsView.idle);
      }
    }
  }
  for (final key in previousConfigs.keys) {
    if (nextConfigs.containsKey(key)) continue;
    if (catalogKeys.contains(key)) {
      catalogAffected = true;
    } else {
      states.remove(key);
    }
  }
  return catalogAffected;
}

bool _sameConfig(McpServerConfig left, McpServerConfig right) =>
    jsonEncode(left.toConfigJson()) == jsonEncode(right.toConfigJson());
