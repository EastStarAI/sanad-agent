import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/navigation/device_product_surface.dart';
import 'package:sanad_client/core/presentation/activity/activity_pulse_clock.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:sanad_client/features/schedules/presentation/bloc/schedules_cubit.dart';
import 'package:sanad_client/features/schedules/presentation/schedules_chrome_scope.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../../../../devices/domain/models/device_config.dart';
import '../../../../devices/presentation/bloc/device_capabilities_cubit.dart';
import '../../../../devices/presentation/bloc/device_capabilities_state.dart';
import '../../../../devices/domain/models/capability.dart';
import '../../../../../utils/app_platform.dart';
import '../../../domain/models/session.dart';
import '../../../domain/models/session_attention_state.dart';
import '../../bloc/session_cubit.dart';
import '../../bloc/session_state.dart';
import '../../utils/text_utils.dart';

enum _RowVisualState {
  permission,
  question,
  blocked,
  waiting,
  stopping,
  running,
  queued,
  normal,
}

/// A single conversation row in the sidebar (Plan 32c Gate C0).
///
/// This is the most granular rebuild unit: a row rebuilds only when its own
/// selection, processing, or pending-suspension slice changes. It reads a
/// narrow [SessionState] projection via `BlocBuilder.buildWhen` and never
/// touches cache or pagination.
///
/// The row emits a navigation intent ([onSelected]) instead of mutating
/// selection directly so the parent owns routing. Rename/delete stay here
/// because they are per-row affordances gated by device capabilities.
class SidebarConversationRow extends StatefulWidget {
  final DeviceConfig device;
  final Session session;
  final bool isDrawerMode;
  final VoidCallback onSelected;

  @visibleForTesting
  static void Function(String deviceId, String sessionId)? debugOnSessionRowBuild;

  const SidebarConversationRow({
    super.key,
    required this.device,
    required this.session,
    required this.onSelected,
    this.isDrawerMode = false,
  });

  @override
  State<SidebarConversationRow> createState() => _SidebarConversationRowState();
}

