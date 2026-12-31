import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/thinking_control.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/route_thinking_control.dart';
import 'package:sanad_client/features/conversations/presentation/utils/thinking_level_style.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_helpers.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

typedef RouteThinkingModeChipBuilder =
    Widget Function(
      BuildContext context,
      String label, {
      required bool enabled,

      /// Colour of the shown level, or `null` when it names no known level and
      /// for every state that shows no level.
      Color? levelColor,
    });

class RouteThinkingModeSelector extends StatefulWidget {
  final Capability capabilities;
  final ConversationInputSlice inputSlice;
  final DeviceConfig? activeAgent;
  final RouteThinkingModeChipBuilder chipBuilder;

  const RouteThinkingModeSelector({
    super.key,
    required this.capabilities,
    required this.inputSlice,
    required this.activeAgent,
    required this.chipBuilder,
  });

  @override
  State<RouteThinkingModeSelector> createState() => _RouteThinkingModeSelectorState();
}

class _RouteThinkingModeSelectorState extends State<RouteThinkingModeSelector> {
  Object? _applyToken;

  ProviderUsageCubit? _usageCubit() {
    try {
      if (getIt.isRegistered<ProviderUsageCubit>()) {
        return getIt<ProviderUsageCubit>();
      }
    } catch (_) {}
    return null;
  }

  String _logicalDeviceKey(ProviderUsageCubit? cubit) {
    final key = widget.activeAgent?.canonicalDeviceKey;
    if (key != null && key.isNotEmpty) return key;
    return cubit?.localDeviceId ?? '';
  }

  bool _ownerAuthoritative() {
    final owner = _usageCubit();
    if (owner == null) return false;
    return owner.state.isModelSnapshotAuthoritative(_logicalDeviceKey(owner));
  }

  String _displayOwnerKey({
    required ProviderUsageCubit? owner,
    required Session? session,
  }) => ProviderModelSnapshotDisplay.ownerKeyFor(
    conversationId: session?.id,
    logicalDeviceKey: _logicalDeviceKey(owner),
    providerId: RouteThinkingControl.activeProviderId(session: session, inputSlice: widget.inputSlice),
    modelId: RouteThinkingControl.activeModelId(session: session, inputSlice: widget.inputSlice),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRoute();
  }

  @override
  void didUpdateWidget(RouteThinkingModeSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    final session = _currentSession();
    final oldProvider = RouteThinkingControl.activeProviderId(
      session: session,
      inputSlice: oldWidget.inputSlice,
    );
    final newProvider = RouteThinkingControl.activeProviderId(
      session: session,
      inputSlice: widget.inputSlice,
    );
    final oldModel = RouteThinkingControl.activeModelId(
      session: session,
      inputSlice: oldWidget.inputSlice,
    );
    final newModel = RouteThinkingControl.activeModelId(
      session: session,
      inputSlice: widget.inputSlice,
    );
    final deviceChanged = oldWidget.activeAgent?.canonicalDeviceKey != widget.activeAgent?.canonicalDeviceKey;
    final usesModelChanged =
        oldWidget.capabilities.usesModelThinkingControls != widget.capabilities.usesModelThinkingControls;
    if (deviceChanged || usesModelChanged || oldProvider != newProvider || oldModel != newModel) {
      _syncRoute(session: session);
    }
  }

  /// Reads the owning composer cubit, or `null` when this control is mounted
  /// without one (isolated legacy surfaces), so route resolution still renders
  /// without inventing a selection owner.
  ConversationInputCubit? _inputCubit() {
    try {
      return context.read<ConversationInputCubit>();
    } catch (_) {
      return null;
    }
  }

  Session? _currentSession() {
    try {
      return context.read<SessionCubit>().state.selectedSession;
    } catch (_) {
      return null;
    }
  }

  void _syncRoute({Session? session}) {
    if (!widget.capabilities.usesModelThinkingControls) {
      _applyToken = null;
      return;
    }
    unawaited(_ensureSnapshot(session: session));
  }

