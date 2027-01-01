import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/utils/provider_route_label.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_helpers.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/context_usage_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import '../sidebar/sidebar_composition.dart';

/// Model selector chip: the selected model label, its usage fill, and the
/// picker.
///
/// The chip is state-agnostic: it holds no conversation state and reads no
/// conversation cubit. A caller supplies the effective route it already
/// resolved (plus the conversation context usage when it has one) and receives
/// the picked route through [onModelSelected]. The conversation composer and
/// the schedule form therefore share one selector over their own state.
///
/// The two device-scoped resources the chip consumes stay inside it because
/// they are not caller state: `ProviderUsageCubit` (display names and usage
/// windows, deduped per device and provider) and the picker's recent-model
/// preference write, which belongs to the picker interaction itself.
class ComposerModelChip extends StatefulWidget {
  final DeviceConfig? activeAgent;

  /// The effective provider instance id for the next message.
  final String? providerId;

  /// The effective model id for the next message.
  final String? modelId;

  /// Conversation context usage, when the caller has a live transcript.
  final LlmUsageSnapshot? contextUsage;

  /// Owner key for the display-only retained provider names while a binding
  /// refresh runs; omitted callers never render retained names.
  final String? displayOwnerKey;

  /// The bound session, used only as a provider display-name fallback while
  /// the daemon-owned display metadata is still loading.
  final Session? session;

  final Color dimTextColor;
  final Color chipBgColor;
  final Color borderColor;

  /// Whether opening the picker hides the mobile software keyboard first.
  ///
  /// The composer opts in; other placements (the schedule editor) keep the
  /// keyboard and rely on the dialog's own focus handling.
  final bool dismissComposerKeyboardOnOpen;

  /// Use the fixed-height conversation row styling, not the schedule form's.
  final bool inComposerRow;

  /// Fixed composer-row chip width: 168 pt on a compact phone row, 240 pt on
  /// a wide row. The row may clamp it down when there is no room, never up.
  final double composerRowWidth;

  static const double composerRowWidthCompact = 168;
  static const double composerRowWidthWide = 240;

  /// Receives the provider instance id and model id the user picked.
  final void Function(String providerId, String modelId) onModelSelected;

  const ComposerModelChip({
    super.key,
    required this.activeAgent,
    required this.providerId,
    required this.modelId,
    required this.contextUsage,
    required this.session,
    this.displayOwnerKey,
    required this.dimTextColor,
    required this.chipBgColor,
    required this.borderColor,
    required this.onModelSelected,
    this.dismissComposerKeyboardOnOpen = false,
    this.inComposerRow = false,
    this.composerRowWidth = composerRowWidthCompact,
  });

  /// The effective provider instance id: the caller's pending selection wins,
  /// then the bound session's own route and metadata.
  static String? resolveProviderId({String? nextMessageProviderId, Session? session}) {
    final nextProviderId = nextMessageProviderId?.trim();
    if (nextProviderId != null && nextProviderId.isNotEmpty) return nextProviderId;
    final sessionProvider = session?.modelProvider?.trim();
    if (sessionProvider != null && sessionProvider.isNotEmpty) return sessionProvider;
    final metadataProvider = session?.metadata?['provider']?.toString().trim();
    if (metadataProvider != null && metadataProvider.isNotEmpty) return metadataProvider;
    final metadataModelProvider = session?.metadata?['model_provider']?.toString().trim();
    if (metadataModelProvider != null && metadataModelProvider.isNotEmpty) return metadataModelProvider;
    return null;
  }

  /// The effective model id: the caller's pending selection wins, then the
  /// bound session's own route.
  static String? resolveModelId({String? nextMessageModel, Session? session}) {
    final nextModel = nextMessageModel?.trim();
    if (nextModel != null && nextModel.isNotEmpty) return nextModel;
    final sessionModel = session?.model?.trim();
    if (sessionModel != null && sessionModel.isNotEmpty) return sessionModel;
    return null;
  }

  @override
  State<ComposerModelChip> createState() => _ComposerModelChipState();
}

