import 'package:equatable/equatable.dart';

import '../../domain/models/conversation_resource_state.dart';
import '../../domain/models/recent_conversation.dart';

/// Projection for the recent-conversation surfaces.
///
/// [items] is the merged, deduplicated, newest-first list of every known
/// conversation. It is seeded from the client cache and enriched by one
/// device-scoped refresh per online device, so a surface can paint immediately
/// and never wait on a spinner to show content it already has.
class RecentConversationsState extends Equatable {
  /// Merged conversations across every known device, newest first.
  final List<RecentConversation> items;

  /// Lifecycle of each device's refresh, keyed by device id.
  final Map<String, ConversationResourceState> deviceStates;

  /// How many rows a list surface shows. The cross-device window and the
  /// sidebar "all conversations" view share it.
  final int limit;

  const RecentConversationsState({
    this.items = const [],
    this.deviceStates = const {},
    this.limit = 20,
  });

  /// Whether any device refresh is still in flight.
  bool get isLoading => deviceStates.values.any((state) => state.isLoading);

  /// Conversations of one device, newest first, capped at [limit].
  List<RecentConversation> itemsForDevice(String deviceId, {int? limit}) {
    final capped = limit ?? this.limit;
    final matches = <RecentConversation>[];
    for (final item in items) {
      if (item.deviceId != deviceId) continue;
      matches.add(item);
      if (matches.length >= capped) break;
    }
    return List<RecentConversation>.unmodifiable(matches);
  }

  /// Cross-device rows, newest first, capped at [limit].
  List<RecentConversation> get windowItems => items.length <= limit
      ? List<RecentConversation>.unmodifiable(items)
      : List<RecentConversation>.unmodifiable(items.take(limit));

  /// Whether a device's last refresh failed while its cached rows stay visible.
  bool deviceFailed(String deviceId) =>
      deviceStates[deviceId] == ConversationResourceState.staleError;

  /// Whether any device answered its last refresh with a failure.
  ///
  /// An empty projection with a failed refresh is not "no conversations": the
  /// surfaces must say that the list could not be loaded instead.
  bool get hasFailedFetch => deviceStates.values.any(
    (deviceState) => deviceState == ConversationResourceState.staleError,
  );

  bool deviceOnline(String deviceId) {
    for (final item in items) {
      if (item.deviceId == deviceId) return item.deviceOnline;
    }
    return true;
  }

  RecentConversationsState copyWith({
    List<RecentConversation>? items,
    Map<String, ConversationResourceState>? deviceStates,
    int? limit,
  }) {
    return RecentConversationsState(
      items: items ?? this.items,
      deviceStates: deviceStates ?? this.deviceStates,
      limit: limit ?? this.limit,
    );
  }

  @override
  List<Object?> get props => [items, deviceStates, limit];
}
