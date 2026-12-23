import 'dart:async';

import 'package:flutter/material.dart';

import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// The permissions one connector reports, and the exact redirect it accepts.
///
/// These widgets are presentation only: every value comes from the daemon
/// catalog, and no widget here reads, holds, or asks for a credential.

/// The scopes a connector shows, labelled by whether the provider confirmed
/// them.
///
/// The granted list is the display source; a provider that reports nothing
/// falls back to the declared scopes, which are labelled as requested so the
/// surface never claims a permission was approved when it was not.
class ConnectorScopesView extends StatelessWidget {
  const ConnectorScopesView({super.key, required this.entry});

  final ConnectorCatalogEntrySummary entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scopes = entry.displayedScopes;
    if (scopes.values.isEmpty) return const SizedBox.shrink();
    return Padding(
      key: Key('connectors_scopes_${entry.id}'),
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            scopes.granted
                ? l10n.connectorsScopesGranted
                : l10n.connectorsScopesRequested,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final scope in scopes.values)
                Container(
                  key: Key('connectors_scope_${entry.id}_$scope'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: theme.colorScheme.outline.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Text(scope, style: theme.textTheme.labelSmall),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The exact redirect a provider with an exact-match requirement accepts.
///
/// The address is the daemon's, so registering it is a copy of a value the
/// daemon will bind; the note also states the browser must run beside the
/// daemon, because the sign-in returns to a loopback listener on that machine.
class ConnectorRedirectNote extends StatelessWidget {
  const ConnectorRedirectNote({super.key, required this.entry});

  final ConnectorCatalogEntrySummary entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final redirect = entry.redirect;
    if (redirect == null) return const SizedBox.shrink();
    return Padding(
      key: Key('connectors_redirect_${entry.id}'),
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.connectorsRedirectTitle,
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          SelectableText(
            redirect.uri,
            style: AppTypography.mono(
              textStyle: theme.textTheme.bodySmall,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.connectorsRedirectSameMachine,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// The sign-in and disconnect controls of one connector.
class ConnectorAuthorizationActions extends StatelessWidget {
  const ConnectorAuthorizationActions({
    super.key,
    required this.entry,
    required this.busy,
    required this.onReauthorize,
    required this.onRevoke,
  });

  final ConnectorCatalogEntrySummary entry;

  /// Whether a write for this entry is already in flight.
  final bool busy;

  final VoidCallback onReauthorize;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        TextButton.icon(
          key: Key('connectors_reauthorize_${entry.id}'),
          onPressed: busy ? null : onReauthorize,
          icon: const Icon(Icons.login_outlined, size: 18),
          label: Text(l10n.connectorsReauthorize),
        ),
        TextButton.icon(
          key: Key('connectors_revoke_${entry.id}'),
          onPressed: busy ? null : onRevoke,
          icon: const Icon(Icons.link_off, size: 18),
          label: Text(l10n.connectorsSignOut),
        ),
      ],
    );
  }
}

/// Asks the user to confirm removing one connector's saved sign-in.
///
/// The dialog names exactly what is removed and what stays, so revoking is
/// never a surprise: the credentials go, the configuration remains.
Future<bool> confirmConnectorRevocation({
  required BuildContext context,
  required ConnectorCatalogEntrySummary entry,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.connectorsRevokeTitle(entry.name)),
      content: Text(l10n.connectorsRevokeBody(entry.name)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(l10n.cancel),
        ),
        TextButton(
          key: const Key('connectors_revoke_confirm'),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(l10n.connectorsRevokeConfirm),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Collects the public application ID a user-supplied OAuth client needs.
///
/// The dialog owns its controller and disposes it with the route, so a closed
/// dialog can never hand a disposed controller back to the text field. It has no
/// secret field: only the public application ID is requested here, and the
/// exact redirect the provider accepts is shown so it can be registered first.
class ConnectorClientIdDialog extends StatefulWidget {
  const ConnectorClientIdDialog({super.key, required this.entry});

  final ConnectorCatalogEntrySummary entry;

  @override
  State<ConnectorClientIdDialog> createState() => _ConnectorClientIdDialogState();
}

class _ConnectorClientIdDialogState extends State<ConnectorClientIdDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final l10n = AppLocalizations.of(context)!;
    final value = _controller.text.trim();
    if (value.isEmpty) {
      ToastUtils.showError(context, l10n.connectorsClientIdRequired);
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final setupNote = widget.entry.setupNote;
    return AlertDialog(
      title: Text(l10n.connectorsClientIdTitle(widget.entry.name)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (setupNote != null) ...[
              Text(setupNote, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
            ],
            ConnectorRedirectNote(entry: widget.entry),
            const SizedBox(height: 12),
            TextField(
              key: const Key('connectors_client_id_field'),
              controller: _controller,
              autofocus: true,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: l10n.connectorsClientIdLabel,
                helperText: l10n.connectorsClientIdHint,
                helperMaxLines: 3,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('connectors_client_id_confirm'),
          onPressed: _submit,
          child: Text(l10n.connectorsConnect),
        ),
      ],
    );
  }
}

/// Collects the client secret a provider issued beside the client ID.
///
/// The field is masked and never rendered back: the value leaves this dialog
/// only as the daemon command's argument, which stores it in the Agent vault
/// behind an opaque reference. Cancelling returns `null`, so the caller can
/// abort before any command is sent and no partial connector state exists.
class ConnectorClientSecretDialog extends StatefulWidget {
  const ConnectorClientSecretDialog({super.key, required this.entry});

  final ConnectorCatalogEntrySummary entry;

  @override
  State<ConnectorClientSecretDialog> createState() =>
      _ConnectorClientSecretDialogState();
}

class _ConnectorClientSecretDialogState
    extends State<ConnectorClientSecretDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final l10n = AppLocalizations.of(context)!;
    final value = _controller.text.trim();
    if (value.isEmpty) {
      ToastUtils.showError(context, l10n.connectorsClientSecretRequired);
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(l10n.connectorsClientSecretTitle(widget.entry.name)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.connectorsClientSecretBody,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('connectors_client_secret_field'),
              controller: _controller,
              autofocus: true,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: l10n.connectorsClientSecretLabel,
                helperText: l10n.connectorsClientSecretHint,
                helperMaxLines: 3,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('connectors_client_secret_confirm'),
          onPressed: _submit,
          child: Text(l10n.connectorsConnect),
        ),
      ],
    );
  }
}

/// Shows the authorization address when this host could not open a browser.
///
/// The address is the only handle the user has on such a host, so the dialog
/// shows it once, offers it for copying, and re-reads the same daemon flow on
/// demand instead of starting a second authorization. Returning to the app
/// re-reads it too, because finishing in an external browser is how the flow
/// normally settles. The address is never written anywhere else: no log, no
/// snapshot, no failure sentence — a copy is the only way it leaves this state.
///
/// It settles with the terminal [McpOAuthFlow] the daemon reported, so the
/// caller keeps one owner of completion and failure copy. A cancelled or
/// otherwise closed prompt settles with no value, which the caller reads as
/// "end the daemon flow".
class ConnectorAuthorizationUrlDialog extends StatefulWidget {
  const ConnectorAuthorizationUrlDialog({
    super.key,
    required this.entryId,
    required this.authorizationUrl,
    required this.onCheck,
  });

  /// The connector whose sign-in this address belongs to.
  final String entryId;

  /// The exact address the daemon minted for the pending flow.
  final Uri authorizationUrl;

  /// Reads the pending flow again; the dialog settles on a terminal answer.
  final Future<McpOAuthFlow> Function() onCheck;

  @override
  State<ConnectorAuthorizationUrlDialog> createState() =>
      _ConnectorAuthorizationUrlDialogState();
}

class _ConnectorAuthorizationUrlDialogState
    extends State<ConnectorAuthorizationUrlDialog>
    with WidgetsBindingObserver {
  bool _checking = false;
  bool _waiting = false;
  bool _checkFailed = false;

  @override
  void initState() {
    super.initState();
    // A user who completes the browser step comes back to this app; that
    // return is the moment to ask the daemon again.
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check());
  }

  /// Re-reads the pending flow and settles the prompt when it is terminal.
  Future<void> _check() async {
    if (_checking || !mounted) return;
    setState(() {
      _checking = true;
      _checkFailed = false;
    });

    McpOAuthFlow? flow;
    try {
      flow = await widget.onCheck();
    } catch (_) {
      flow = null;
    }
    if (!mounted) return;

    if (flow == null) {
      setState(() {
        _checking = false;
        _checkFailed = true;
      });
      return;
    }
    if (flow.isTerminal) {
      Navigator.pop(context, flow);
      return;
    }
    setState(() {
      _checking = false;
      _waiting = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final address = widget.authorizationUrl.toString();
    return AlertDialog(
      key: Key('connectors_auth_url_dialog_${widget.entryId}'),
      title: Text(l10n.connectorsAuthUrlTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.connectorsAuthUrlBody, style: theme.textTheme.bodySmall),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SelectableText(
                      address,
                      key: const Key('connectors_auth_url_value'),
                      style: AppTypography.mono(
                        textStyle: theme.textTheme.bodySmall,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  CopyButton(
                    key: const Key('connectors_auth_url_copy'),
                    text: address,
                    successMessage: l10n.connectorsAuthUrlCopied,
                    errorMessage: l10n.connectorsAuthUrlCopyFailed,
                  ),
                ],
              ),
            ),
            if (_waiting) ...[
              const SizedBox(height: 12),
              Text(
                l10n.connectorsAuthUrlWaiting,
                key: const Key('connectors_auth_url_waiting'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (_checkFailed) ...[
              const SizedBox(height: 12),
              Text(
                l10n.connectorsAuthUrlCheckFailed,
                key: const Key('connectors_auth_url_check_failed'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('connectors_auth_url_cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.connectorsCancelAuthorization),
        ),
        FilledButton(
          key: const Key('connectors_auth_url_check'),
          onPressed: _checking ? null : _check,
          child: _checking
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.connectorsAuthUrlCheck),
        ),
      ],
    );
  }
}