  /// Emits the single owner ensure intent for the current logical route
  /// target. Fetch admission, freshness and single-flight live in
  /// [ProviderUsageCubit.ensureModelSnapshot], so a widget mount/remount for an
  /// unchanged fresh target is a no-op instead of a new Agent request.
  Future<void> _ensureSnapshot({Session? session, bool force = false}) async {
    final owner = _usageCubit();
    if (owner == null || owner.isClosed) return;
    final activeSession = session ?? _currentSession();
    final providerId = RouteThinkingControl.activeProviderId(
      session: activeSession,
      inputSlice: widget.inputSlice,
    );
    final modelId = RouteThinkingControl.activeModelId(
      session: activeSession,
      inputSlice: widget.inputSlice,
    );
    final key = _logicalDeviceKey(owner);
    final beforeRevision = owner.state.modelSnapshots[key]?.snapshotRevision ?? 0;
    final token = Object();
    _applyToken = token;
    final snapshot = await owner.ensureModelSnapshot(
      agent: widget.activeAgent,
      providerId: providerId,
      modelId: modelId,
      force: force,
      displayOwnerKey: _displayOwnerKey(owner: owner, session: activeSession),
    );
    if (!mounted || owner.isClosed || _applyToken != token || snapshot == null) return;
    final entry = owner.state.modelSnapshots[key];
    final current = entry?.snapshot;
    if (current == null || entry!.hasError || !entry.isAuthoritative) return;
    if (entry.snapshotRevision != beforeRevision) {
      // A newly accepted snapshot is applied exactly once by the owner state
      // listener; completion only applies a cached snapshot whose revision did
      // not change while this ensure call awaited.
      return;
    }
    await _applyEffectiveSelection(current);
  }

  /// A deferred admission waits until the composer owns the conversation it was
  /// resolved for, so the composer's own ownership change is what retries it.
  /// Its published state is passed with it: that state is fresher than the slice
  /// this widget was last built with.
  Future<void> _admitForComposerOwnershipChange(ConversationInputState composerState) {
    final owner = _usageCubit();
    if (owner == null || owner.isClosed) return Future.value();
    final key = _logicalDeviceKey(owner);
    // A retired display-only snapshot never decides what the next send carries.
    final snapshot = owner.state.isModelSnapshotAuthoritative(key) ? owner.state.modelSnapshotFor(key) : null;
    return _applyEffectiveSelection(snapshot, composerState: composerState);
  }