class _SidebarConversationRowState extends State<SidebarConversationRow> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SessionCubit, SessionState>(
      key: ValueKey(
        'sidebar-row-state:${widget.device.id}:${widget.session.id}:'
        '${widget.session.updatedAt.microsecondsSinceEpoch}:${widget.session.title}',
      ),
      buildWhen: (previous, current) {
        return _isSelected(previous) != _isSelected(current) || _attention(previous) != _attention(current);
      },
      builder: (context, state) {
        assert(() {
          SidebarConversationRow.debugOnSessionRowBuild?.call(widget.device.id, widget.session.id);
          return true;
        }());
        // A product surface (Schedules, Capabilities) owns the main pane, so
        // the conversation keeps its state but must not read as selected. The
        // route restores the highlight when a conversation is shown again.
        final productSurfaceActive =
            DeviceProductSurfaceScope.of(context) !=
            DeviceProductSurface.conversation;
        final isSelected = !productSurfaceActive && _isSelected(state);
        final attention = _attention(state);
        final theme = Theme.of(context);

        final visualState = _getVisualState(attention);
        final displayTitle = widget.session.title.replaceAll(RegExp(r'\n'), ' ');
        final titleDirection = TextUtils.getTextDirection(displayTitle);

        final leadingWidth = 16.0;
        final leadingSize = 14.0;

        final leadingWidget = switch (visualState) {
          _RowVisualState.running => SizedBox(
            key: const Key('sidebar_session_busy_indicator'),
            width: 8,
            height: 8,
            child: _BusyDot(phaseOffset: _busyDotPhaseFor(widget.session.id)),
          ),
          _RowVisualState.question => Icon(
            Icons.help_outline,
            color: theme.colorScheme.primary,
            size: leadingSize,
          ),
          _RowVisualState.permission => Icon(
            Icons.pending_actions_outlined,
            color: theme.colorScheme.tertiary,
            size: leadingSize,
          ),
          _RowVisualState.blocked => Icon(
            Icons.error_outline,
            color: theme.colorScheme.error,
            size: leadingSize,
          ),
          _RowVisualState.waiting => Icon(
            Icons.schedule_outlined,
            color: theme.colorScheme.tertiary,
            size: leadingSize,
          ),
          _RowVisualState.stopping => Icon(
            Icons.stop_circle_outlined,
            color: theme.colorScheme.error,
            size: leadingSize,
          ),
          _RowVisualState.queued => Icon(
            Icons.queue_outlined,
            color: theme.colorScheme.secondary,
            size: leadingSize,
          ),
          _RowVisualState.normal => const SizedBox.shrink(),
        };

        final leadingContainer = SizedBox(
          width: leadingWidth,
          height: leadingWidth,
          child: Center(
            child: leadingWidget,
          ),
        );

        return MouseRegion(
          onEnter: (_) => setState(() => _isHovered = true),
          onExit: (_) => setState(() => _isHovered = false),
          child: Container(
            margin: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 0,
            ),
            decoration: BoxDecoration(
              color: isSelected ? theme.colorScheme.surfaceContainer : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              clipBehavior: Clip.antiAlias,
              child: Semantics(
                button: true,
                selected: isSelected,
                label: AppLocalizations.of(
                  context,
                )!.conversationSemantics(widget.session.title),
                child: ListTile(
                  dense: true,
                  minLeadingWidth: leadingWidth,
                  contentPadding: const EdgeInsets.only(
                    left: 8,
                    right: 0,
                  ),
                  minVerticalPadding: 2,
                  title: BlocSelector<DeviceCapabilitiesCubit, DeviceCapabilitiesState, bool>(
                    selector: (state) => state.getForAgent(widget.device.id).supportsUpdateSessionName,
                    builder: (context, supportsRename) => GestureDetector(
                      key: ValueKey('sidebar_session_title:${widget.session.id}'),
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: supportsRename
                          ? () => _showRenameDialog(
                              context,
                              context.read<SessionCubit>(),
                              widget.device,
                              widget.session,
                            )
                          : null,
                      child: Row(
                        children: [
                          Expanded(
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(
                                displayTitle,
                                textDirection: titleDirection,
                                textAlign: TextAlign.start,
                                maxLines: 1,
                                style: TextStyle(
                                  color: isSelected ? theme.colorScheme.onSurface : theme.colorScheme.onSurfaceVariant,
                                  fontSize: 12,
                                  fontWeight: isSelected ? FontWeight.w500 : FontWeight.normal,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          ConversationScheduleMarker(
                            deviceId: widget.device.id,
                            sessionId: widget.session.id,
                          ),
                        ],
                      ),
                    ),
                  ),
                  leading: leadingContainer,
                  onTap: widget.onSelected,
                  onLongPress: () {
                    _showMobileSessionOptions(context, widget.device, widget.session);
                  },
                  trailing: _SidebarSessionTrailing(
                    device: widget.device,
                    session: widget.session,
                    isHovered: _isHovered,
                    isDrawerMode: widget.isDrawerMode,
                  ),
                  hoverColor: theme.colorScheme.surfaceContainer.withValues(alpha: 0.8),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  bool _isSelected(SessionState state) =>
      state.selectedSession?.id == widget.session.id && state.selectedSession?.deviceId == widget.device.id;
  SessionAttentionState? _attention(SessionState state) => state.attentionStateFor(widget.device.id, widget.session.id);

  _RowVisualState _getVisualState(SessionAttentionState? attention) {
    return switch (attention?.visualState) {
      SessionAttentionVisualState.userQuestionOrPermission =>
        attention?.pendingSuspendedRequest?.toolName == 'system_ask_user'
            ? _RowVisualState.question
            : _RowVisualState.permission,
      SessionAttentionVisualState.blockedOrFatal => _RowVisualState.blocked,
      SessionAttentionVisualState.waiting => _RowVisualState.waiting,
      SessionAttentionVisualState.stopping => _RowVisualState.stopping,
      SessionAttentionVisualState.runningOrResuming => _RowVisualState.running,
      SessionAttentionVisualState.queued => _RowVisualState.queued,
      SessionAttentionVisualState.normal || null => attention?.showsBackgroundPulse == true
          ? _RowVisualState.running
          : _RowVisualState.normal,
    };
  }
}

/// Compact relative time localized via the shared app locale snapshot.
/// [localeOverride] lets call sites that already hold a BuildContext inject
/// the real app locale; fallback uses the platform locale.
String formatCompactRelativeTime(DateTime dateTime, {Locale? localeOverride}) {
  final resolved = localeOverride ?? WidgetsBinding.instance.platformDispatcher.locale;
  final l10n = lookupAppLocalizations(
    const {'ar', 'en'}.contains(resolved.languageCode) ? resolved : const Locale('en'),
  );
  final now = DateTime.now();
  final diff = now.difference(dateTime);

  // Locale-aware relative time: The single app locale lives on the shared
  // localizations binding, not the platform dispatcher.
  if (diff.isNegative || diff.inSeconds < 10) {
    return l10n.timeNow;
  }
  if (diff.inSeconds < 60) {
    return l10n.secondsShort(diff.inSeconds);
  }
  if (diff.inMinutes < 60) {
    return l10n.minutesShort(diff.inMinutes);
  }
  if (diff.inHours < 24) {
    return l10n.hoursShort(diff.inHours);
  }
  if (diff.inDays < 7) {
    return l10n.daysShort(diff.inDays);
  }
  if (diff.inDays < 30) {
    final weeks = (diff.inDays / 7).floor();
    return l10n.weeksShort(weeks);
  }
  if (diff.inDays < 365) {
    final months = (diff.inDays / 30).floor();
    return l10n.monthsShort(months);
  }
  final years = (diff.inDays / 365).floor();
  return l10n.yearsShort(years);
}

void _showMobileSessionOptions(
  BuildContext context,
  DeviceConfig device,
  Session session, [
  Capability? capabilities,
]) {
  final caps = capabilities ?? context.read<DeviceCapabilitiesCubit>().state.getForAgent(device.id);
  final hasOptions = caps.supportsUpdateSessionName || caps.supportsDeleteSession;
  if (!hasOptions) return;

  final sessionCubit = context.read<SessionCubit>();
  final theme = Theme.of(context);

  unawaited(
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  session.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const Divider(height: 1),
              if (caps.supportsUpdateSessionName)
                ListTile(
                  leading: Icon(Icons.edit_outlined, size: 20, color: theme.colorScheme.onSurface),
                  title: Text(
                    AppLocalizations.of(context)!.rename,
                    style: const TextStyle(fontSize: 14),
                  ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _showRenameDialog(context, sessionCubit, device, session);
                  },
                ),
              if (caps.supportsDeleteSession)
                ListTile(
                  leading: const Icon(Icons.delete_outline, size: 20, color: Colors.redAccent),
                  title: Text(
                    AppLocalizations.of(context)!.delete,
                    style: const TextStyle(fontSize: 14, color: Colors.redAccent),
                  ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _showDeleteConfirmation(context, sessionCubit, device, session);
                  },
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

void _showRenameDialog(BuildContext context, SessionCubit sessionCubit, DeviceConfig device, Session session) {
  var titleText = session.title;
  void onRename() {
    final text = titleText.trim();
    if (text.isNotEmpty) {
      unawaited(sessionCubit.updateSessionTitle(agent: device, session: session, title: text));
      Navigator.pop(context);
    }
  }

  unawaited(
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(AppLocalizations.of(context)!.renameSession),
        content: TextFormField(
          cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
          initialValue: session.title,
          autofocus: true,
          decoration: InputDecoration(
            hintText: AppLocalizations.of(context)!.newTitleHint,
          ),
          onChanged: (val) => titleText = val,
          onFieldSubmitted: (_) => onRename(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(AppLocalizations.of(context)!.cancel),
          ),
          TextButton(
            onPressed: onRename,
            child: Text(AppLocalizations.of(context)!.rename),
          ),
        ],
      ),
    ),
  );
}

void _showDeleteConfirmation(BuildContext context, SessionCubit sessionCubit, DeviceConfig device, Session session) {
  // Schedules that dispatch into this conversation are paused by the Agent, never
  // deleted (S23); the warning is derived from the same schedule.list snapshot
  // the sidebar marker reads, so it costs no extra command.
  final ownedScheduleExists = conversationOwnsSchedules(context, device.id, session.id);
  final failureMessage = AppLocalizations.of(context)!.conversationDeleteFailed;
  // Both are owned by the app shell, so they outlive the confirmation route and
  // the row that opened it: the dialog is only popped through this navigator,
  // and a failed deletion reports through this messenger after the row the user
  // confirmed is already gone from the sidebar.
  final dialogNavigator = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.of(context);
  unawaited(
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppLocalizations.of(context)!.deleteSession),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              AppLocalizations.of(context)!.deleteSessionBody(session.title),
            ),
            ConversationDeleteWarning(hasOwnedSchedules: ownedScheduleExists),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('conversation_delete_cancel_btn'),
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(AppLocalizations.of(context)!.cancel),
          ),
          TextButton(
            key: const Key('conversation_delete_confirm_btn'),
            onPressed: () {
              // Confirming accepts the intent, so the dialog closes right here
              // rather than waiting for the delete round-trip: the row leaving
              // the sidebar is the deletion's only feedback.
              dialogNavigator.pop();
              unawaited(
                _deleteConfirmedSession(
                  sessionCubit: sessionCubit,
                  device: device,
                  session: session,
                  messenger: messenger,
                  failureMessage: failureMessage,
                ),
              );
            },
            child: Text(
              AppLocalizations.of(context)!.delete,
              style: const TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Runs a confirmed deletion after its dialog is already closed.
///
/// The confirmation never waits on this future, so the delete round-trip
/// cannot hold the dialog open. A refusal still needs a surface: it is
/// reported through the messenger captured before the round-trip, because a
/// successful delete also removes the row that would otherwise anchor a toast.
Future<void> _deleteConfirmedSession({
  required SessionCubit sessionCubit,
  required DeviceConfig device,
  required Session session,
  required ScaffoldMessengerState messenger,
  required String failureMessage,
}) async {
  try {
    await sessionCubit.deleteSession(agent: device, session: session);
  } catch (_) {
    if (!messenger.mounted) return;
    ToastUtils.showError(messenger.context, failureMessage);
  }
}

class _SidebarSessionTrailing extends StatelessWidget {
  final DeviceConfig device;
  final Session session;
  final bool isHovered;
  final bool isDrawerMode;

  const _SidebarSessionTrailing({
    required this.device,
    required this.session,
    required this.isHovered,
    required this.isDrawerMode,
  });

  @override
  Widget build(BuildContext context) {
    final isMobile = AppPlatform.isMobile;
    final theme = Theme.of(context);

    return BlocSelector<DeviceCapabilitiesCubit, DeviceCapabilitiesState, Capability>(
      selector: (state) => state.getForAgent(device.id),
      builder: (context, caps) {
        final hasOptions = caps.supportsUpdateSessionName || caps.supportsDeleteSession;

        if (isMobile) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (hasOptions) {
                _showMobileSessionOptions(context, device, session, caps);
              }
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Text(
                formatCompactRelativeTime(session.updatedAt, localeOverride: Localizations.maybeLocaleOf(context)),
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                  fontSize: 10,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ),
          );
        }

        final showOptions = isHovered && hasOptions;
        return SizedBox(
          width: 32,
          height: 32,
          child: Stack(
            alignment: Alignment.centerRight,
            children: [
              Visibility(
                visible: showOptions,
                maintainState: true,
                maintainAnimation: true,
                child: PopupMenuButton<String>(
                  tooltip: '',
                  icon: Icon(
                    Icons.more_vert,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                    size: 14,
                  ),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  onSelected: (value) {
                    final sessionCubit = context.read<SessionCubit>();
                    switch (value) {
                      case 'rename':
                        _showRenameDialog(context, sessionCubit, device, session);
                      case 'delete':
                        _showDeleteConfirmation(context, sessionCubit, device, session);
                    }
                  },
                  itemBuilder: (context) => [
                    ...switch (caps.supportsUpdateSessionName) {
                      true => [
                        PopupMenuItem(
                          value: 'rename',
                          height: 32,
                          child: Row(
                            children: [
                              Icon(Icons.edit_outlined, size: 14, color: theme.colorScheme.onSurfaceVariant),
                              const SizedBox(width: 8),
                              Text(
                                AppLocalizations.of(context)!.rename,
                                style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                      false => const <PopupMenuItem<String>>[],
                    },
                    ...switch (caps.supportsDeleteSession) {
                      true => [
                        PopupMenuItem(
                          value: 'delete',
                          height: 32,
                          child: Row(
                            children: [
                              Icon(Icons.delete_outline, size: 14, color: Colors.redAccent),
                              const SizedBox(width: 8),
                              Text(
                                AppLocalizations.of(context)!.delete,
                                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                      false => const <PopupMenuItem<String>>[],
                    },
                  ],
                ),
              ),
              if (!showOptions)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    formatCompactRelativeTime(session.updatedAt, localeOverride: Localizations.maybeLocaleOf(context)),
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                      fontSize: 10,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Animates reorder/insert/delete changes for a small sidebar section without
/// taking ownership of ordering. The cache/store still provides the canonical
/// child order; this widget gives moved items a smooth slide transition using
/// position-tracking so live entry bumps are visible and keep scroll
/// position intact.
///
/// Each child must use a stable key (typically [ValueKey] with the session id)
/// so the framework's reconciliation maps old children to new children
/// correctly. This widget tracks the screen position of each item before and
/// after a data change, then applies a [Transform.translate] that eases the
/// item from its old visual position to its new one.
class AnimatedListDiffColumn extends StatefulWidget {
  final List<String> itemIds;
  final List<Widget> children;
  final Duration duration;
  final Curve curve;

  const AnimatedListDiffColumn({
    super.key,
    required this.itemIds,
    required this.children,
    this.duration = const Duration(milliseconds: 180),
    this.curve = Curves.easeOutCubic,
  }) : assert(itemIds.length == children.length);

  @override
  State<AnimatedListDiffColumn> createState() => _AnimatedListDiffColumnState();
}

class _AnimatedListDiffColumnState extends State<AnimatedListDiffColumn> with TickerProviderStateMixin {
  final Map<String, GlobalKey> _itemKeys = {};
  Map<String, double> _oldPositions = const {};
  final Map<String, AnimationController> _moveControllers = {};
  final Map<String, Animation<double>> _moveAnimations = {};
  bool _pendingMoveCheck = false;

  @override
  void initState() {
    super.initState();
    for (final id in widget.itemIds) {
      _itemKeys[id] = GlobalKey();
    }
  }

  @override
  void didUpdateWidget(AnimatedListDiffColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    _recordPositions();
    final newIds = Set<String>.from(widget.itemIds);
    _itemKeys.removeWhere((id, _) => !newIds.contains(id));
    for (final id in widget.itemIds) {
      _itemKeys.putIfAbsent(id, () => GlobalKey());
    }
    _pendingMoveCheck = true;
  }

  void _recordPositions() {
    final parentBox = context.findRenderObject() as RenderBox?;
    if (parentBox == null || !parentBox.hasSize) return;

    final positions = <String, double>{};
    for (final entry in _itemKeys.entries) {
      final renderBox = entry.value.currentContext?.findRenderObject() as RenderBox?;
      if (renderBox?.hasSize == true) {
        positions[entry.key] = renderBox!.localToGlobal(Offset.zero, ancestor: parentBox).dy;
      }
    }
    _oldPositions = positions;
  }

  @override
  void dispose() {
    for (final controller in _moveControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_pendingMoveCheck) {
      _pendingMoveCheck = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkMoves());
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < widget.children.length; i++) _buildAnimatedItem(i),
      ],
    );
  }

  Widget _buildAnimatedItem(int index) {
    final id = widget.itemIds[index];
    final child = SizedBox(
      key: _itemKeys[id],
      child: widget.children[index],
    );

    final moveAnimation = _moveAnimations[id];
    if (moveAnimation != null) {
      return AnimatedBuilder(
        animation: moveAnimation,
        builder: (context, animatedChild) {
          return Transform.translate(
            offset: Offset(0, moveAnimation.value),
            child: animatedChild,
          );
        },
        child: child,
      );
    }

    return child;
  }

  void _checkMoves() {
    if (!mounted) return;
    final parentBox = context.findRenderObject() as RenderBox?;
    if (parentBox == null || !parentBox.hasSize) return;

    final newPositions = <String, double>{};
    for (final entry in _itemKeys.entries) {
      final renderBox = entry.value.currentContext?.findRenderObject() as RenderBox?;
      if (renderBox?.hasSize == true) {
        newPositions[entry.key] = renderBox!.localToGlobal(Offset.zero, ancestor: parentBox).dy;
      }
    }

    final oldPositions = _oldPositions;
    final controllersToStart = <AnimationController>[];

    for (final id in widget.itemIds) {
      final oldPos = oldPositions[id];
      final newPos = newPositions[id];
      if (oldPos == null || newPos == null) continue;

      final delta = oldPos - newPos;
      if (delta.abs() <= 0.5) continue;

      _moveControllers[id]?.dispose();

      final controller = AnimationController(
        vsync: this,
        duration: widget.duration,
      );
      final animation = Tween<double>(begin: delta, end: 0.0).animate(
        CurvedAnimation(parent: controller, curve: widget.curve),
      );

      _moveControllers[id] = controller;
      _moveAnimations[id] = animation;
      controllersToStart.add(controller);

      controller.addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          if (!mounted) return;
          setState(() {
            _moveControllers[id]?.dispose();
            _moveControllers.remove(id);
            _moveAnimations.remove(id);
          });
        }
      });
    }

    _oldPositions = newPositions;
    if (controllersToStart.isEmpty) return;
    setState(() {});
    for (final controller in controllersToStart) {
      unawaited(controller.forward());
    }
  }
}

/// Gives each row its own point in the breathing cycle so two running
/// conversations never flash at the same moment while they still share one
/// clock and one frame budget.
int _busyDotPhaseFor(String sessionId) {
  var sum = 0;
  for (final unit in sessionId.codeUnits) {
    sum = (sum + unit) % _kBusyDotCycleSteps;
  }
  return sum;
}

class _BusyDot extends StatefulWidget {
  /// Step offset inside the breathing cycle, unique per conversation.
  final int phaseOffset;

  const _BusyDot({this.phaseOffset = 0});
  @override
  State<_BusyDot> createState() => _BusyDotState();
}

/// Steps of the busy-dot breathing cycle on [ActivityPulseClock.instance]'s
/// sixteen steps per second cadence: thirty-two steps make a two second
/// breath, matching the original pulse's duration while each step changes
/// alpha by only one sixteenth.
const int _kBusyDotCycleSteps = 32;

class _BusyDotState extends State<_BusyDot> {
  bool _attached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAttachment();
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  /// The dot breathes on the shared low-cadence clock while it can be seen and
  /// motion is allowed; a hidden row or Reduce Motion leaves it static.
  bool _animationAllowed() =>
      ActivityAnimationPolicy.allowContinuousActivityAnimation &&
      TickerMode.valuesOf(context).enabled &&
      ActivityPulseClock.motionAllowed(context);

  void _syncAttachment() {
    final allowed = _animationAllowed();
    if (allowed == _attached) return;
    if (allowed) {
      ActivityPulseClock.instance.retain();
      _attached = true;
    } else {
      _detach();
    }
  }

  void _detach() {
    if (!_attached) return;
    ActivityPulseClock.instance.release();
    _attached = false;
  }

  @override
  Widget build(BuildContext context) {
    if (!_attached) {
      return Container(
        key: const Key('sidebar_busy_dot_static'),
        width: 8,
        height: 8,
        decoration: const BoxDecoration(
          color: Color(0xFF22C55E),
          shape: BoxShape.circle,
        ),
      );
    }

    final primary = Theme.of(context).colorScheme.primary;
    // Brightness only, sampled from a smooth cosine: each step moves alpha by
    // a few percent on an eight pixel dot, so the breath reads as continuous
    // even though it updates eight times per second.
    return RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: ActivityPulseClock.instance.steps,
        builder: (context, step, _) {
          final phase = ((step + widget.phaseOffset) % _kBusyDotCycleSteps) / _kBusyDotCycleSteps;
          // Full fade to transparent with a linear up/down ramp: every step
          // moves alpha by the same small amount, so no single step jumps out
          // the way the cosine's steep middle did.
          final breathe = 1 - (2 * phase - 1).abs();
          return Container(
            key: const Key('sidebar_busy_dot_animated'),
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: primary.withValues(alpha: breathe),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: primary.withValues(alpha: 0.5 * breathe),
                  blurRadius: 4,
                  spreadRadius: 1,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// The compact badge that marks a conversation owning at least one schedule
/// (Task 139 C1, S12).
///
/// It reads the chrome's one `schedule.list` snapshot through [SchedulesScope],
/// so it issues no command of its own, and it renders nothing when the subtree
/// has no schedules scope (a sidebar pumped on its own) or when the conversation
/// owns none.
class ConversationScheduleMarker extends StatelessWidget {
  const ConversationScheduleMarker({super.key, required this.deviceId, required this.sessionId});

  final String deviceId;
  final String sessionId;

  @override
  Widget build(BuildContext context) {
    final cubit = SchedulesScope.cubitFor(context, deviceId);
    if (cubit == null) return const SizedBox.shrink();
    return BlocSelector<SchedulesCubit, SchedulesState, bool>(
      bloc: cubit,
      selector: (state) => state.conversationIdsWithSchedules.contains(sessionId),
      builder: (context, ownsSchedules) {
        if (!ownsSchedules) return const SizedBox.shrink();
        final l10n = AppLocalizations.of(context)!;
        return Tooltip(
          message: l10n.scheduleHasSchedules,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 6),
            child: Icon(
              Icons.event_note_rounded,
              key: Key('schedule_marker_$sessionId'),
              size: 13,
              color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        );
      },
    );
  }
}

/// The Schedules sentence of the conversation delete confirmation (Task 139
/// S23).
///
/// Deleting a conversation never deletes its schedules: the Agent pauses them,
/// and this warning is the only place the user is told. It renders nothing when
/// no schedule depends on the conversation.
class ConversationDeleteWarning extends StatelessWidget {
  const ConversationDeleteWarning({super.key, required this.hasOwnedSchedules});

  final bool hasOwnedSchedules;

  @override
  Widget build(BuildContext context) {
    if (!hasOwnedSchedules) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        AppLocalizations.of(context)!.scheduleConversationDeleteWarning,
        key: const Key('conversation_delete_schedules_warning'),
        style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12),
      ),
    );
  }
}
