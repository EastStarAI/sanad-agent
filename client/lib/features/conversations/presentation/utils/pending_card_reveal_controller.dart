import 'package:flutter/foundation.dart';

/// One request to bring a waiting card into view.
///
/// The Background tasks tab lives in the right panel while the card lives in
/// the conversation, so the intent travels through this small owner instead of
/// through every widget between them. Every [reveal] bumps [revision], so the
/// same card can be requested twice and still scrolls the second time.
class PendingCardRevealController extends ChangeNotifier {
  String? _toolCallId;
  int _revision = 0;

  /// The tool call whose card the last request named, if any.
  String? get toolCallId => _toolCallId;

  /// Monotonic request counter; a listener compares it to skip rebuilds.
  int get revision => _revision;

  void reveal(String toolCallId) {
    if (toolCallId.isEmpty) return;
    _toolCallId = toolCallId;
    _revision++;
    notifyListeners();
  }
}