  /// Admits the exact selection this route must carry for the conversation the
  /// composer currently owns, after an authoritative snapshot resolved its
  /// descriptor.
  ///
  /// A valid explicit user choice is kept verbatim, including an exact `Off`.
  /// With no valid explicit choice the route's own known native default is
  /// admitted as an ordinary option through the real composer selection path,
  /// so the rendered choice and the value the next send carries cannot diverge.
  /// A route with no known native default, or one whose declaration no longer
  /// matches a current option, admits no selection at all: the menu stays open
  /// for the user and the request simply omits thinking instead of guessing a
  /// tier. Unknown evidence is never treated as capability proof.
  ///
  /// Resolution always reads the *currently* selected conversation, so a
  /// resolver that finishes after a conversation switch can never write onto the
  /// conversation it started for. Admitting is skipped while the composer still
  /// owns a different conversation, because that write would land on that other
  /// conversation; the deferred admission is retried from the composer's own
  /// ownership change instead of an older captured owner.
  ///
  /// [composerState] is the published state of that ownership change. It is the
  /// authority for the value this route already carries, because this widget's
  /// own slice is a projection built for the previous frame and can still hold
  /// the conversation the composer just left.
  Future<void> _applyEffectiveSelection(
    ModelCacheSnapshotDto? snapshot, {
    ConversationInputState? composerState,
  }) async {
    if (!mounted) return;
    final cubit = _inputCubit();
    if (cubit == null || cubit.isClosed) {
      return;
    }
    final session = _currentSession();
    final composerSessionId = cubit.state.activeSessionId;
    final sessionId = session?.id;
    if (composerSessionId != null && composerSessionId.isNotEmpty && composerSessionId != sessionId) {
      return;
    }
    final descriptor = _descriptorForSession(session, snapshot);
    _publishRouteAdmission(cubit, session: session, descriptor: descriptor);
    if (descriptor != null && descriptor.status == ThinkingCapabilityStatus.unknown) {
      // Unknown evidence is not capability proof: keep the user's explicit
      // choice instead of rewriting it on a guess.
      return;
    }
    final isDraft = sessionId == null || sessionId.isEmpty;
    // A draft resolves from the explicit choice it carries, so an earlier
    // admitted default never stands in for the user's pick when the route
    // changes again; an existing conversation resolves from its own stored
    // selection (see [_currentSelectionId]).
    final currentSelection = isDraft
        ? cubit.explicitNextMessageThinkingMode?.trim()
        : _currentSelectionId(session, composerState: composerState)?.trim();
    final targetSelectionId = RouteThinkingControl.resolveSelectionId(
      descriptor: descriptor,
      selectionId: currentSelection,
    );
    final carriedRaw =
        (composerState != null ? composerState.nextMessageThinkingMode : widget.inputSlice.nextMessageThinkingMode)
            ?.trim();
    final carried = carriedRaw?.isEmpty == true ? null : carriedRaw;
    // Already admitted: never rewrite an unchanged value, so resolution can
    // never loop through the composer state. An existing conversation's own
    // valid stored selection is already its next-send value (selection
    // replaces it); a draft compares only the value it actually carries, so
    // an earlier admitted default is replaced by the explicit pick again.
    if (targetSelectionId == carried || (!isDraft && targetSelectionId == currentSelection)) {
      return;
    }
    if (cubit.isClosed) return;
    // Resolving a route's effective selection is never a user choice, for an
    // existing conversation or a New Conversation draft alike: show the
    // effective value and carry it on the next send, but never write it to the
    // session, the draft or the device (live acceptance 106b r2 G2, Task 122
    // D2). Only an explicit menu choice writes.
    cubit.admitRouteThinkingMode(targetSelectionId);
  }

  /// Tells the composer whether this route's resolved control can carry a
  /// selection. Only an authoritative resolution is published, and only from
  /// resolution (never from `build`), so rendering stays side-effect-free.
  void _publishRouteAdmission(
    ConversationInputCubit cubit, {
    required Session? session,
    required ThinkingControlDescriptorDto? descriptor,
  }) {
    if (!mounted || cubit.isClosed || !widget.capabilities.usesModelThinkingControls || !_ownerAuthoritative()) {
      return;
    }
    final state = RouteThinkingControl.selectorState(
      capabilities: widget.capabilities,
      descriptor: descriptor,
    );
    cubit.reportRouteThinkingAdmission(
      providerId: RouteThinkingControl.activeProviderId(session: session, inputSlice: widget.inputSlice),
      modelId: RouteThinkingControl.activeModelId(session: session, inputSlice: widget.inputSlice),
      admitsSelection: state != RouteThinkingSelectorState.noControl && state != RouteThinkingSelectorState.unknown,
    );
  }

  ThinkingControlDescriptorDto? _descriptorForSession(
    Session? session,
    ModelCacheSnapshotDto? snapshot, {
    bool? isAuthoritative,
  }) {
    final activeProvider = RouteThinkingControl.activeProviderId(
      session: session,
      inputSlice: widget.inputSlice,
    );
    final activeModel = RouteThinkingControl.activeModelId(
      session: session,
      inputSlice: widget.inputSlice,
    );
    final hasPendingRouteChange =
        (widget.inputSlice.nextMessageProviderId != null &&
            widget.inputSlice.nextMessageProviderId != session?.modelProvider) ||
        (widget.inputSlice.nextMessageModel != null && widget.inputSlice.nextMessageModel != session?.model);
    final activeRouteRevision = hasPendingRouteChange ? null : session?.routeRevision;

    return RouteThinkingControl.resolveDescriptor(
      snapshot: snapshot,
      providerInstanceId: activeProvider,
      modelId: activeModel,
      sessionDescriptor: session?.thinkingControl,
      sessionRouteRevision: session?.routeRevision,
      activeRouteRevision: activeRouteRevision,
      sessionProviderId: session?.modelProvider,
      sessionModelId: session?.model,
      isAuthoritative: isAuthoritative ?? _ownerAuthoritative(),
    );
  }

