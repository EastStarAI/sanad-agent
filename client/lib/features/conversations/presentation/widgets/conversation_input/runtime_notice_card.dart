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
            label: AppLocalizations.of(context)!.changeProvider,
            onPressed: widget.onChangeProvider,
          )
        : null;
    // An unavailable model cannot recover on the same route, so the provider
    // change leads. Retry stays: the Agent owns which actions exist and keeps
    // Retry for every parked failure.
    final providerChangeFirst = widget.notice.reason == 'model_not_found';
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
                child: Text(widget.notice.title, style: titleStyle),
              ),
            ],
          ),
          if ((widget.notice.message ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectableText(
              widget.notice.message!,
              key: const Key('runtime_notice_message'),
              textDirection: TextUtils.getTextDirection(widget.notice.message),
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
          if (_remaining != null) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  AppLocalizations.of(
                    context,
                  )!.runtimeContinuingIn(_formatDuration(_remaining!)),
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
    switch (widget.notice.reason) {
      case 'auth':
        return l10n.runtimeHintAuth;
      case 'billing':
        return l10n.runtimeHintBilling;
      case 'rate_limit':
      case 'upstream_rate_limit':
        return l10n.runtimeHintRateLimit;
      case 'overloaded':
        return l10n.runtimeHintOverloaded;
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
      default:
        return null;
    }
  }

  /// The automatic attempt beside the countdown: only while waiting, and only
  /// when the Agent published both counters.
  String? _attemptLabel(BuildContext context) {
    final attempt = widget.notice.retryAttempt;
    final budget = widget.notice.retryBudget;
    if (!widget.notice.isWaiting ||
        attempt == null ||
        budget == null ||
        attempt < 1 ||
        budget < 1 ||
        attempt > budget) {
      return null;
    }
    return AppLocalizations.of(context)!.runtimeRetryAttempt(attempt, budget);
  }

  static String _formatDuration(Duration duration) {
    final totalSeconds = duration.inSeconds;
    if (totalSeconds <= 0) {
      return '0s';
    }
    final days = totalSeconds ~/ Duration.secondsPerDay;
    final hours = (totalSeconds % Duration.secondsPerDay) ~/ Duration.secondsPerHour;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    if (days > 0) {
      if (hours > 0) {
        return '${days}d ${hours}h';
      }
      return '${days}d';
    }
    if (hours > 0) {
      final remainingMinutes = (totalSeconds % Duration.secondsPerHour) ~/ Duration.secondsPerMinute;
      if (remainingMinutes > 0) {
        return '${hours}h ${remainingMinutes}m';
      }
      return '${hours}h';
    }
    if (minutes <= 0) {
      return '${seconds}s';
    }
    if (seconds == 0) {
      return '${minutes}m';
    }
    return '${minutes}m ${seconds}s';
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
