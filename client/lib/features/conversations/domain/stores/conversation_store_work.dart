/// Allocation and publication work owned by [DeviceConversationStore].
///
/// These counters describe work actually performed by store publication,
/// queue mutation, pruning, and bounded session retained-history bookkeeping.
/// Production never branches on them.
class ConversationStoreWork {
  int messagePublications = 0;
  int queuedPublications = 0;
  int queuedPublicationEntries = 0;
  int retainedTimelineStores = 0;
  int retainedTimelineEvictions = 0;
  int queuedPruneVisits = 0;
  int queuedRemovalEntries = 0;
  int queuedAllocationEntries = 0;

  Map<String, int> counters() => <String, int>{
    'messagePublications': messagePublications,
    'queuedPublications': queuedPublications,
    'queuedPublicationEntries': queuedPublicationEntries,
    'retainedTimelineStores': retainedTimelineStores,
    'retainedTimelineEvictions': retainedTimelineEvictions,
    'queuedPruneVisits': queuedPruneVisits,
    'queuedRemovalEntries': queuedRemovalEntries,
    'queuedAllocationEntries': queuedAllocationEntries,
  };
}
