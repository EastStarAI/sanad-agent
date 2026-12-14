import '../models/session.dart';

/// Recency order shared by every conversation list in the Client.
///
/// Newest user message first, then the newest update, then the session id as a
/// stable tiebreaker. The sidebar sections and the recent-conversation surfaces
/// must never disagree about which conversation is newer, so this comparison
/// lives here instead of being re-implemented per surface.
int compareSessionsByRecency(Session a, Session b) {
  final am = a.lastMessageAt;
  final bm = b.lastMessageAt;
  if (am != null && bm != null) {
    final cmp = bm.compareTo(am);
    if (cmp != 0) return cmp;
  } else if (am != null) {
    return -1;
  } else if (bm != null) {
    return 1;
  }
  final ucmp = b.updatedAt.compareTo(a.updatedAt);
  if (ucmp != 0) return ucmp;
  return a.id.compareTo(b.id);
}

/// Deduplicates [sessions] by id and orders them newest first.
List<Session> mergeSessionsByRecency(Iterable<Session> sessions) {
  final byId = <String, Session>{};
  for (final session in sessions) {
    byId[session.id] = session;
  }
  final merged = byId.values.toList();
  merged.sort(compareSessionsByRecency);
  return merged;
}
