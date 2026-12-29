import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';

class RuntimeNoticeCard extends StatefulWidget {
  final RuntimeNotice notice;
  final Color borderColor;
  final Color inputBgColor;
  final Color dimTextColor;
  final VoidCallback? onStop;
  final VoidCallback? onRetry;
  final VoidCallback? onChangeProvider;

  const RuntimeNoticeCard({
    super.key,
    required this.notice,
    required this.borderColor,
    required this.inputBgColor,
    required this.dimTextColor,
    this.onStop,
    this.onRetry,
    this.onChangeProvider,
  });

  @override
  State<RuntimeNoticeCard> createState() => _RuntimeNoticeCardState();
}

class _RuntimeNoticeCardState extends State<RuntimeNoticeCard> {
  Timer? _ticker;
  DateTime _now = DateTime.now();
  DateTime? _retryDeadline;

  @override
  void initState() {
    super.initState();
    _configureTicker();
  }

  @override
  void didUpdateWidget(covariant RuntimeNoticeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.notice.resumeAt != widget.notice.resumeAt ||
        oldWidget.notice.retryAfterMs != widget.notice.retryAfterMs) {
      _configureTicker();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _configureTicker() {
    _ticker?.cancel();
    _retryDeadline = _deriveRetryDeadline();
    if (_hasCountdown) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() {
            _now = DateTime.now();
          });
        }
      });
    }
  }

  bool get _hasCountdown => _remaining != null;

  /// A closed provider usage window names its reset as an absolute local
  /// time, never as a ticking seconds countdown.
  bool get _isUsageWindowReset => widget.notice.isUsageWindowReset;

  Duration? get _remaining {
    if (_isUsageWindowReset) return null;
    final resumeAt = widget.notice.resumeAt;
    if (resumeAt != null) {
      final delta = resumeAt.difference(_now);
      // Hide the countdown once the deadline has passed instead of pinning
      // the notice at "0s" forever.
      return delta.isNegative ? null : delta;
    }
    final retryDeadline = _retryDeadline;
    if (retryDeadline != null) {
      final delta = retryDeadline.difference(_now);
      return delta.isNegative ? null : delta;
    }
    return null;
  }

  /// The localized absolute reset time for a closed provider window.
  String? _usageWindowResetTime(BuildContext context) {
    if (!_isUsageWindowReset) return null;
    final resumeAt = widget.notice.resumeAt;
    if (resumeAt == null) return null;
    final l10n = AppLocalizations.of(context)!;
    final time = _formatAbsoluteTime(context, resumeAt.toLocal(), _now);
    return widget.notice.status == 'blocked'
        ? l10n.runtimeLimitResetsAt(time)
        : l10n.runtimeRetryScheduledAt(time);
  }

  /// Locale time on the same local day, locale medium date and time otherwise.
  static String _formatAbsoluteTime(
    BuildContext context,
    DateTime at,
    DateTime now,
  ) {
    final material = MaterialLocalizations.of(context);
    final time = material.formatTimeOfDay(
      TimeOfDay.fromDateTime(at),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final sameDay =
        at.year == now.year && at.month == now.month && at.day == now.day;
    if (sameDay) return time;
    return '${material.formatMediumDate(at)} $time';
  }

  DateTime? _deriveRetryDeadline() {
    if (widget.notice.resumeAt != null) {
      return null;
    }
    final retryAfterMs = widget.notice.retryAfterMs;
    if (retryAfterMs == null || retryAfterMs <= 0) {
      return null;
    }
    return DateTime.now().add(Duration(milliseconds: retryAfterMs));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isError = widget.notice.isBlocked || widget.notice.isFatal;
    // A non-recovery warning (for example a failed automatic compaction)
    // describes a session that kept running: it is neither an error nor a
    // wait, so it gets the neutral informational icon instead of a clock that
    // would imply an automatic resume.
    final isInformational =
        !isError &&
        widget.notice.status != 'waiting' &&
        widget.notice.status != 'resuming' &&
        widget.notice.status != 'cleared';
    final accent = isError ? colorScheme.error : colorScheme.tertiary;
    final icon = isError
        ? Icons.error_outline
        : isInformational
        ? Icons.info_outline
        : Icons.schedule_outlined;
    final titleStyle = AppTypography.text(context,
      color: colorScheme.onSurface,
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    final bodyStyle = AppTypography.text(context,
      color: widget.dimTextColor,
      fontSize: 12,
      height: 1.4,
    );
    final hint = _reasonHint(context);
    final attemptLabel = _attemptLabel(context);
    // A payload from an older Agent carries only [RuntimeNotice.message], with
    // the Agent's English retry sentence inside it: it is shown as-is and no
    // second sentence is added.
    final body = widget.notice.providerMessage ?? widget.notice.message ?? '';
    final countdown = widget.notice.providerMessage == null ? null : _remaining;
    final gaveUp = _gaveUpText(context);
    final modelUnavailable = widget.notice.reason == 'model_unavailable';
    final stopChip = widget.notice.actions.contains('stop')
        ? _ActionChip(
            actionKey: const Key('runtime_notice_stop'),
            label: AppLocalizations.of(context)!.stop,
            onPressed: widget.onStop,
          )
        : null;
    final retryChip = widget.notice.actions.contains('retry')
        ? _ActionChip(
            actionKey: const Key('runtime_notice_retry'),
            label: AppLocalizations.of(context)!.retry,
            onPressed: widget.onRetry,
          )
        : null;
    final changeProviderChip =
        widget.notice.actions.contains('change_provider') ||
            widget.notice.actions.contains('continue_with_provider')
        ? _ActionChip(
            actionKey: const Key('runtime_notice_change_provider'),
            label: modelUnavailable
                ? AppLocalizations.of(context)!.changeModelOrProvider
                : AppLocalizations.of(context)!.changeProvider,
            onPressed: widget.onChangeProvider,
          )
        : null;
    // Changing the route is the most useful action for a model failure.
    final providerChangeFirst =
        widget.notice.reason == 'model_not_found' || modelUnavailable;
    final actionChips = <Widget>[
      if (providerChangeFirst && changeProviderChip != null) changeProviderChip,
      if (stopChip != null) stopChip,
      if (retryChip != null) retryChip,
      if (!providerChangeFirst && changeProviderChip != null)
        changeProviderChip,
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        // color: widget.inputBgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                icon,
                size: 16,
                color: accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(_title(context), style: titleStyle),
              ),
            ],
          ),
          if (body.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectableText(
              body,
              key: const Key('runtime_notice_message'),
              textDirection: TextUtils.getTextDirection(body),
              style: AppTypography.text(context,
                color: colorScheme.onSurface,
                fontSize: 13,
                height: 1.4,
              ),
            ),
          ],
          if (hint != null) ...[
            const SizedBox(height: 4),
            Text(
              hint,
              key: const Key('runtime_notice_hint'),
              style: bodyStyle,
            ),
          ],
          if (countdown != null) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  AppLocalizations.of(
                    context,
                  )!.runtimeContinuingIn(_duration(context, countdown)),
                  style: bodyStyle,
                ),
                if (attemptLabel != null)
                  Text(
                    attemptLabel,
                    key: const Key('runtime_notice_attempt'),
                    style: bodyStyle,
                  ),
              ],
            ),
          ],
          if (gaveUp != null) ...[
            const SizedBox(height: 6),
            Text(
              gaveUp,
              key: const Key('runtime_notice_gave_up'),
              style: bodyStyle,
            ),
          ],
          if (_usageWindowResetTime(context) != null) ...[
            const SizedBox(height: 6),
            Text(
              _usageWindowResetTime(context)!,
              style: bodyStyle,
            ),
          ],
          if (widget.notice.requestsPerMinuteLimit != null) ...[
            const SizedBox(height: 4),
        Text(
          AppLocalizations.of(
            context,
          )!.runtimeRateLimit(widget.notice.requestsPerMinuteLimit!),
              style: bodyStyle,
            ),
          ],
          if (actionChips.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: actionChips,
            ),
          ],
        ],
      ),
    );
  }

  /// One hint line for a known failure reason. The wire reason decides; an
  /// unknown or unmapped reason shows none.
  String? _reasonHint(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // These two hints promise another automatic attempt; a parked turn has none.
    final parked = widget.notice.isBlocked || widget.notice.isFatal;
    switch (widget.notice.reason) {
      case 'auth':
        return l10n.runtimeHintAuth;
      case 'billing':
        return l10n.runtimeHintBilling;
      case 'rate_limit':
      case 'upstream_rate_limit':
        return parked ? null : l10n.runtimeHintRateLimit;
      case 'overloaded':
        return parked ? null : l10n.runtimeHintOverloaded;
      case 'timeout':
        return l10n.runtimeHintTimeout;
      case 'network_error':
        return l10n.runtimeHintNetwork;
      case 'tls_certificate':
        return l10n.runtimeHintTls;
      case 'context_overflow':
        return l10n.runtimeHintContextOverflow;
      case 'payload_too_large':
        return l10n.runtimeHintPayloadTooLarge;
      case 'invalid_request':
        return l10n.runtimeHintInvalidRequest;
      case 'model_not_found':
      case 'model_unavailable':
        return l10n.runtimeHintModelUnavailable;
      case 'provider_unavailable':
        return l10n.runtimeHintProviderUnavailable;
      case 'content_policy_blocked':
        return l10n.runtimeHintContentPolicy;
      case 'tool_runtime_error':
        return l10n.runtimeHintToolRuntime;
      case 'local_runtime_error':
        return l10n.runtimeHintLocalRuntime;
      case 'storage_full':
        return l10n.runtimeHintStorageFull;
      case 'empty_reply':
        return l10n.runtimeHintEmptyReply;
      default:
        return null;
    }
  }

  /// The card title in the interface language, from the wire reason. An
  /// unmapped or `unknown` reason keeps the Agent's title, and the provider
  /// name is only added for the reasons whose Agent title names it.
  String _title(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final notice = widget.notice;
    final (title, namesProvider) = switch (notice.reason) {
      'auth' => (l10n.runtimeTitleAuth, true),
      'billing' => (l10n.runtimeTitleBilling, true),
      'rate_limit' || 'upstream_rate_limit' => (
        l10n.runtimeTitleRateLimit,
        true,
      ),
      'overloaded' => (l10n.runtimeTitleOverloaded, true),
      'provider_unavailable' => (l10n.runtimeTitleProviderUnavailable, true),
      'model_not_found' => (l10n.runtimeTitleModelNotFound, true),
      'model_unavailable' => (l10n.runtimeTitleModelUnavailable, true),
      'timeout' => (l10n.runtimeTitleTimeout, false),
      'network_error' => (l10n.runtimeTitleNetwork, false),
      'tls_certificate' => (l10n.runtimeTitleTls, false),
      'context_overflow' => (l10n.runtimeTitleContextOverflow, false),
      'payload_too_large' => (l10n.runtimeTitlePayloadTooLarge, false),
      'invalid_request' => (l10n.runtimeTitleInvalidRequest, false),
      'content_policy_blocked' => (l10n.runtimeTitleContentPolicy, false),
      'tool_runtime_error' => (l10n.runtimeTitleToolRuntime, false),
      'local_runtime_error' => (l10n.runtimeTitleLocalRuntime, false),
      'storage_full' => (l10n.runtimeTitleStorageFull, false),
      'empty_reply' => (l10n.runtimeTitleEmptyReply, false),
      _ => (null, false),
    };
    if (title == null) return notice.title;
    final provider = notice.providerDisplayName;
    if (!namesProvider || provider == null) return title;
    return l10n.runtimeTitleWithProvider(provider, title);
  }

  /// The automatic attempt beside the countdown: only while waiting, and only
  /// when the Agent published both counters and a rebuildable body.
  String? _attemptLabel(BuildContext context) {
    final attempt = widget.notice.retryAttempt;
    final budget = widget.notice.retryBudget;
    if (widget.notice.providerMessage == null ||
        !widget.notice.isWaiting ||
        attempt == null ||
        budget == null ||
        attempt < 1 ||
        budget < 1 ||
        attempt > budget) {
      return null;
    }
    final l10n = AppLocalizations.of(context)!;
    return attempt == budget
        ? l10n.runtimeRetryAttemptLast(attempt, budget)
        : l10n.runtimeRetryAttempt(attempt, budget);
  }

  /// The exhausted retry, when the Agent parked the turn after spending its
  /// budget. The counters are what distinguish it from a parked first failure.
  String? _gaveUpText(BuildContext context) {
    final notice = widget.notice;
    final attempt = notice.retryAttempt;
    final budget = notice.retryBudget;
    if (notice.providerMessage == null ||
        !notice.isBlocked ||
        attempt == null ||
        budget == null ||
        budget < 1 ||
        attempt < budget) {
      return null;
    }
    return AppLocalizations.of(context)!.runtimeRetryGaveUp(budget);
  }

  /// The countdown with plural-aware units, so Arabic reads `8 ثوانٍ` rather
  /// than an English `8s`.
  static String _duration(BuildContext context, Duration duration) {
    final l10n = AppLocalizations.of(context)!;
    final totalSeconds = duration.inSeconds;
    if (totalSeconds < Duration.secondsPerMinute) {
      return l10n.runtimeDurationSeconds(totalSeconds);
    }
    final minutes = totalSeconds ~/ Duration.secondsPerMinute;
    final seconds = totalSeconds % Duration.secondsPerMinute;
    if (minutes < Duration.minutesPerHour) {
      return seconds == 0
          ? l10n.runtimeDurationMinutes(minutes)
          : l10n.runtimeDurationMinutesSeconds(minutes, seconds);
    }
    final hours = minutes ~/ Duration.minutesPerHour;
    final remainingMinutes = minutes % Duration.minutesPerHour;
    return remainingMinutes == 0
        ? l10n.runtimeDurationHours(hours)
        : l10n.runtimeDurationHoursMinutes(hours, remainingMinutes);
  }
}

class _ActionChip extends StatelessWidget {
  final Key actionKey;
  final String label;
  final VoidCallback? onPressed;

  const _ActionChip({
    required this.actionKey,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      key: actionKey,
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      child: Text(label),
    );
  }
}
