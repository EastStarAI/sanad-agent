import 'package:logging/logging.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/title_service.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/session_payload_builder.dart';

/// Decides and publishes the model title of a session from its opener.
///
/// The title request starts as soon as the turn has been admitted — not at
/// terminal delivery — so it runs concurrently with the turn and a long,
/// tool-heavy turn cannot delay it. Nothing in the turn awaits this owner: it
/// never delays the turn, terminal delivery, cleanup, or queue drain.
///
/// Three rules keep that concurrency safe:
///
/// * The persisted placeholder plus `pending` is captured before the request and
///   is the only thing the title may replace, so a manual rename, a deletion, or
///   a newer winner wins the compare-and-set and no `session_updated` is emitted
///   for the loser.
/// * At most one request per session is in flight, and at most [maxAttempts]
///   requests are spent on a session that stays `pending` — never per-turn
///   forever.
/// * A provider that already consumed a full-budget timeout is not asked again
///   for the same session route; a changed route is a new question.
class SessionTitleRefresher {
  static final Logger _logger = Logger('SessionTitleRefresher');

  /// Total attempts a session may spend while it stays `pending`.
  static const int maxAttempts = 3;

  final void Function(GatewayResponse) emitResponse;
  final Set<String> _inFlight = {};
  final Map<String, _TitleBudget> _budgets = {};

  SessionTitleRefresher({required this.emitResponse});

  /// Starts the model title for a turn that has just been admitted.
  ///
  /// Accepts the user's opener [opener] — text or attachments — because the
  /// title is produced from that message alone. Returns without a request when
  /// the session is missing, already `final`, out of attempts, or already
  /// awaiting a request; in every one of those cases the persisted placeholder
  /// stays exactly as it is.
  ///
  /// The turn never awaits this call: the executor starts it with `unawaited`,
  /// so title work cannot delay the turn, terminal delivery, cleanup, or queue
  /// drain.
  Future<void> startForAdmittedTurn({
    required String sessionId,
    required String platformId,
    required Message opener,
    String? runId,
  }) async {
    if (!getIt.isRegistered<TitleService>() ||
        !getIt.isRegistered<SessionManager>()) {
      return;
    }
    final session = getIt<SessionManager>().getSessionRecord(sessionId);
    if (session == null || session.titleStatus != SessionTitleStatus.pending) {
      return;
    }
    final budget = _budgets.putIfAbsent(sessionId, _TitleBudget.new);
    if (budget.attempts >= maxAttempts) return;
    if (budget.timedOutProviderInstanceId != null &&
        budget.timedOutProviderInstanceId == session.providerId) {
      return;
    }
    if (!_inFlight.add(sessionId)) return;

    final expectedTitle = session.title;
    await _generate(
      sessionId: sessionId,
      platformId: platformId,
      opener: opener,
      expectedTitle: expectedTitle,
      runId: runId,
    );
  }

  Future<void> _generate({
    required String sessionId,
    required String platformId,
    required Message opener,
    required String? expectedTitle,
    required String? runId,
  }) async {
    try {
      final attempt = await getIt<TitleService>().generateTitle(
        sessionId: sessionId,
        openingMessage: opener,
      );
      final budget = _budgets.putIfAbsent(sessionId, _TitleBudget.new);
      switch (attempt.outcome) {
        case TitleAttemptOutcome.generated:
          // Nothing to charge: the attempt produced the title it was for.
          break;
        case TitleAttemptOutcome.timedOut:
          budget.attempts++;
          budget.timedOutProviderInstanceId = attempt.providerInstanceId;
        case TitleAttemptOutcome.unavailable:
        case TitleAttemptOutcome.emptyOutput:
        case TitleAttemptOutcome.rejectedOutput:
          budget.attempts++;
        case TitleAttemptOutcome.bareGreeting:
        case TitleAttemptOutcome.noInput:
        case TitleAttemptOutcome.noRoute:
          // No provider request was made, so nothing is spent: the title stays
          // eligible for a later real user turn.
          return;
      }

      final title = attempt.title;
      if (title == null) return;

      final sessionManager = getIt<SessionManager>();
      final updated = sessionManager.updateSessionTitleIfCurrent(
        sessionId,
        expectedTitle: expectedTitle,
        title: title,
      );
      if (!updated) {
        _logger.fine('Discarded stale generated title for session $sessionId.');
        _budgets.remove(sessionId);
        return;
      }
      _budgets.remove(sessionId);

      final updatedSession = sessionManager.getSession(sessionId);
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
      _inFlight.remove(sessionId);
    }
  }
}

/// Per-session title attempt accounting. In memory only: it never becomes
/// durable state, and a process restart simply starts with a fresh budget for a
/// session that is still `pending`.
class _TitleBudget {
  int attempts = 0;

  /// The provider that already consumed this session's full timeout budget.
  String? timedOutProviderInstanceId;
}
