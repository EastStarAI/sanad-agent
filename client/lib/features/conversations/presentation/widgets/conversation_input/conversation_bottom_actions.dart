import 'dart:async';

import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/utils/toast_utils.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/provider_route_label.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/route_thinking_mode_selector.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class ConversationBottomActions extends StatefulWidget {
  final DeviceConfig? activeAgent;
  final ConversationInputSlice inputSlice;
  final Capability capabilities;
  final Color dimTextColor;
  final Color chipBgColor;
  final Color borderColor;
  final Future<bool> Function() onConfirmFullAccess;

  const ConversationBottomActions({
    super.key,
    required this.activeAgent,
    required this.inputSlice,
    required this.capabilities,
    required this.dimTextColor,
    required this.chipBgColor,
    required this.borderColor,
    required this.onConfirmFullAccess,
  });

  @override
  State<ConversationBottomActions> createState() => _ConversationBottomActionsState();
}

class _ConversationBottomActionsState extends State<ConversationBottomActions> {
  // (97h) No provider display-name fetch lives in this widget anymore. The
  // resource owner (`ProviderUsageCubit`) resolves `model.snapshot` and
  // `provider.usage.support` once per (device, query) and shares in-flight
  // requests; widget lifecycle only asks the owner to ensure the logical
  // resource it consumes, which is a no-op when unchanged. This keeps
  // rebuild/theme/responsive remounts at zero extra Agent requests.
  bool _didSyncInitialResource = false;

