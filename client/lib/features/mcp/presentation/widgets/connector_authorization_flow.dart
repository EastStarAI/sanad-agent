import 'package:flutter/material.dart';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_authorization_section.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_entry_state.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';

/// What one authorization attempt needs from the surface hosting it.
///
/// The flow owns the conversation with the daemon; the host owns the per-entry
/// state the screen renders. Keeping that boundary here means the flow never
/// keeps a second copy of connector state.
abstract interface class ConnectorAuthorizationHost {
  /// Whether the hosting surface is still on screen.
  bool get isMounted;

  /// The client used for daemon reads and writes.
  McpRuntimeClient get mcpClient;

  /// The device the attempt targets.
  DeviceConfig get device;

  /// Opens [url] in the host browser, or reports that it cannot.
  Future<bool> openAuthorizationUrl(Uri url);

  /// Where a write for [serverName] belongs.
  ({McpConfigScope scope, String? workspaceId}) writeTargetFor(
    String serverName,
  );

  /// Applies [change] to the state of the entry [key].
  void updateEntryState(
    String key,
    ConnectorEntryState Function(ConnectorEntryState) change,
  );

  /// Reports a bounded failure for [item].
  void failConnect(ConnectorListItem item, String message);

  /// Re-reads daemon truth after a completed authorization.
  Future<void> afterConnect(ConnectorListItem item);

  /// The localized message for a daemon authorization error.
  String authorizationFailureMessage(String? errorCode);

  /// The localized message for a failed connect command.
  String get connectFailedMessage;
}

/// Runs one connector authorization attempt to a settled outcome.
///
/// The daemon owns the pending flow; this owner only opens the address, waits
/// for the flow to settle, and hands the outcome back through the host. It
/// never keeps a pending authorization alive after the prompt is gone: closing
/// the address prompt cancels the daemon flow instead of leaving a listener
/// nothing here can resolve.
class ConnectorAuthorizationFlow {
  ConnectorAuthorizationFlow({
    required this.host,
    required this.item,
    required this.result,
    required this.cancelled,
    this.pollInterval = const Duration(seconds: 2),
    this.maxPolls = 90,
  });

  final ConnectorAuthorizationHost host;
  final ConnectorListItem item;
  final ConnectorConnectResult result;

  /// Entry keys the user cancelled, shared with the surface that renders them.
  final Set<String> cancelled;

  final Duration pollInterval;
  final int maxPolls;

  Future<void> run(BuildContext context) async {
    final flow = McpOAuthFlow.fromJson(result.oauth ?? const {});
    host.updateEntryState(
      item.key,
      (state) => state.copyWith(
        connecting: false,
        authorizing: true,
        clearFailure: true,
      ),
    );

    final authorizationUrl = flow.authorizationUrl;
    if (authorizationUrl != null &&
        !await host.openAuthorizationUrl(authorizationUrl)) {
      // The host has no browser handler for the address. Aborting here would
      // make a connectable connector unreachable on that host, so the address
      // is handed to the user instead and the daemon flow stays pending for
      // its own timeout.
      if (!host.isMounted) return;
      await _fromAddress(context, flow, authorizationUrl);
      return;
    }

    final current = await _poll(flow);
    if (!host.isMounted || cancelled.remove(item.key)) return;
    await _resolve(current);
  }

  /// Runs the sign-in when the browser could not be started.
  ///
  /// The flow is never re-started: the daemon keeps the pending flow this
  /// connect already began, the address is shown, and every check re-reads
  /// that same flow. Cancelling ends the daemon flow, so no pending
  /// authorization outlives the prompt.
  Future<void> _fromAddress(
    BuildContext context,
    McpOAuthFlow flow,
    Uri authorizationUrl,
  ) async {
    final entry = item.catalogEntry!;
    final settled = await showDialog<McpOAuthFlow>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => ConnectorAuthorizationUrlDialog(
        entryId: entry.id,
        authorizationUrl: authorizationUrl,
        onCheck: () => host.mcpClient.oauthStatus(
          device: host.device,
          flowId: flow.flowId,
        ),
      ),
    );
    if (!host.isMounted) return;
    if (settled == null) {
      await _abandon(flow);
      return;
    }
    await _resolve(settled);
  }

  /// Ends an authorization the user closed from the address prompt.
  Future<void> _abandon(McpOAuthFlow flow) async {
    host.updateEntryState(
      item.key,
      (state) => state.copyWith(authorizing: false),
    );
    try {
      await host.mcpClient.cancelOAuth(
        device: host.device,
        flowId: flow.flowId,
      );
    } catch (_) {
      // The daemon already dropped the flow (expired or cancelled elsewhere);
      // this surface has stopped waiting, and there is nothing left to end.
    }
  }

  /// Reads the daemon flow until it settles, the user cancels, or the bounded
  /// wait ends. The caller consumes the cancellation marker.
  Future<McpOAuthFlow> _poll(McpOAuthFlow flow) async {
    var current = flow;
    var polls = 0;
    while (host.isMounted &&
        !current.isTerminal &&
        !cancelled.contains(item.key) &&
        polls < maxPolls) {
      polls++;
      await Future<void>.delayed(pollInterval);
      if (!host.isMounted || cancelled.contains(item.key)) break;
      current = await host.mcpClient.oauthStatus(
        device: host.device,
        flowId: current.flowId,
      );
    }
    return current;
  }

  /// Completes a settled flow, or reports its bounded failure.
  Future<void> _resolve(McpOAuthFlow flow) async {
    final entry = item.catalogEntry!;
    if (flow.status != McpOAuthStatus.approved) {
      host.failConnect(item, host.authorizationFailureMessage(flow.errorCode));
      return;
    }
    final target = host.writeTargetFor(item.serverName);
    try {
      await host.mcpClient.completeOAuth(
        device: host.device,
        flowId: flow.flowId,
        config: McpServerConfig.fromJson({
          ...result.config,
          'name': entry.id,
        }),
        scope: target.scope,
        workspaceId: target.workspaceId,
        // The completion writes the configuration the daemon then stores, so it
        // returns the selection the daemon resolved: a completed entry keeps the
        // tools it was allowed before consent instead of widening to all of them.
        toolSelection: result.toolSelection.isAll
            ? null
            : result.toolSelection,
      );
      await host.afterConnect(item);
    } catch (_) {
      host.failConnect(item, host.connectFailedMessage);
    }
  }
}
