import 'package:flutter/material.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

import 'provider_manage_keys.dart';

/// Approved status green, adapted per brightness: the dark value is too
/// pale on the light theme's card surface.
Color manageSuccessColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFF5FD3A4) : const Color(0xFF15803D);

/// Approved warning amber, adapted per brightness for the same reason. No
/// theme role carries this hue, so the value stays brightness-aware.
Color manageWarningColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFFF0B95A) : const Color(0xFFB45309);

Color manageErrorColor(BuildContext context) {
  final theme = Theme.of(context);
  return theme.brightness == Brightness.dark ? const Color(0xFFFB7185) : theme.colorScheme.error;
}

ButtonStyle manageSmallButtonStyle(
  BuildContext context, {
  Color? foreground,
  Color? side,
}) {
  final theme = Theme.of(context);
  return OutlinedButton.styleFrom(
    minimumSize: const Size(0, 36),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    foregroundColor: foreground ?? theme.colorScheme.onSurface,
    side: BorderSide(color: side ?? theme.colorScheme.outline),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: theme.textTheme.labelLarge?.copyWith(
      fontSize: 13.5,
      fontWeight: FontWeight.w500,
    ),
  );
}

ButtonStyle manageFullButtonStyle(
  BuildContext context, {
  Color? foreground,
  Color? side,
}) {
  final theme = Theme.of(context);
  return OutlinedButton.styleFrom(
    minimumSize: const Size(0, 44),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    foregroundColor: foreground ?? theme.colorScheme.onSurface,
    side: BorderSide(color: side ?? theme.colorScheme.outline),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: theme.textTheme.labelLarge?.copyWith(
      fontSize: 13.5,
      fontWeight: FontWeight.w500,
    ),
  );
}

class ManageCard extends StatelessWidget {
  const ManageCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: GlassBackdropFilter(
        filter: AppGlass.cardFilter,
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: AppGlass.cardColor(
              context,
              opaqueColor: theme.colorScheme.surfaceContainer,
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: AppGlass.cardBorder(context, opaqueAlpha: 0.55),
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class ManageDivider extends StatelessWidget {
  const ManageDivider({super.key});

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 1,
      color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.4),
    );
  }
}

class ManageHeader extends StatelessWidget {
  const ManageHeader({
    super.key,
    required this.title,
    required this.onBack,
    required this.onRename,
    required this.renameEnabled,
  });

  final String title;
  final VoidCallback onBack;
  final VoidCallback onRename;
  final bool renameEnabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return SizedBox(
      height: 46,
      child: Row(
        children: [
          IconButton(
            key: ProviderManageKeys.back,
            tooltip: l10n.providerManageBack,
            onPressed: onBack,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 22, height: 46),
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            iconSize: 22,
            color: theme.colorScheme.onSurfaceVariant,
            icon: const Icon(Icons.arrow_back),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.start,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 10),
          IconButton(
            key: ProviderManageKeys.rename,
            tooltip: l10n.providerManageRename,
            onPressed: renameEnabled ? onRename : null,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 19, height: 46),
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            iconSize: 19,
            color: theme.colorScheme.onSurfaceVariant,
            icon: const Icon(Icons.edit_outlined),
          ),
        ],
      ),
    );
  }
}

class ManageConnectionCard extends StatelessWidget {
  const ManageConnectionCard({
    super.key,
    required this.instance,
    required this.ready,
    this.signInEnded = false,
    required this.statusTitle,
    required this.statusDetail,
    required this.account,
    required this.addressShape,
    required this.onReconnect,
    required this.onKey,
    required this.onEditAddress,
    required this.savingAddress,
    required this.canEditAddress,
    this.addressEditUnavailableReason,
  });

  final ProviderInstanceDto instance;
  final bool ready;

  /// The account's sign-in ended (the list row's effective-auth truth): the
  /// action reads Relink, matching the list, instead of Reconnect.
  final bool signInEnded;
  final String statusTitle;
  final String statusDetail;
  final bool account;
  final bool addressShape;
  final VoidCallback onReconnect;
  final VoidCallback onKey;
  final VoidCallback onEditAddress;
  final bool savingAddress;
  final bool canEditAddress;
  final String? addressEditUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return ManageCard(
      key: ProviderManageKeys.connectionCard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _row(
            Row(
              children: [
                Icon(
                  ready ? Icons.check_circle_outline : Icons.error_outline,
                  size: 22,
                  color: ready ? manageSuccessColor(context) : manageErrorColor(context),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        statusTitle,
                        key: ProviderManageKeys.status,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w500,
                          height: 1.5,
                          color: signInEnded ? manageErrorColor(context) : null,
                        ),
                      ),
                      if (statusDetail.isNotEmpty)
                        Text(
                          statusDetail,
                          key: ProviderManageKeys.statusDetail,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (account)
                  OutlinedButton(
                    key: ProviderManageKeys.reconnect,
                    style: manageSmallButtonStyle(context),
                    onPressed: onReconnect,
                    child: Text(
                      signInEnded ? l10n.modelsActionRelink : l10n.providerManageReconnect,
                    ),
                  )
                else
                  OutlinedButton(
                    key: ProviderManageKeys.keyButton,
                    style: manageSmallButtonStyle(context),
                    onPressed: onKey,
                    child: Text(l10n.providerManageKey),
                  ),
              ],
            ),
          ),
          if (addressShape) ...[
            const ManageDivider(),
            _row(
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.providerManageAddress,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            height: 1.5,
                          ),
                        ),
                        Text(
                          instance.baseUrl ?? '',
                          key: ProviderManageKeys.address,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        if (!canEditAddress && addressEditUnavailableReason != null)
                          Text(
                            addressEditUnavailableReason!,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (canEditAddress) ...[
                    const SizedBox(width: 10),
                    OutlinedButton(
                      key: ProviderManageKeys.addressEdit,
                      style: manageSmallButtonStyle(context),
                      onPressed: savingAddress ? null : onEditAddress,
                      child: Text(l10n.providerManageEdit),
                    ),
                  ],
                ],
              ),
            ),
            const ManageDivider(),
            _row(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.providerManageConnectionType,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      height: 1.5,
                    ),
                  ),
                  Text(
                    _protocolLabel(l10n, instance.protocol),
                    key: ProviderManageKeys.protocol,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _protocolLabel(AppLocalizations l10n, String protocol) {
    return switch (protocol) {
      'openai_compatible' => l10n.providerSetupProtocolOpenAi,
      'anthropic_compatible' => l10n.providerSetupProtocolAnthropic,
      _ => protocol,
    };
  }
}