  @override
  void initState() {
    super.initState();
    _syncProviderResource();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didSyncInitialResource) return;
    _didSyncInitialResource = true;
    _syncProviderResource(selectedSession: context.read<SessionCubit>().state.selectedSession);
  }

  @override
  void didUpdateWidget(covariant ConversationBottomActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    final agentChanged = oldWidget.activeAgent?.id != widget.activeAgent?.id;
    final providerChanged = oldWidget.inputSlice.nextMessageProviderId != widget.inputSlice.nextMessageProviderId;
    if (agentChanged || providerChanged) {
      _syncProviderResource();
    }
  }

  /// Asks the resource owner to ensure the catalog and the active provider's
  /// usage/support are loaded for the current device. The owner dedupes by
  /// (device, query) and shares in-flight requests, so repeated calls from
  /// rebuilds and remounts cost zero Agent requests after the first load.
  void _syncProviderResource({Session? selectedSession}) {
    if (!getIt.isRegistered<ProviderUsageCubit>()) return;
    final cubit = getIt<ProviderUsageCubit>();
    final resolved = selectedSession ?? (mounted ? context.read<SessionCubit>().state.selectedSession : null);
    final activeProviderId = _activeProviderId(resolved);
    if (activeProviderId == null || activeProviderId.isEmpty) return;
    unawaited(cubit.ensureProviderDisplayNames(agent: widget.activeAgent));
    unawaited(
      cubit.ensureInstanceUsage(
        agent: widget.activeAgent,
        instanceId: activeProviderId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final capabilities = widget.capabilities;
    final inputSlice = widget.inputSlice;
    return Row(
      children: [
        if (ComposerPermissionGate.shouldShow(
          hasPendingRequest: inputSlice.pendingSuspendedRequest != null,
          capabilities: capabilities,
          inputSlice: inputSlice,
        ))
          _buildPermissionModeSelector(context),
        const SizedBox(width: 16),
        if (capabilities.supportsAttachments) ...[
          const SizedBox(width: 12),
          _buildSmallIcon(Icons.add),
        ],
        if (capabilities.supportsVoiceMessage) ...[
          const SizedBox(width: 12),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildSmallIcon(Icons.mic_none_outlined),
              Icon(Icons.keyboard_arrow_down, size: 14, color: widget.dimTextColor.withValues(alpha: 0.5)),
            ],
          ),
        ],
        const Spacer(),
        // Same rule as the live composer: the picker is always available, even
        // with no capability snapshot or no configured provider.
        const SizedBox(width: 12),
        _buildModelSelector(context),
        if (inputSlice.pendingSuspendedRequest == null) ...[
          const SizedBox(width: 12),
          RouteThinkingModeSelector(
            capabilities: capabilities,
            inputSlice: inputSlice,
            activeAgent: widget.activeAgent,
            chipBuilder: (context, label, {required enabled}) {
              return Opacity(
                opacity: enabled ? 1 : 0.55,
                child: _buildActionText(label),
              );
            },
          ),
        ],
      ],
    );
  }

  Widget _buildModelSelector(BuildContext context) {
    final selectedSession = context.select<SessionCubit, Session?>((cubit) => cubit.state.selectedSession);

    final showProgress = getIt.isRegistered<ProviderUsageCubit>();

    Widget buildButton(
      BuildContext context,
      Map<String, String> providerDisplayNames,
      double? progress,
      Color? progressColor,
    ) {
      final currentModel = _currentModelLabel(
        selectedSession,
        nextMessageModel: widget.inputSlice.nextMessageModel,
        providerDisplayNames: providerDisplayNames,
      );
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (progress != null && progressColor != null)
              Positioned.fill(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: progress,
                    child: Container(
                      color: progressColor.withValues(alpha: 0.20),
                    ),
                  ),
                ),
              ),
            InkWell(
              onTap: () => _openModelPicker(context),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildActionText(currentModel),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.keyboard_arrow_down,
                      size: 14,
                      color: widget.dimTextColor.withValues(alpha: 0.5),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return BlocListener<SessionCubit, SessionState>(
      listenWhen: (previous, current) => previous.selectedSession != current.selectedSession,
      listener: (context, state) {
        _syncProviderResource(selectedSession: state.selectedSession);
      },
      child: showProgress
          ? BlocBuilder<ProviderUsageCubit, ProviderUsageState>(
              bloc: getIt<ProviderUsageCubit>(),
              builder: (context, usageState) {
                final theme = Theme.of(context);
                final deviceId = widget.activeAgent?.id ?? getIt<ProviderUsageCubit>().localDeviceId;
                final logicalDeviceKey =
                    widget.activeAgent?.canonicalDeviceKey ?? getIt<ProviderUsageCubit>().localDeviceId;
                final providerDisplayNames = usageState.displayNamesFor(logicalDeviceKey);
                final activeProviderId = _activeProviderId(selectedSession);
                double? progress;
                Color? progressColor;

                if (activeProviderId != null && activeProviderId.isNotEmpty) {
                  final entry = usageState.entry(deviceId, activeProviderId);
                  final supports = usageState.support.supports(deviceId, activeProviderId);

                  if (supports && entry != null && entry.phase != ProviderUsagePhase.hidden) {
                    final hasSnapshot = entry.hasVisibleSnapshot;
                    if (hasSnapshot && entry.result?.snapshot?.windows != null) {
                      double maxProgress = 0.0;
                      for (final window in entry.result!.snapshot!.windows) {
                        final remaining = window.remainingPercent;
                        final used = window.usedPercent;
                        final p = (used ?? (remaining != null ? 100.0 - remaining : 0.0)) / 100.0;
                        if (p > maxProgress) {
                          maxProgress = p;
                        }
                      }
                      progress = maxProgress.clamp(0.0, 1.0);

                      Color getProgressColor(double value) {
                        if (value >= 0.9) return const Color(0xFFE53935);
                        return theme.colorScheme.primary;
                      }

                      progressColor = getProgressColor(progress);
                    }
                  }
                }

                return buildButton(context, providerDisplayNames, progress, progressColor);
              },
            )
          : Builder(
              builder: (context) => buildButton(context, const {}, null, null),
            ),
    );
  }

  void _openModelPicker(BuildContext context) {
    final selectedSession = context.read<SessionCubit>().state.selectedSession;

    String? activeModelId = widget.inputSlice.nextMessageModel?.trim();
    if (activeModelId == null || activeModelId.isEmpty) {
      activeModelId = selectedSession?.model?.trim();
    }

    String? activeProviderId = widget.inputSlice.nextMessageProviderId?.trim();
    if (activeProviderId == null || activeProviderId.isEmpty) {
      activeProviderId = selectedSession?.modelProvider?.trim();
    }

    unawaited(
      showDialog(
        context: context,
        requestFocus: !AppPlatform.isMobile,
        builder: (dialogContext) => ModelPickerDialog(
          agent: widget.activeAgent,
          activeProviderId: activeProviderId,
          activeModelId: activeModelId,
          onSelected: (providerId, modelId) {
            unawaited(
              context.read<ConversationInputCubit>().selectModel(
                scope: widget.capabilities.modelSelectionScope,
                providerId: providerId,
                model: modelId,
              ),
            );
            unawaited(
              getIt<ProviderSetupClient>().modelRecentRecord(
                providerInstanceId: providerId,
                modelId: modelId,
                agent: widget.activeAgent,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPermissionModeSelector(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isLoading = widget.inputSlice.isLoadingPermissionMode;
    final label = isLoading
        ? (l10n?.loading ?? 'Loading…')
        : (l10n != null
              ? _permissionModeLabel(widget.inputSlice.permissionMode, l10n)
              : widget.inputSlice.permissionMode.value);
    final workspacePath = widget.inputSlice.selectedWorkspace?.path.trim();
    final tooltipText = workspacePath != null && workspacePath.isNotEmpty
        ? (l10n != null
              ? l10n.workspacePermissionModeTooltipWithRoot(
                  _permissionModeLabel(widget.inputSlice.permissionMode, l10n),
                  workspacePath,
                )
              : 'Permission: ${widget.inputSlice.permissionMode.value}\nExecution Root: $workspacePath')
        : (l10n?.workspacePermissionModeTooltip ?? 'Select Permission Mode');

    return PopupMenuButton<WorkspacePermissionMode>(
      requestFocus: AppPlatform.isMobile ? false : null,
      tooltip: tooltipText,
      enabled: !isLoading,
      child: _buildActionText(label),
      itemBuilder: (context) => WorkspacePermissionMode.values
          .map(
            (mode) => PopupMenuItem<WorkspacePermissionMode>(
              key: Key('composer_permission_mode_${mode.value}'),
              value: mode,
              height: 40,
              child: Row(
                children: [
                  Icon(
                    widget.inputSlice.permissionMode == mode ? Icons.check : Icons.shield_outlined,
                    size: 16,
                    color: widget.inputSlice.permissionMode == mode
                        ? Theme.of(context).colorScheme.primary
                        : widget.dimTextColor,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    l10n != null ? _permissionModeLabel(mode, l10n) : mode.value,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          )
          .toList(),
      onSelected: (mode) async {
        // A stale local copy must never turn a choice into a no-op: always send,
        // and let the Agent's durable reply settle the shown mode.
        if (mode == WorkspacePermissionMode.fullAccess) {
          final confirmed = await widget.onConfirmFullAccess();
          if (!context.mounted || !confirmed) {
            return;
          }
        }

        if (!context.mounted) {
          return;
        }

        final failure = await context.read<ConversationInputCubit>().setWorkspacePermissionMode(mode);
        if (failure != null && context.mounted) {
          final l10n = AppLocalizations.of(context)!;
          ToastUtils.showError(
            context,
            failure == WorkspacePolicyChangeFailure.staleRevision
                ? l10n.workspacePolicyChangedRetry
                : l10n.workspacePermissionModeChangeFailed,
          );
        }
      },
    );
  }

  String _currentModelLabel(
    Session? session, {
    String? nextMessageModel,
    Map<String, String> providerDisplayNames = const {},
  }) {
    final activeProviderId = _activeProviderId(session);

    final activeModelId = nextMessageModel?.trim().isNotEmpty == true
        ? nextMessageModel!.trim()
        : session?.model?.trim();

    if (activeModelId == null || activeModelId.isEmpty) {
      return _firstModelLabel();
    }

    var cleanModelName = activeModelId;
    if (activeProviderId != null && activeProviderId.isNotEmpty) {
      final prefix = '${activeProviderId.toLowerCase()}/';
      if (cleanModelName.toLowerCase().startsWith(prefix)) {
        cleanModelName = cleanModelName.substring(prefix.length);
      }
    }
    if (cleanModelName.contains('/')) {
      cleanModelName = cleanModelName.split('/').last;
    }

    final providerDisplayName = resolveProviderDisplayName(
      session: session,
      providerId: activeProviderId,
      providerDisplayNames: providerDisplayNames,
    );
    if (providerDisplayName != null && providerDisplayName.isNotEmpty) {
      return '$providerDisplayName | $cleanModelName';
    }
    return cleanModelName;
  }

  String? _activeProviderId(Session? session) {
    final nextProviderId = widget.inputSlice.nextMessageProviderId?.trim();
    if (nextProviderId != null && nextProviderId.isNotEmpty) {
      return nextProviderId;
    }

    final sessionProvider = session?.modelProvider?.trim();
    if (sessionProvider != null && sessionProvider.isNotEmpty) {
      return sessionProvider;
    }

    final metadataProvider = session?.metadata?['provider']?.toString().trim();
    if (metadataProvider != null && metadataProvider.isNotEmpty) {
      return metadataProvider;
    }

    final metadataModelProvider = session?.metadata?['model_provider']?.toString().trim();
    if (metadataModelProvider != null && metadataModelProvider.isNotEmpty) {
      return metadataModelProvider;
    }

    return null;
  }

  String _firstModelLabel() {
    return 'Select model';
  }

  String _permissionModeLabel(
    WorkspacePermissionMode mode,
    AppLocalizations l10n,
  ) {
    switch (mode) {
      case WorkspacePermissionMode.defaultMode:
        return l10n.workspacePermissionModeDefault;
      case WorkspacePermissionMode.fullAccess:
        return l10n.workspacePermissionModeFullAccess;
    }
  }

  Widget _buildActionText(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: widget.chipBgColor,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: widget.borderColor),
      ),
      child: Text(
        text,
        style: AppTypography.text(context, color: widget.dimTextColor, fontSize: 11),
      ),
    );
  }

  Widget _buildSmallIcon(IconData icon) {
    return Icon(icon, size: 18, color: widget.dimTextColor);
  }
}