  /// The selection this route already carries for [session].
  ///
  /// The composer cubit owns the pending value, so its published state is used
  /// when it is supplied; otherwise the value comes from this widget's slice.
  String? _currentSelectionId(
    Session? session, {
    ConversationInputState? composerState,
  }) {
    final pending = composerState != null
        ? composerState.nextMessageThinkingMode
        : widget.inputSlice.nextMessageThinkingMode;
    if (widget.capabilities.thinkingModeScope == CapabilityValueScope.message) {
      return pending ?? session?.thinkingMode?.trim();
    }
    final sessionMode = session?.thinkingMode?.trim();
    if (sessionMode != null && sessionMode.isNotEmpty) {
      return sessionMode;
    }
    if (session != null && session.id.isNotEmpty) {
      // An existing conversation with no stored selection shows its route's
      // own default, exactly like a New Conversation drafted from it. A value
      // carried in memory from another conversation or a device-level pick
      // never stands in for it (Task 122 D3); an explicit pick in this
      // conversation is applied to the session itself before it is shown.
      return null;
    }
    return pending;
  }

  List<_ThinkingMenuEntry> _menuEntries({
    required AppLocalizations l10n,
    required Brightness brightness,
    required RouteThinkingSelectorState selectorState,
    required ThinkingControlDescriptorDto? descriptor,
  }) {
    // Choices render strongest-first: the declared order is reversed for display
    // only, so exact native ids, the finite set, dispatch values and native
    // metadata stay untouched. This is a display reversal, never a strength
    // ladder, sort heuristic or provider remapping.
    if (selectorState == RouteThinkingSelectorState.legacy) {
      return widget.capabilities.thinkingModesList.reversed
          .map(
            (mode) => _ThinkingMenuEntry(
              optionId: mode,
              label: mode,
              levelColor: _levelColor(brightness, optionId: mode),
            ),
          )
          .toList(growable: false);
    }
    if (selectorState != RouteThinkingSelectorState.selectable) {
      return const [];
    }
    final nativeDefaultId = RouteThinkingControl.nativeDefaultOption(descriptor)?.id;
    // Every row is one exact declared native option. There is no synthetic
    // Default row: the route's known native default is auto-selected as its own
    // ordinary option, and only that option carries the menu-only hint. An
    // unknown default marks no row at all rather than guessing one.
    return <_ThinkingMenuEntry>[
      ...?descriptor?.options.reversed.map(
        (option) => _ThinkingMenuEntry(
          optionId: option.id,
          label: option.label,
          secondaryLabel: _budgetAnnotation(
            l10n: l10n,
            descriptor: descriptor,
            option: option,
          ),
          isNativeDefault: option.id == nativeDefaultId,
          levelColor: _levelColor(brightness, optionId: option.id, descriptor: descriptor, option: option),
        ),
      ),
    ];
  }

  /// The level colour of one choice; a token budget is never a level, whatever
  /// its preset is called. The caller passes the brightness: reading the theme
  /// through this State would make a theme change re-run the route sync.
  Color? _levelColor(
    Brightness brightness, {
    required String? optionId,
    ThinkingControlDescriptorDto? descriptor,
    ThinkingControlOptionDto? option,
  }) => thinkingLevelColor(
    brightness,
    optionId: optionId,
    isOff: option?.isOff ?? false,
    isBudget: descriptor?.kind == ThinkingControlKind.tokenBudget || option?.budgetTokens != null,
  );

