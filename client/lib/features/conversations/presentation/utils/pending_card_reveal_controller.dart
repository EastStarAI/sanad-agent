import 'package:flutter/foundation.dart';

/// One request to bring a waiting card into view, named by the session it
/// belongs to and the request id of the card.
@immutable
class PendingCardRevealIntent {
  const PendingCardRevealIntent({
    required this.sessionId,
    required this.requestId,
  });

  final String sessionId;
  final String requestId;
}

/// The reveal owner between the Background tasks tab and the conversation.
///
/// The tab lives in the right panel while the card lives in the conversation,
/// so the intent travels through this small owner instead of through every
/// widget between them. The intent is kept until a destination mounts and
/// consumes it, so a request made while the lazy tail is unmounted still
/// arrives. Every [reveal] bumps [revision], so the same card can be requested
/// twice and still scrolls the second time.
class PendingCardRevealController extends ChangeNotifier {
  PendingCardRevealIntent? _intent;
  int _revision = 0;

  /// The last request not yet consumed by the conversation.
  PendingCardRevealIntent? get intent => _intent;

  /// Monotonic request counter; a listener compares it to skip rebuilds.
  int get revision => _revision;

  void reveal(String sessionId, String requestId) {
    if (sessionId.isEmpty || requestId.isEmpty) return;
    _intent = PendingCardRevealIntent(
      sessionId: sessionId,
      requestId: requestId,
    );
    _revision++;
    notifyListeners();
  }

  /// Marks [intent] delivered so a later conversation does not replay it.
  void consume(PendingCardRevealIntent intent) {
    if (_intent != intent) return;
    _intent = null;
  }
}
