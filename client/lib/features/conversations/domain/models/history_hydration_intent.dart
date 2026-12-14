/// Why a conversation history hydration request is running.
///
/// The intent is a transport-level distinction, not a presentation one: both
/// values hydrate the same authoritative history command, but they decide what
/// happens to a timeline the store already holds for the same session.
enum HistoryHydrationIntent {
  /// The user opened or switched to a conversation, or a consumer re-hydrates
  /// the timeline after a replay or fork change. The returned page is the new
  /// window, so navigation keeps its replace semantics.
  navigate,

  /// The transport already had this conversation open and the shared resume
  /// and reconnect reconciliation re-anchored it at the durable tail. An
  /// authoritative tail page that provably overlaps the loaded window merges
  /// into it instead of discarding the older pages and their cursor.
  reconcileTail,
}
