import 'dart:convert';

import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/models/llm_usage_snapshot.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';

import 'agent_state_database.dart';
import 'message_history_identity.dart';

/// Reads the boundary's pre-call attribution at claim time.
///
/// The newest ordinary assistant row is the boundary's pre-call only if it
/// carries provider-reported usage. Missing usage, identity, or material proof
/// stays explicit instead of being replaced by an older call, a zero value, or
/// an estimate.
abstract final class CompactionPreCallAttributionReader {
  /// Reads the newest ordinary assistant row of the session at claim time.
  ///
  /// The row is the boundary's pre-call only if it carries provider-reported
  /// usage. Missing usage, identity, or material proof stays explicit instead
  /// of being replaced by an older call, a zero value, or an estimate.
  static CompactionPreCallAttribution read(
    AgentStateTransaction tx, {
    required String sessionId,
    required RouteSignature routeSignature,
  }) {
    final rows = tx.db.select(
      '''
      SELECT id, message_id, request_id, run_id, data
      FROM messages
      WHERE session_id = ? AND history_status = ?
        AND json_extract(data, '\$.role') = ?
      ORDER BY id DESC
      LIMIT 1
      ''',
      [sessionId, MessageHistoryIdentity.active, MessageRole.assistant.name],
    );
    if (rows.isEmpty) {
      return const CompactionPreCallAttribution(
        status: CompactionPreCallStatus.absent,
        applicability: CompactionPreCallApplicability.unknown,
        reason: CompactionPreCallReason.noOrdinaryCall,
      );
    }

    final row = rows.first;
    final metadata = _metadataOf(row['data']);
    final contextUsage = _asMap(metadata?['context_usage']);
    final providerUsage = _asMap(metadata?['usage']);
    final usageSnapshot = providerUsage == null
        ? null
        : LlmUsageSnapshot.fromProviderUsage(providerUsage);
    final int? inputTokens;
    final int? cachedInputTokens;
    if (contextUsage != null) {
      inputTokens = CompactionPreCallAttribution.reportedInputTokens(
        contextUsage['input_tokens'],
      );
      cachedInputTokens =
          CompactionPreCallAttribution.reportedCachedInputTokens(
            contextUsage['cached_tokens'],
          );
    } else {
      inputTokens = CompactionPreCallAttribution.reportedInputTokens(
        usageSnapshot?.inputTokens,
      );
      cachedInputTokens =
          CompactionPreCallAttribution.reportedCachedInputTokens(
            usageSnapshot?.cachedTokens,
          );
    }
    final providerInstanceId =
        _safeText(contextUsage?['provider_instance_id']) ??
        _safeText(metadata?['provider_instance_id']) ??
        _safeText(metadata?['provider']);
    final modelId =
        _safeText(contextUsage?['model_id']) ?? _safeText(metadata?['model']);
    final runId =
        _safeText(contextUsage?['run_id']) ??
        _safeText(metadata?['run_id']) ??
        _safeText(row['run_id']);
    final modelStepId =
        _safeText(contextUsage?['model_step_id']) ??
        _safeText(metadata?['model_step_id']);
    final turnRequestId =
        _safeText(contextUsage?['request_id']) ??
        _safeText(row['request_id']) ??
        runId;
    final observedAt = DateTime.tryParse(
      _safeText(contextUsage?['observed_at']) ?? '',
    )?.toUtc();
    final requestId = turnRequestId != null && modelStepId != null
        ? '$turnRequestId:$modelStepId'
        : null;

    final String applicability;
    final String? reason;
    if (inputTokens == null) {
      applicability = CompactionPreCallApplicability.unknown;
      reason = CompactionPreCallReason.usageMissing;
    } else if (requestId == null ||
        observedAt == null ||
        providerInstanceId == null ||
        modelId == null) {
      applicability = CompactionPreCallApplicability.unknown;
      reason = CompactionPreCallReason.identityIncomplete;
    } else if (providerInstanceId != routeSignature.providerInstanceId ||
        modelId != routeSignature.modelId) {
      applicability = CompactionPreCallApplicability.notApplicable;
      reason = CompactionPreCallReason.routeChanged;
    } else if (_hasCompletedBoundaryAfter(tx, sessionId, observedAt)) {
      applicability = CompactionPreCallApplicability.notApplicable;
      reason = CompactionPreCallReason.materialChanged;
    } else {
      // Without current-material comparison (e.g. prospective prefix
      // remeasurement with active tool schemas), syntactic validity of
      // wire_proof alone cannot establish unchanged prompt/schema/options.
      // Applicability fails closed to unknown with material_unverified.
      applicability = CompactionPreCallApplicability.unknown;
      reason = CompactionPreCallReason.materialUnverified;
    }

    return CompactionPreCallAttribution(
      status: CompactionPreCallStatus.recorded,
      applicability: applicability,
      reason: reason,
      messageId:
          _safeText(row['message_id']) ?? _safeText(metadata?['message_id']),
      requestId: requestId,
      runId: runId,
      modelStepId: modelStepId,
      observedAt: observedAt,
      providerInstanceId: providerInstanceId,
      modelId: modelId,
      inputTokens: inputTokens,
      cachedInputTokens: cachedInputTokens,
    );
  }

  /// True when a completed boundary was activated after [observedAt], which
  /// means the measured pre-call material no longer matches the projection.
  static bool _hasCompletedBoundaryAfter(
    AgentStateTransaction tx,
    String sessionId,
    DateTime observedAt,
  ) {
    final rows = tx.db.select(
      '''
      SELECT 1 FROM session_compaction_operations
      WHERE session_id = ? AND status = ? AND completed_at > ?
        AND superseded_by_turn_id IS NULL
      LIMIT 1
      ''',
      [
        sessionId,
        CompactionStatus.completed.wireValue,
        observedAt.toUtc().toIso8601String(),
      ],
    );
    return rows.isNotEmpty;
  }

  static Map<String, dynamic>? _metadataOf(Object? data) {
    if (data is! String) return null;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map) return null;
      return _asMap(decoded['metadata']);
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic>? _asMap(Object? value) {
    if (value is! Map) return null;
    return Map<String, dynamic>.from(value);
  }

  static String? _safeText(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }
}
