import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Routes one search hit: anchors the history when the hit carries one, adopts
/// the hit's authoritative session, and moves the route to it.
Future<void> selectConversationSearchHit(
  BuildContext context, {
  required DeviceConfig device,
  required SessionSearchHit hit,
  VoidCallback? onClose,
}) async {
  final messagesCubit = context.read<SessionMessagesCubit>();
  final sessionCubit = context.read<SessionCubit>();
  final cacheRepository = context.read<ConversationCacheRepository>();
  final anchor = hit.anchorEventId;
  if (anchor != null && anchor.isNotEmpty) {
    messagesCubit.requestHistoryAnchor(
      deviceId: device.id,
      sessionId: hit.session.id,
      anchorEventId: anchor,
    );
    cacheRepository.recordSessionViewportAnchor(
      device.id,
      hit.session.id,
      anchor,
    );
  }
  if (sessionCubit.state.selectedSession?.id == hit.session.id &&
      anchor != null &&
      anchor.isNotEmpty) {
    await messagesCubit.loadAnchoredHistory(anchor, forceReopen: true);
  } else {
    await sessionCubit.selectSession(hit.session);
  }
  // The search hit is the authoritative Session for this id, and a
  // route-restored selection can still be an identity placeholder that never
  // learned its workspace. Adopting it here is what gives the header and the
  // composer that session's real workspace and permission mode.
  sessionCubit.adoptSelectedSession(hit.session);
  if (!context.mounted) return;
  context.go(AppRoutes.sessionLocation(device.id, hit.session.id));
  onClose?.call();
}