class _ComposerModelChipState extends State<ComposerModelChip> {
  // (97h) No provider display-name fetch lives in this widget anymore; the
  // resource owner (`ProviderUsageCubit`) resolves `model.snapshot` and
  // `provider.usage.support` once per (device, query) and shares in-flight
  // requests. Widget lifecycle only asks the owner to ensure the logical
  // resource it consumes, which is a no-op when unchanged — rebuild/theme/
  // responsive remounts stay at zero extra Agent requests.
  bool _didSyncInitialResource = false;
  late final ValueNotifier<DeviceConfig?> _deviceScope = ValueNotifier<DeviceConfig?>(widget.activeAgent);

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
    _syncProviderResource();
  }

  @override
  void didUpdateWidget(covariant ComposerModelChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final agentChanged = oldWidget.activeAgent?.id != widget.activeAgent?.id;
    final providerChanged = oldWidget.providerId != widget.providerId;
    // A rebind to another session (or to a new conversation) changes the route
    // the caller resolved, and may change it to an empty route.
    final sessionChanged = oldWidget.session != widget.session;
    if (agentChanged) _deviceScope.value = widget.activeAgent;
    if (agentChanged || providerChanged || sessionChanged) {
      _syncProviderResource();
    }
  }

  @override
  void dispose() {
    _deviceScope.value = null;
    _deviceScope.dispose();
    super.dispose();
  }

  /// Asks the resource owner to ensure the catalog and the active provider's
  /// usage/support are loaded for the current device. The owner dedupes by
  /// (device, query) and shares in-flight requests, so repeated calls from
  /// rebuilds and remounts cost zero Agent requests after the first load.
  void _syncProviderResource() {
    if (!getIt.isRegistered<ProviderUsageCubit>()) return;
    final activeProviderId = widget.providerId?.trim();
    if (activeProviderId == null || activeProviderId.isEmpty) return;
    final cubit = getIt<ProviderUsageCubit>();
    unawaited(
      cubit.ensureProviderDisplayNames(
        agent: widget.activeAgent,
        displayOwnerKey: widget.displayOwnerKey,
      ),
    );
    unawaited(
      cubit.ensureInstanceUsage(
        agent: widget.activeAgent,
        instanceId: activeProviderId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showProgress = getIt.isRegistered<ProviderUsageCubit>();

    Widget buildChip(
      BuildContext context,
      Map<String, String> providerDisplayNames,
      double? progress,
      Color? progressColor,
    ) {
      final currentModel = _currentModelLabel(providerDisplayNames);

      final chip = InkWell(
        key: const Key('model_selector_btn'),
        onTap: () => _openModelPicker(context),
        excludeFromSemantics: widget.inComposerRow,
        borderRadius: BorderRadius.circular(widget.inComposerRow ? 12 : 8),
        child: _buildModelChip(context, currentModel, widget.contextUsage, progress, progressColor),
      );
      if (!widget.inComposerRow) return chip;
      return Semantics(
        label: currentModel,
        button: true,
        onTap: () => _openModelPicker(context),
        container: true,
        explicitChildNodes: true,
        child: Tooltip(message: currentModel, excludeFromSemantics: true, child: chip),
      );
    }

    return showProgress
        ? BlocBuilder<ProviderUsageCubit, ProviderUsageState>(
            bloc: getIt<ProviderUsageCubit>(),
            builder: (context, usageState) {
              final theme = Theme.of(context);
              final deviceId = widget.activeAgent?.id ?? getIt<ProviderUsageCubit>().localDeviceId;
              final logicalDeviceKey =
                  widget.activeAgent?.canonicalDeviceKey ?? getIt<ProviderUsageCubit>().localDeviceId;
              final providerDisplayNames = usageState.displayNamesFor(
                logicalDeviceKey,
                ownerKey: widget.displayOwnerKey,
              );
              final activeProviderId = widget.providerId?.trim();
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

              return buildChip(context, providerDisplayNames, progress, progressColor);
            },
          )
        : Builder(
            builder: (context) => buildChip(context, const {}, null, null),
          );
  }

  void _openModelPicker(BuildContext context) {
    if (widget.dismissComposerKeyboardOnOpen) dismissComposerKeyboardForOverlay(context);
    // Bind the window to the device it was opened for: a later device change
    // closes it, and the selection/recent write always name this device.
    final boundAgent = widget.activeAgent;
    final activeProviderId = widget.providerId?.trim();
    final activeModelId = widget.modelId?.trim();
    final onModelSelected = widget.onModelSelected;
    unawaited(
      showPickerWindow<void>(
        context,
        builder: (dialogContext, isSheet) => ModelPickerDialog(
          isSheet: isSheet,
          agent: boundAgent,
          deviceScope: _deviceScope,
          activeProviderId: activeProviderId,
          activeModelId: activeModelId,
          onSelected: (providerId, modelId) async {
            onModelSelected(providerId, modelId);
            unawaited(
              getIt<ProviderSetupClient>().modelRecentRecord(
                providerInstanceId: providerId,
                modelId: modelId,
                agent: boundAgent,
              ),
            );
            return true;
          },
        ),
      ),
    );
  }

  String _currentModelLabel(Map<String, String> providerDisplayNames) {
    return modelRouteLabel(
          session: widget.session,
          providerId: widget.providerId,
          modelId: widget.modelId,
          providerDisplayNames: providerDisplayNames,
        ) ??
        'Select model';
  }

  Widget _buildModelChip(
    BuildContext context,
    String text,
    LlmUsageSnapshot? contextUsage,
    double? progress,
    Color? progressColor,
  ) {
    if (widget.inComposerRow) {
      return _buildComposerRowChip(context, text, contextUsage, progress, progressColor);
    }
    return _buildScheduleModelChip(context, text, contextUsage, progress, progressColor);
  }

  /// The composer-row chip: one fixed width whatever the model name, a
  /// measured `provider | model` line when both fit, otherwise the model over
  /// the smaller provider, and a single truncated model line when the scaled
  /// two-line stack would not fit the 36 pt chip.
  Widget _buildComposerRowChip(
    BuildContext context,
    String text,
    LlmUsageSnapshot? contextUsage,
    double? progress,
    Color? progressColor,
  ) {
    final parts = text.split(' | ');
    final provider = parts.length > 1 ? parts[0] : null;
    final model = parts.length > 1 ? parts[1] : text;
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 2.5);
    final modelStyle = AppTypography.text(
      context,
      color: widget.dimTextColor,
      fontSize: 11,
      fontWeight: FontWeight.w500,
    ).copyWith(height: 1.25);
    final providerStyle = AppTypography.text(
      context,
      color: widget.dimTextColor.withValues(alpha: 0.7),
      fontSize: 9.5,
    ).copyWith(height: 1.25);
    final dividerStyle = modelStyle.copyWith(color: widget.dimTextColor.withValues(alpha: 0.4));
    final hasRing = contextUsage?.usageFraction != null;
    final oneLineSpan = TextSpan(
      style: modelStyle,
      children: provider == null
          ? [TextSpan(text: model)]
          : [
              TextSpan(text: provider),
              TextSpan(text: ' | ', style: dividerStyle),
              TextSpan(text: model),
            ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? math.min(widget.composerRowWidth, constraints.maxWidth)
            : widget.composerRowWidth;
        final labelWidth = math.max(0.0, width - 33 - (hasRing ? 21 : 0));
        final painter = TextPainter(
          text: oneLineSpan,
          textDirection: TextDirection.ltr,
          textScaler: scaler,
          maxLines: 1,
        )..layout(maxWidth: labelWidth);
        final oneLineFits = !painter.didExceedMaxLines && painter.width <= labelWidth;
        painter.dispose();
        final stacksTwoLines = provider != null && (scaler.scale(11) + scaler.scale(9.5)) * 1.25 <= 34;

        final Widget content;
        if (oneLineFits) {
          content = Text.rich(
            oneLineSpan,
            textAlign: TextAlign.center,
            textScaler: scaler,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        } else if (stacksTwoLines) {
          content = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                model,
                textAlign: TextAlign.center,
                textScaler: scaler,
                style: modelStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                provider,
                textAlign: TextAlign.center,
                textScaler: scaler,
                style: providerStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          );
        } else {
          content = Text(
            model,
            textAlign: TextAlign.center,
            textScaler: scaler,
            style: modelStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        }

        return SizedBox(
          width: width,
          child: Container(
            height: 36,
            decoration: BoxDecoration(
              color: widget.chipBgColor.withValues(alpha: 0.50),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: widget.borderColor),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  if (progress != null && progressColor != null)
                    Positioned.fill(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: progress,
                          heightFactor: 1,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: progressColor.withValues(alpha: 0.20),
                              borderRadius: const BorderRadius.horizontal(left: Radius.circular(11)),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (hasRing) ...[
                          ContextUsageIndicator(usage: contextUsage!),
                          const SizedBox(width: 5),
                        ],
                        Expanded(
                          child: Directionality(
                            textDirection: TextDirection.ltr,
                            child: ExcludeSemantics(child: content),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Icon(Icons.keyboard_arrow_down, size: 14, color: widget.dimTextColor),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildScheduleModelChip(
    BuildContext context,
    String text,
    LlmUsageSnapshot? contextUsage,
    double? progress,
    Color? progressColor,
  ) {
    final parts = text.split(' | ');
    final provider = parts.length > 1 ? parts[0] : null;
    final model = parts.length > 1 ? parts[1] : text;

    final inRow = widget.inComposerRow;
    final radius = BorderRadius.circular(inRow ? 12 : 8);
    final scaler = inRow ? MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 2.5) : null;
    final twoLines =
        provider != null &&
        (scaler == null ? SidebarBreakpoints.isCompact(context) : (scaler.scale(11) + scaler.scale(9.5)) * 1.25 <= 34);
    final modelStyle = AppTypography.text(
      context,
      color: widget.dimTextColor,
      fontSize: 11,
      fontWeight: inRow || twoLines ? FontWeight.w500 : null,
    );

    return Container(
      constraints: inRow ? const BoxConstraints.tightFor(height: 36) : null,
      decoration: BoxDecoration(
        color: widget.chipBgColor.withValues(alpha: 0.50),
        borderRadius: radius,
        border: Border.all(color: widget.borderColor),
      ),
      child: ClipRRect(
        borderRadius: inRow ? BorderRadius.circular(11) : radius,
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (progress != null && progressColor != null)
              Positioned.fill(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: progress,
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: progressColor.withValues(alpha: 0.20),
                        borderRadius: inRow ? const BorderRadius.horizontal(left: Radius.circular(11)) : null,
                      ),
                    ),
                  ),
                ),
              ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: inRow ? 7 : 8, vertical: inRow ? 0 : (twoLines ? 2 : 4)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (contextUsage?.usageFraction != null) ...[
                    ContextUsageIndicator(usage: contextUsage!),
                    SizedBox(width: inRow ? 5 : 6),
                  ],
                  Flexible(
                    child: Directionality(
                      textDirection: inRow ? TextDirection.ltr : Directionality.of(context),
                      child: twoLines
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Text(
                                  model,
                                  textAlign: inRow ? TextAlign.center : null,
                                  textScaler: scaler,
                                  style: inRow ? modelStyle.copyWith(height: 1.25) : modelStyle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  provider,
                                  textAlign: inRow ? TextAlign.center : null,
                                  textScaler: scaler,
                                  style: AppTypography.text(
                                    context,
                                    color: widget.dimTextColor.withValues(alpha: 0.7),
                                    fontSize: inRow ? 9.5 : 9,
                                  ).copyWith(height: inRow ? 1.25 : null),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            )
                          : Text(
                              inRow ? model : text,
                              textAlign: inRow ? TextAlign.center : null,
                              textScaler: scaler,
                              style: inRow ? modelStyle.copyWith(height: 1.2) : modelStyle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                  ),
                  SizedBox(width: inRow ? 5 : 4),
                  Icon(Icons.keyboard_arrow_down, size: inRow ? 14 : 12, color: widget.dimTextColor),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
