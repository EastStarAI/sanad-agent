import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/presentation/widgets/stop_action_button.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/features/dictation/presentation/utils/dictation_insertion.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_transcription_picker.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_transcription_picker_ownership.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// Composer mic button: starts, stops, and cancels a daemon-side dictation
/// session, and owns the composer range the transcript is written into.
///
/// The parent gates this widget on `capabilities.supportsDictation`; a device
/// that cannot dictate must render a disabled explainer instead.
///
/// Ownership notes (reference parity, see `features/dictation/AGENTS.md`):
/// * the session belongs to one [scopeKey]; changing it cancels the live
///   session so no transcript crosses conversations,
/// * writes are deferred while an IME composition is live,
/// * the caret is never stolen from outside the dictation range,
/// * the pre-session composer value is captured so cancel is one undo step,
/// * the client mirrors the daemon's session cap and stops itself at it.
class DictationMicButton extends StatefulWidget {
  const DictationMicButton({
    super.key,
    required this.chatController,
    required this.device,
    this.scopeKey,
    this.focusNode,
    this.dimTextColor,
    this.sessionLimit = const Duration(minutes: 5),
    this.recordingLook = true,
  });

  final SlashCommandTextController chatController;
  final DeviceConfig? device;

  /// Identity of the composer/conversation this button belongs to.
  final Object? scopeKey;
  final FocusNode? focusNode;
  final Color? dimTextColor;
  final Duration sessionLimit;

  /// False for the first half of the visual mode change: the state already
  /// records, while the row still shows the mic before the red Stop swap.
  final bool recordingLook;

  @override
  State<DictationMicButton> createState() => _DictationMicButtonState();
}

class _DictationMicButtonState extends State<DictationMicButton> {
  static final _logger = Logger('DictationMicButton');

  /// The composer range this session writes into, shared with whichever button
  /// `State` replaces this one when the row swaps the meter in or out.
  late DictationInsertion _insertion;
  String? _announcedCode;
  TranscriptionPickerSession? _pickerSession;

  void _closePickerSession() {
    final session = _pickerSession;
    _pickerSession = null;
    session?.close();
  }

