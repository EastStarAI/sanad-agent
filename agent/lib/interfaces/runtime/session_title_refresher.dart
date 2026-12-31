import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/session_payload_builder.dart';

/// Decides and publishes the model title of a session from its opener.
///
/// The title request starts on the admitted turn's first stream signal — not
/// at terminal delivery — so it runs concurrently with the turn and a long,
/// tool-heavy turn cannot delay it. Nothing in the turn awaits this owner: it
/// never delays the turn, terminal delivery, cleanup, or queue drain.
///
/// Three rules keep that concurrency safe:
///
/// * The persisted placeholder plus `pending` is captured before the request and
///   is the only thing the title may replace, so a manual rename, a deletion, or
///   a newer winner wins the compare-and-set and no `session_updated` is emitted
///   for the loser.
/// * The per-session in-flight guard and at most [maxAttempts] attempts live in
///   the [TitleService.titleAttempts] gate shared with startup recovery, so the
///   two never race one session and never spend more than one budget.
/// * A provider that already consumed a full-budget timeout is not asked again
///   while the session's route resolves to that same provider; a changed route
///   is a new question.
class SessionTitleRefresher {
  static final Logger _logger = Logger('SessionTitleRefresher');

  /// Total attempts a session may spend while it stays `pending`.
  static const int maxAttempts = TitleAttemptGate.maxAttempts;

  /// Upper bound on retained per-session budget entries. An entry exists only
  /// for a session that was actually charged, and is pruned as soon as that
  /// session is final, gone, or solved; at the bound the oldest entry is
  /// evicted to make room.
  static const int maxTrackedSessions = TitleAttemptGate.maxTrackedSessions;

  final void Function(GatewayResponse) emitResponse;

  SessionTitleRefresher({required this.emitResponse});

  TitleAttemptGate get _attempts => getIt<TitleService>().titleAttempts;

  /// Number of sessions currently holding a charged attempt budget.
  @visibleForTesting
  int get trackedBudgetSessions =>
      getIt.isRegistered<TitleService>() ? _attempts.trackedBudgetSessions : 0;

  /// Starts the model title for a turn that has just been admitted.
  ///
  /// Accepts the user's opener [opener] — text or attachments — because the
  /// title is produced from that message alone. Returns without a request when
  /// the session is missing, already `final`, out of attempts, suppressed for
  /// its resolved provider, or already awaiting a request; in every one of
  /// those cases the persisted placeholder stays exactly as it is.
  ///
  /// The turn never awaits this call: the executor starts it with `unawaited`,
  /// so title work cannot delay the turn, terminal delivery, cleanup, or queue
  /// drain. Admission errors are logged with the session id and error type
  /// only — never a title, an opener, or a stack.
  Future<void> startForAdmittedTurn({
    required String sessionId,
    required String platformId,
    required Message opener,
    String? runId,
  }) async {
    try {
      await _admit(sessionId, platformId, opener, runId);
    } catch (error) {
      _logger.warning(
        'Failed to start the intelligent title for session $sessionId: '
        '${error.runtimeType}',
      );
    }
  }

  Future<void> _admit(
    String sessionId,
    String platformId,
    Message opener,
    String? runId,
  ) async {
    if (!getIt.isRegistered<TitleService>() ||
        !getIt.isRegistered<SessionManager>()) {
      return;
    }
    final titleService = getIt<TitleService>();
    final attempts = titleService.titleAttempts;
    final session = getIt<SessionManager>().getSessionRecord(sessionId);
    if (session == null || session.titleStatus != SessionTitleStatus.pending) {
      attempts.prune(sessionId);
      return;
    }
    if (attempts.isExhausted(sessionId)) return;
    // Suppression follows the provider this attempt would actually resolve to,
    // which is not always the session row's provider; it is only resolved when
    // a timeout already recorded one.
    if (attempts.hasTimedOutProvider(sessionId) &&
        attempts.suppressedForProvider(
          sessionId,
          titleService.titleProviderInstanceId(sessionId),
        )) {
      return;
    }
    if (!attempts.enter(sessionId)) return;

    await _generate(
      titleService: titleService,
      attempts: attempts,
      sessionId: sessionId,
      platformId: platformId,
      opener: opener,
      expectedTitle: session.title,
      runId: runId,
    );
  }

  Future<void> _generate({
    required TitleService titleService,
    required TitleAttemptGate attempts,
    required String sessionId,
    required String platformId,
    required Message opener,
    required String? expectedTitle,
    required String? runId,
  }) async {
    try {
      final attempt = await titleService.generateTitle(
        sessionId: sessionId,
        openingMessage: opener,
      );
      recordTitleAttempt(attempts, sessionId, attempt);
      final title = attempt.title;
      if (title == null) return;

      final sessionManager = getIt<SessionManager>();
      final updated = sessionManager.updateSessionTitleIfCurrent(
        sessionId,
        expectedTitle: expectedTitle,
        title: title,
      );
      attempts.prune(sessionId);
      if (!updated) {
        _logger.fine('Discarded stale generated title for session $sessionId.');
        return;
      }

      final updatedSession = sessionManager.getSession(sessionId);
      if (getIt.isRegistered<NotificationDispatcher>()) {
        getIt<NotificationDispatcher>().onSessionTitleUpdated(sessionId);
      }
      emitResponse(
        GatewayResponse(
          sessionId: sessionId,
          platformId: platformId,
          message: Message(role: MessageRole.assistant, content: title),
          isSessionUpdated: true,
          isComplete: true,
          runId: runId,
          sessionPayload: updatedSession != null
              ? buildSessionPayload(
                  session: updatedSession,
                  sessionMetadata: sessionManager.getSessionMetadata(sessionId),
                )
              : null,
        ),
      );
    } catch (error) {
      _logger.warning(
        'Failed to start the intelligent title for session $sessionId: '
        '${error.runtimeType}',
      );
    } finally {
      attempts.leave(sessionId);
    }
  }
}