  /// Budget annotation for an option: its exact declared token count when the
  /// descriptor declared one, otherwise a plain budget marker for a
  /// token-budget preset whose count is absent. No token value is ever invented
  /// and an effort-like label is never the whole story for a budget preset.
  String? _budgetAnnotation({
    required AppLocalizations l10n,
    required ThinkingControlDescriptorDto? descriptor,
    required ThinkingControlOptionDto option,
  }) {
    final declaredTokens = RouteThinkingControl.declaredBudgetTokens(option);
    if (declaredTokens != null) {
      return l10n.thinkingModeTokenBudgetAnnotation(declaredTokens);
    }
    if (RouteThinkingControl.isUndeclaredBudgetPreset(
      descriptor: descriptor,
      option: option,
    )) {
      return l10n.thinkingModeTokenBudgetLabel;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.capabilities.usesModelThinkingControls ? _usageCubit() : null;
    if (owner == null) {
      return _buildSelector(context, const ProviderModelSnapshotState());
    }
    final key = _logicalDeviceKey(owner);
    return BlocListener<ProviderUsageCubit, ProviderUsageState>(
      bloc: owner,
      listenWhen: (previous, current) =>
          previous.modelSnapshots[key]?.snapshotRevision != current.modelSnapshots[key]?.snapshotRevision,
      listener: (context, state) {
        if (!mounted || !widget.capabilities.usesModelThinkingControls) return;
        if (state.hasModelSnapshotError(key)) return;
        if (!state.isModelSnapshotAuthoritative(key)) return;
        final snapshot = state.modelSnapshotFor(key);
        if (snapshot != null) {
          unawaited(_applyEffectiveSelection(snapshot));
        }
      },
      child: BlocSelector<ProviderUsageCubit, ProviderUsageState, ProviderModelSnapshotState?>(
        bloc: owner,
        selector: (state) => state.modelSnapshots[key],
        builder: (context, entry) => _buildSelector(
          context,
          entry ?? const ProviderModelSnapshotState(),
        ),
      ),
    );
  }

  Widget _buildSelector(BuildContext context, ProviderModelSnapshotState entry) {
    final l10n = AppLocalizations.of(context)!;
    final usesModelControls = widget.capabilities.usesModelThinkingControls;
    Session? session;
    if (usesModelControls) {
      try {
        session = context.select<SessionCubit, Session?>(
          (cubit) => cubit.state.selectedSession,
        );
      } catch (_) {
        session = null;
      }
    }
    // Display projects the accepted snapshot, or the display-only retained copy
    // only while a reload for this same conversation route runs.
    final snapshot = entry.displaySnapshotFor(
      _displayOwnerKey(owner: _usageCubit(), session: session),
    );
    final descriptor = usesModelControls
        ? _descriptorForSession(
            session,
            snapshot,
            isAuthoritative: entry.isAuthoritative,
          )
        : null;
    final selectorState = RouteThinkingControl.selectorState(
      capabilities: widget.capabilities,
      descriptor: descriptor,
      isLoading: entry.isLoading,
      hasFetchError: entry.hasError,
    );

    Widget content;
    if (selectorState == RouteThinkingSelectorState.unavailable) {
      // The route carries no thinking transport. The control stays visible and
      // disabled so the surface never disappears, and it offers no menu.
      content = KeyedSubtree(
        key: const Key('route_thinking_mode_unavailable'),
        child: Tooltip(
          message: l10n.thinkingModeUnavailableTooltip,
          child: widget.chipBuilder(
            context,
            l10n.thinkingModeUnavailableLabel,
            enabled: false,
          ),
        ),
      );
    } else if (selectorState == RouteThinkingSelectorState.loading) {
      // Nothing was ever known for this route: a fixed-size placeholder carries
      // no loading word, with its copy in the tooltip and semantic label only.
      final loadingLabel = l10n.thinkingModeLoadingLabel;
      content = KeyedSubtree(
        key: const Key('route_thinking_mode_loading'),
        child: Tooltip(
          message: loadingLabel,
          child: Semantics(
            label: loadingLabel,
            child: widget.chipBuilder(
              context,
              '',
              enabled: false,
            ),
          ),
        ),
      );
    } else if (selectorState == RouteThinkingSelectorState.fetchFailure) {
      content = KeyedSubtree(
        key: const Key('route_thinking_mode_fetch_failure'),
        child: InkWell(
          onTap: () => unawaited(_ensureSnapshot(force: true)),
          child: Tooltip(
            message: l10n.thinkingModeFetchFailureTooltip,
            child: widget.chipBuilder(
              context,
              l10n.thinkingModeRetryLabel,
              enabled: true,
            ),
          ),
        ),
      );
    } else if (selectorState == RouteThinkingSelectorState.noControl) {
      content = KeyedSubtree(
        key: const Key('route_thinking_mode_no_control'),
        child: Tooltip(
          message: l10n.thinkingModeNoControlTooltip,
          child: widget.chipBuilder(
            context,
            l10n.thinkingModeNoControlLabel,
            enabled: false,
          ),
        ),
      );
    } else if (selectorState == RouteThinkingSelectorState.unknown) {
      content = KeyedSubtree(
        key: const Key('route_thinking_mode_unknown'),
        child: Tooltip(
          message: l10n.thinkingModeUnknownTooltip,
          child: widget.chipBuilder(
            context,
            l10n.thinkingModeUnknownLabel,
            enabled: false,
          ),
        ),
      );
    } else {
      final storedSelection = _currentSelectionId(session)?.trim();
      final isLegacy = selectorState == RouteThinkingSelectorState.legacy;
      // The control shows the conversation's stored selection, or the route's
      // own effective selection (its known native default) when nothing valid
      // is stored. That is exactly what the next send carries, and showing it
      // never writes it (live acceptance 106b r2 G2).
      final currentSelection = isLegacy || descriptor == null
          ? storedSelection
          : RouteThinkingControl.resolveSelectionId(descriptor: descriptor, selectionId: storedSelection);
      final legacyCheckedId = isLegacy
          ? RouteThinkingControl.checkedMenuEntryId(
              selectionId: currentSelection,
              legacyModes: widget.capabilities.thinkingModesList,
            )
          : null;
      final checkedOptionId = isLegacy
          ? legacyCheckedId
          : RouteThinkingControl.checkedMenuEntryId(
              selectionId: currentSelection,
              legacyModes: const [],
            );
      // The control always shows a selected value (user rule 2026-10-21): the
      // exact admitted option, a legacy device-list match, or — when nothing
      // valid is stored and no layer declares a valid default — the selected
      // "Provider default" state, which sends no thinking field. There is no
      // empty or "not selected" state, and the menu still lists only the
      // declared native options.
      final label =
          RouteThinkingControl.labelForSelection(
            descriptor: descriptor,
            selectionId: currentSelection,
          ) ??
          legacyCheckedId ??
          l10n.thinkingModeProviderDefaultSelectedLabel;

      final selectedOption = descriptor?.options.where((option) => option.id == currentSelection).firstOrNull;
      final selectedBudgetAnnotation = selectedOption == null
          ? null
          : _budgetAnnotation(
              l10n: l10n,
              descriptor: descriptor,
              option: selectedOption,
            );

      final selectTooltip = selectedBudgetAnnotation == null
          ? l10n.thinkingModeSelectTooltip
          : l10n.thinkingModeSelectBudgetTooltip(selectedBudgetAnnotation);
      final brightness = Theme.of(context).brightness;
      final levelColor = isLegacy
          ? _levelColor(brightness, optionId: legacyCheckedId)
          : _levelColor(brightness, optionId: selectedOption?.id, descriptor: descriptor, option: selectedOption);

      final menuEntries = _menuEntries(
        l10n: l10n,
        brightness: brightness,
        selectorState: selectorState,
        descriptor: descriptor,
      );

      content = PopupMenuButton<String>(
        key: const Key('route_thinking_mode_selector_button'),
        requestFocus: AppPlatform.isMobile ? false : null,
        onOpened: AppPlatform.isMobile ? () => dismissComposerKeyboardForOverlay(context) : null,
        // The icon-only chip hides the word, so the tooltip names the level.
        tooltip: [label, selectTooltip].join(' — '),
        // Bounded width so a label plus its budget annotation stays readable
        // instead of overflowing the menu row.
        constraints: const BoxConstraints(minWidth: 240),
        child: widget.chipBuilder(context, label, enabled: true, levelColor: levelColor),
        itemBuilder: (context) {
          final theme = Theme.of(context);
          return menuEntries
              .map(
                (entry) {
                  final isSelected = entry.optionId == checkedOptionId;
                  final secondaryLabel = entry.secondaryLabel;
                  // The native-default hint is a menu-only annotation below the
                  // default's own option: it never reaches the chip, and a route
                  // without a known native default shows no hint at all.
                  final defaultHint = entry.isNativeDefault ? l10n.thinkingModeProviderDefaultHint : null;
                  return PopupMenuItem<String>(
                    key: Key('thinking_mode_option_${entry.optionId}'),
                    value: entry.optionId,
                    height: 40,
                    padding: EdgeInsets.zero,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 40),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      color: isSelected ? theme.colorScheme.onSurface.withValues(alpha: 0.06) : null,
                      child: Row(
                        children: [
                          Icon(
                            Symbols.neurology,
                            size: 19,
                            color: entry.levelColor ?? theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.label,
                                  key: Key('thinking_mode_title_${entry.optionId}'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w400),
                                ),
                                if (secondaryLabel != null)
                                  Text(
                                    secondaryLabel,
                                    key: Key('thinking_mode_secondary_${entry.optionId}'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                if (defaultHint != null)
                                  Text(
                                    defaultHint,
                                    key: Key('thinking_mode_default_hint_${entry.optionId}'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          if (isSelected)
                            Icon(
                              Icons.check,
                              key: Key('thinking_mode_check_${entry.optionId}'),
                              size: 17,
                              color: theme.colorScheme.primary,
                            )
                          else
                            const SizedBox(
                              key: Key('thinking_mode_check_placeholder'),
                              width: 17,
                            ),
                        ],
                      ),
                    ),
                  );
                },
              )
              .toList(growable: false);
        },
        onSelected: (optionId) {
          // Every choice dispatches its exact declared option id; the route's
          // own native default is a real option id, never a reserved string.
          unawaited(
            context.read<ConversationInputCubit>().selectThinkingMode(
              scope: widget.capabilities.thinkingModeScope,
              thinkingMode: optionId,
            ),
          );
        },
      );
    }

    if (!usesModelControls) {
      return content;
    }

    Widget wrapped = content;
    // A deferred admission waits until the composer owns the conversation it was
    // resolved for, so the composer's own ownership change is what retries it.
    // A New Conversation draft also re-resolves when its carried value changes
    // without a route change (a draft restore), so the shown default and the
    // value the next send carries never diverge. Admission is idempotent.
    try {
      context.read<ConversationInputCubit>();
      wrapped = BlocListener<ConversationInputCubit, ConversationInputState>(
        listenWhen: (previous, current) =>
            previous.activeSessionId != current.activeSessionId ||
            ((current.activeSessionId?.isEmpty ?? true) &&
                previous.nextMessageThinkingMode != current.nextMessageThinkingMode),
        listener: (context, state) {
          unawaited(_admitForComposerOwnershipChange(state));
        },
        child: wrapped,
      );
    } catch (_) {}
    try {
      context.read<SessionCubit>();
      wrapped = BlocListener<SessionCubit, SessionState>(
        listenWhen: (previous, current) => previous.selectedSession != current.selectedSession,
        listener: (context, state) {
          _syncRoute(session: state.selectedSession);
        },
        child: wrapped,
      );
    } catch (_) {}
    return wrapped;
  }
}

class _ThinkingMenuEntry {
  final String optionId;
  final String label;

  /// Optional annotation under the label: the declared token budget of a budget
  /// preset.
  final String? secondaryLabel;

  /// True only for the one option the descriptor declared as this route's native
  /// default, which carries the menu-only provider-default hint.
  final bool isNativeDefault;

  /// Colour of the level this option names, or `null` for a neutral row.
  final Color? levelColor;

  const _ThinkingMenuEntry({
    required this.optionId,
    required this.label,
    this.secondaryLabel,
    this.isNativeDefault = false,
    this.levelColor,
  });
}