  @override
  void initState() {
    super.initState();
    _insertion = DictationInsertion.of(widget.chatController);
    widget.chatController.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant DictationMicButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chatController != widget.chatController) {
      oldWidget.chatController.removeListener(_onControllerChanged);
      widget.chatController.addListener(_onControllerChanged);
      // A range recorded against another editor says nothing about this one.
      _insertion = DictationInsertion.of(widget.chatController);
    }
    if (oldWidget.device?.id != widget.device?.id) {
      _closePickerSession();
    }
    if (oldWidget.scopeKey != widget.scopeKey) {
      _closePickerSession();
      // A different conversation owns the composer now: drop this session. The
      // range stays in the composer's record, so the cancel below still removes
      // this session's text instead of leaving it in the new conversation.
      _forgetAnnouncement();
      final cubit = context.read<DictationCubit>();
      if (cubit.state.isActive) unawaited(cubit.cancel());
    }
  }

  @override
  void dispose() {
    _closePickerSession();
    widget.chatController.removeListener(_onControllerChanged);
    super.dispose();
  }

  /// Forgets this widget's own watch on the last refusal.
  ///
  /// It never touches the composer range: that record belongs to the composer
  /// and is released by the next session's `begin`, not by a rebuild.
  void _forgetAnnouncement() => _announcedCode = null;

  /// Replays a write that was deferred while the IME composition was live.
  void _onControllerChanged() {
    if (_insertion.hasPending && !widget.chatController.value.composing.isValid) {
      _insertion.flushPending(widget.chatController, reduceMotion: _reduceMotion());
      _transferWordFade();
    }
  }

  bool _reduceMotion() =>
      (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
      WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;

  /// Hands the last dictation write’s fade to the composer controller.
  void _transferWordFade() {
    final fade = _insertion.takePendingWordFade();
    if (fade == null) return;
    widget.chatController.noteDictationWordFade(
      start: fade.start,
      end: fade.end,
      bornAt: fade.bornAt,
      reduceMotion: fade.reduceMotion,
    );
  }

  /// One first-use sheet per session-ending refusal, not one per rebuild.
  bool _firstUseSheetShown = false;

  void _syncText(DictationState state) {
    final text = state.visibleText;
    // What this session already wrote into the composer. It lives with the
    // composer (see `DictationInsertion.of`), so it is still here when the row
    // rebuilt the button between the partial and the final.
    final previous = _insertion.ownedText;
    if (text == previous) return;
    if (text.isEmpty) {
      // Cancel/discard is one step: the whole session range leaves the
      // composer, and user edits outside it are untouched.
      _insertion.removeOwned(widget.chatController);
      widget.chatController.clearDictationWordFade();
    } else {
      // `previous` is what this session already wrote: if the range was lost,
      // the new text replaces it instead of being appended to it.
      _insertion.apply(
        widget.chatController,
        text,
        previous: previous,
        reduceMotion: _reduceMotion(),
      );
      _transferWordFade();
    }
  }

  /// Ends the session in the composer: cancelled text is removed, while a
  /// finished one stays as ordinary user text.
  ///
  /// The range itself is deliberately **not** released here. A stop that lands
  /// after the audio ended leaves the client waiting for a final the daemon only
  /// delivers when it drains, and the row has rebuilt this button by then; that
  /// write has to replace the span this session owns instead of taking the
  /// first-write branch beside it. Only the next session's `begin` releases the
  /// range, so finished text is never rewritten by the following session.
  void _settle(DictationState state) {
    if (state.discardText) {
      _insertion.removeOwned(widget.chatController);
      widget.chatController.clearDictationWordFade();
    }
  }

  Future<void> _onPressed(DictationState state) async {
    final device = widget.device;
    if (device == null) return;
    final cubit = context.read<DictationCubit>();
    switch (state.status) {
      case DictationStatus.idle:
        _forgetAnnouncement();
        // The source visible before this press: a refresh below may publish
        // a different one, and a press never starts a cloud source the user
        // had not seen when they pressed.
        final seenAtPress = cubit.state.model.source;
        // One press starts recording when a model is ready; the sheet only
        // appears when there is nothing to record with (or on long press).
        final model = cubit.state.model;
        if (model.models.isEmpty ||
            !model.isReady ||
            // The daemon owns the selection and nothing pushes a change to this
            // Client, so an old answer may name a model it no longer has
            // selected. Re-read it before starting on a stale guess.
            cubit.modelProjectionIsStale) {
          // Re-read the catalog whenever this press could not start: the daemon
          // may have installed a model, gained a `stt.model_path` override, or
          // restarted since the composer last asked.
          await cubit.refreshStatus(device);
          if (!mounted) return;
          final refreshed = cubit.state.model.source;
          if (refreshed != null &&
              refreshed.isCloud &&
              (seenAtPress == null ||
                  !seenAtPress.isCloud ||
                  seenAtPress.providerId != refreshed.providerId)) {
            cubit.refuseUnseenSourceChange();
            return;
          }
        }
        final ready = cubit.state.model.isReady && cubit.state.model.blockedReason == null;
        // `selected` is the daemon's own last answer (`stt_status`, or the model
        // a session reported in `dictation_ready`), never a Client invention.
        _logger.info(
          'dictation press: ready=$ready '
          'selected=${cubit.state.model.selectedModelId} '
          'models=${cubit.state.model.models.length} '
          'reason=${cubit.state.model.blockedReason}',
        );
        if (!ready) {
          await _showPickerFor(device, continueAfterChoice: true);
          return;
        }
        // Pin the insertion to the caret the user had when they pressed.
        _insertion.begin(widget.chatController);
        await cubit.start(device);
      case DictationStatus.listening:
      case DictationStatus.preparing:
        await cubit.stop();
        if (!AppPlatform.isMobile) {
          if (!mounted) return;
          widget.focusNode?.requestFocus();
        }
      case DictationStatus.finalizing:
        break;
    }
  }

  /// Starts recording after a first-use choice was confirmed in the picker.
  /// The confirmation status already carries the daemon's ready verdict; a
  /// choice that is still blocked ends here instead of starting a refused
  /// session.
  Future<void> _startAfterChoice(DeviceConfig device) async {
    if (!mounted) return;
    final cubit = context.read<DictationCubit>();
    if (cubit.state.isActive) return;
    final model = cubit.state.model;
    if (!model.isReady || model.blockedReason != null) return;
    _insertion.begin(widget.chatController);
    await cubit.start(device);
  }

  Future<void> _openSheet(
    DictationState state, {
    bool continueAfterChoice = false,
  }) async {
    final device = widget.device;
    if (device == null) return;
    await _showPickerFor(device, continueAfterChoice: continueAfterChoice);
  }

  /// Opens the picker bound to this button's device and scope. Closing the
  /// button, changing device/scope or losing the device/account closes the
  /// window, and a first-use continuation starts only while ownership holds.
  Future<bool> _showPickerFor(
    DeviceConfig device, {
    required bool continueAfterChoice,
  }) async {
    if (!mounted || widget.device?.id != device.id) return false;
    final cubit = context.read<DictationCubit>();
    final scopeKey = widget.scopeKey;
    _pickerSession?.close();
    final session = TranscriptionPickerSession(
      isStillCurrent: () =>
          mounted &&
          widget.device?.id == device.id &&
          widget.scopeKey == scopeKey,
    );
    _pickerSession = session;
    final chosen = await showTranscriptionPicker(
      context,
      device: device,
      cubit: cubit,
      session: session,
    );
    final stillOwned =
        mounted &&
        session.isCurrent &&
        widget.device?.id == device.id &&
        widget.scopeKey == scopeKey &&
        cubit.modelCache.isLive(device.id);
    if (identical(_pickerSession, session)) _pickerSession = null;
    if (!stillOwned) return false;
    if (continueAfterChoice && chosen) {
      await _startAfterChoice(device);
    }
    return chosen;
  }

  void _announce(DictationState state) {
    final code = state.errorCode;
    if (code == null) return;
    // A second source change before any take must speak again even though
    // the code is unchanged: the latch keys on the destination it named.
    final source = state.model.source;
    final latchKey = code == 'source_changed'
        ? '$code|${source?.source}|${source?.providerId}|${state.model.selectedModelId}'
        : code;
    if (latchKey == _announcedCode) return;
    final l10n = AppLocalizations.of(context)!;
    final message = switch (code) {
      'no_speech' => l10n.dictationNoSpeechDetected,
      'session_limit' => l10n.dictationLimitReached,
      'audio_overflow' => l10n.dictationAudioOverflow,
      'microphone_denied' => l10n.dictationMicrophoneDenied,
      'dictation_busy' => l10n.dictationBusy,
      'native_runtime_preparing' => l10n.dictationRuntimePreparing,
      'native_runtime_missing' => l10n.dictationRuntimeMissing,
      'native_runtime_prepare_failed' => l10n.dictationRuntimePrepareFailed,
      'unsupported_platform' => l10n.dictationUnsupportedPlatform,
      // A hosted device can refuse a session for reasons the local channel
      // never produces; each one gets its own sentence instead of a generic
      // failure notice.
      'relay_unavailable' => l10n.dictationRelayUnavailable,
      'relay_invalid_request' => l10n.dictationRelayInvalidRequest,
      'relay_forbidden' => l10n.dictationRelayForbidden,
      'dictation_disabled' => l10n.dictationDisabled,
      'update_required' => l10n.dictationUpdateRequired,
      'invalid_session_identity' => l10n.dictationFailedGeneric,
      'remote_only_platform' => l10n.dictationUnsupportedPlatform,
      'dictation_unavailable' => l10n.dictationUnavailable,
      // A session refused for a missing model is the first-use state, not a
      // failure: the same sheet the readiness path opens is offered right here.
      'model_not_installed' => l10n.dictationModelNotInstalled,
      'sherpa_runtime_missing' => l10n.dictationSherpaRuntimeMissing,
      // The runtime is on disk but the loader refused it. Naming it is the whole
      // point: the generic sentence told the user to try again, which retries the
      // same refusal.
      'engine_load_failed' => l10n.dictationEngineLoadFailed,
      'storage_full' => l10n.dictationStorageFull,
      // Cloud-source causes (card 801): one sentence per cause; the rest
      // keep the general failure text below.
      'auth_refused' => l10n.dictationSourceAuthRefused,
      'missing_key' => l10n.dictationSourceMissingKey,
      'quota_exceeded' => l10n.dictationSourceQuotaExceeded,
      'offline' => l10n.dictationSourceOffline,
      'timeout' => l10n.dictationSourceTimeout,
      'provider_unavailable' => l10n.dictationSourceUnavailable,
      'source_not_found' => l10n.dictationSourceNotFound,
      'source_changed' => l10n.dictationSourceChanged(
        dictationSourceDisplayName(l10n, state.model),
      ),
      'source_invalid' || 'source_unreadable' => l10n.dictationSourceInvalid,
      'audio_gap' => l10n.dictationFailedGeneric,
      'load_timeout' => l10n.dictationFailedGeneric,
      'prepare_unavailable' => l10n.dictationFailedGeneric,
      // Unknown refusals are still a refusal: one localized generic notice, never
      // the raw daemon code. Lifecycle/preparing/ready states stay inline.
      _ => l10n.dictationFailedGeneric,
    };
    _announcedCode = latchKey;
    _logger.info('dictation announce code=$code');
    // A notice, not a blocking bar: the toast surface is the app-wide feedback
    // owner, so dictation never pushes a SnackBar over the composer.
    ToastUtils.showInfo(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BlocConsumer<DictationCubit, DictationState>(
      listenWhen: (previous, current) =>
          previous.visibleText != current.visibleText ||
          previous.errorCode != current.errorCode ||
          previous.status != current.status ||
          previous.sessionNeedsFirstUseSheet != current.sessionNeedsFirstUseSheet,
      listener: (context, state) {
        // A new session can hit the same condition again (say, two silent
        // attempts in a row), so the announced code only guards one session.
        if (state.status == DictationStatus.preparing || state.status == DictationStatus.listening) {
          _announcedCode = null;
          _firstUseSheetShown = false;
        }
        _announce(state);
        // A session that ended because no model was installed (a model removed
        // mid-session, or a readiness change between status and start) ends in
        // the install sheet instead of a dead end. This is the one consumer of
        // the cubit's first-use flag; the ordinary path opens the sheet before
        // the session ever starts.
        if (state.sessionNeedsFirstUseSheet && !_firstUseSheetShown) {
          _firstUseSheetShown = true;
          unawaited(_openSheet(state, continueAfterChoice: true));
        }
        if (state.status == DictationStatus.idle) {
          // The session is over: cancelled text leaves, finished text stays.
          _settle(state);
        } else {
          // Includes the final the daemon delivers after Stop: the row has
          // already given the meter back, so this write has to replace the span
          // the session owns instead of starting a new one beside it.
          _syncText(state);
        }
        if (!AppPlatform.isMobile) {
          if (state.isRecording) {
            widget.focusNode?.unfocus();
          }
          if (state.status == DictationStatus.idle) {
            if (state.errorCode == null) {
              widget.focusNode?.requestFocus();
            }
          }
        }
      },
      builder: (context, state) {
        final isActive = state.isActive;
        final isBusy = state.status == DictationStatus.finalizing;
        final notReady = !state.model.isReady || state.model.blockedReason != null;
        final heldByPeer = !isActive && state.model.busy;
        if (state.isRecording && widget.recordingLook) {
          // The session control IS the product's stop control: the same widget
          // the conversation composer uses to stop a reply, so the two cannot
          // drift apart. Capture opens at the press, so it is a Stop at once;
          // the recording surface carries the loading mark until the recognizer
          // is ready.
          return StopActionButton(
            buttonKey: const Key('dictation_mic_btn'),
            tooltip: l10n.dictationStopTooltip,
            onPressed: widget.device == null ? null : () => _onPressed(state),
            onLongPress: widget.device == null ? null : () => _openSheet(state),
          );
        }
        final scheme = Theme.of(context).colorScheme;
        final errorLook = isActive && widget.recordingLook;
        final color = errorLook
            ? scheme.error
            : notReady
            ? scheme.onSurfaceVariant
            : scheme.primary;
        final iconColor = errorLook ? color : Color.lerp(color, scheme.onSurface, 0.5)!;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              // 36 pt circle matching the send control (design `mic()`).
              width: 36,
              height: 36,
              child: Tooltip(
                // Two lines on purpose: the actions differ, and one long line
                // reads as a sentence the user has to parse instead of a hint.
                message: isBusy
                    ? l10n.dictationPreparingTooltip
                    : isActive
                    ? l10n.dictationStopTooltip
                    : heldByPeer
                    ? l10n.dictationBusy
                    : notReady
                    ? l10n.dictationNotReadyTooltip
                    : l10n.dictationStartTooltip,
                textAlign: TextAlign.center,
                child: IconButton(
                  key: const Key('dictation_mic_btn'),
                  onPressed: widget.device == null ? null : () => _onPressed(state),
                  onLongPress: widget.device == null ? null : () => _openSheet(state),
                  constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                  style: IconButton.styleFrom(
                    backgroundColor: errorLook
                        ? color.withValues(alpha: 0.12)
                        : color.withValues(alpha: 0.15),
                    shape: const CircleBorder(),
                    padding: EdgeInsets.zero,
                  ),
                  icon: isBusy
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: AppProgressIndicator(strokeWidth: 2, color: color),
                        )
                      : Icon(
                          Symbols.mic,
                          size: 20,
                          color: iconColor,
                        ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
