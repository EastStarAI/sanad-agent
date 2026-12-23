import 'package:equatable/equatable.dart';

/// One notification the operating system still shows, reduced to identity.
///
/// The platform handle is the only way to remove it later; the identity fields
/// are what the app compares against the asks it already holds. Nothing here is
/// notification copy, so a record can be logged by count alone.
class DeliveredPushAsk extends Equatable {
  const DeliveredPushAsk({
    required this.handle,
    required this.sessionId,
    required this.kind,
    this.eventId = '',
    this.requestId = '',
  });

  /// Reads one native record, or `null` when it carries no usable identity.
  static DeliveredPushAsk? fromMap(Map<Object?, Object?> raw) {
    String read(String key) {
      final value = raw[key];
      if (value is! String) return '';
      return value.trim();
    }

    final handle = read('handle');
    final sessionId = read('session_id');
    final kind = read('kind');
    if (handle.isEmpty || sessionId.isEmpty || kind.isEmpty) return null;
    return DeliveredPushAsk(
      handle: handle,
      sessionId: sessionId,
      kind: kind,
      eventId: read('event_id'),
      requestId: read('request_id'),
    );
  }

  /// Platform identity used for removal: the iOS notification identifier, or
  /// the Android tag and id encoded by the native bridge.
  final String handle;

  final String sessionId;
  final String kind;

  /// The ask's canonical identity, empty when the stored copy carries none.
  final String eventId;

  /// The suspended request identity, empty when the stored copy carries none.
  final String requestId;

  /// The replacement identity shared by every step of one ask.
  String get collapseKey => '$sessionId:$kind';

  /// The Android tray tag one ask is posted under: `session:kind@requestId`.
  ///
  /// The prefix keeps one ask's steps replacing each other; the request id
  /// names the exact ask so a late withdrawal cannot match a newer one. A
  /// missing request id leaves the shared prefix, which a withdrawal must not
  /// cancel because it cannot prove which ask it means.
  static String? tagFor({
    required String sessionId,
    required String kind,
    required String requestId,
  }) {
    final session = sessionId.trim();
    final kindValue = kind.trim();
    if (session.isEmpty || kindValue.isEmpty) return null;
    final ask = requestId.trim();
    return ask.isEmpty ? '$session:$kindValue' : '$session:$kindValue@$ask';
  }

  @override
  List<Object?> get props => [handle, sessionId, kind, eventId, requestId];
}