class ManageSettingsCard extends StatelessWidget {
  const ManageSettingsCard({
    super.key,
    required this.instance,
    required this.chatUnassigned,
    required this.savingChat,
    required this.savingFailover,
    required this.savingModel,
    required this.onChatToggle,
    required this.onDefaultModel,
    required this.onFailover,
  });

  final ProviderInstanceDto instance;
  final bool chatUnassigned;
  final bool savingChat;
  final bool savingFailover;
  final bool savingModel;
  final ValueChanged<bool> onChatToggle;
  final VoidCallback onDefaultModel;
  final ValueChanged<bool> onFailover;

  @override
  Widget build(BuildContext context) {
    // Task 1277: a transcription-only connection has no chat switch, no
    // default model and no failover switch to show.
    if (instance.isTranscriptionOnly) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final chatEnabled = instance.chatEnabled;
    final chatUsedNow = chatEnabled && instance.isDefault;
    final chatStateLabel = chatUsedNow
        ? l10n.providerManageUsedNow
        : (chatUnassigned && !chatEnabled ? l10n.providerManageChatUnassigned : l10n.providerManageNotUsedNow);
    final model = (instance.defaultModel ?? '').trim();
    return ManageCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _row(
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.modelsTaskChat,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w500,
                          height: 1.5,
                        ),
                      ),
                      Text(
                        chatStateLabel,
                        key: ProviderManageKeys.chatState,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                _ManageSwitch(
                  switchKey: ProviderManageKeys.chatSwitch,
                  value: chatEnabled,
                  onChanged: (!instance.supportsAbilities || savingChat) ? null : onChatToggle,
                ),
              ],
            ),
          ),
          const ManageDivider(),
          InkWell(
            key: ProviderManageKeys.defaultModel,
            onTap: savingModel ? null : onDefaultModel,
            child: _row(
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.providerManageDefaultModel,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            height: 1.5,
                          ),
                        ),
                        Text(
                          model.isEmpty ? l10n.providerManageNoModel : model,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Icon(
                    Icons.chevron_right,
                    size: 20,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          const ManageDivider(),
          _row(
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.providerManageAutoFailover,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      height: 1.5,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                _ManageSwitch(
                  switchKey: ProviderManageKeys.failoverSwitch,
                  value: instance.allowAutoFailover,
                  onChanged: savingFailover ? null : onFailover,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class ManageActionButtons extends StatelessWidget {
  const ManageActionButtons({
    super.key,
    required this.testing,
    required this.onTest,
    required this.onDelete,
  });

  final bool testing;
  final VoidCallback onTest;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            key: ProviderManageKeys.testButton,
            onPressed: testing ? null : onTest,
            style: manageFullButtonStyle(
              context,
              side: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            icon: const Icon(Icons.bolt, size: 18),
            label: Text(l10n.providerManageTest),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton.icon(
            key: ProviderManageKeys.deleteButton,
            onPressed: onDelete,
            style: manageFullButtonStyle(
              context,
              foreground: manageErrorColor(context),
              side: manageErrorColor(context).withValues(alpha: 0.4),
            ),
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text(l10n.providerSetupDeleteProvider),
          ),
        ),
      ],
    );
  }
}

class _ManageSwitch extends StatelessWidget {
  const _ManageSwitch({
    required this.switchKey,
    required this.value,
    required this.onChanged,
  });

  final Key switchKey;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 42,
      height: 25,
      child: FittedBox(
        fit: BoxFit.fill,
        child: SizedBox(
          width: 52,
          height: 32,
          child: Switch(
            key: switchKey,
            value: value,
            onChanged: onChanged,
            activeThumbColor: Colors.white,
            activeTrackColor: const Color(0xFF3B82F6),
            inactiveThumbColor: const Color(0xFFDDDDDD),
            inactiveTrackColor: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF4A4A4A)
                : Colors.grey.shade600,
            trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
            // An icon slot gives the off thumb the same size as the on thumb.
            thumbIcon: const WidgetStatePropertyAll(Icon(null)),
          ),
        ),
      ),
    );
  }
}

Widget _row(Widget child) {
  return ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 52),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      child: child,
    ),
  );
}
