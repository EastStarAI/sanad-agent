import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/message.dart';
import 'message_history_identity.dart';

/// Source disposition that persisted a root user message.
enum RootAcceptanceSource {
  ordinary('ordinary'),
  attachment('attachment'),
  promotedBatch('promoted_batch');

  const RootAcceptanceSource(this.wireName);
  final String wireName;

  static RootAcceptanceSource? tryParse(Object? raw) {
    final value = raw?.toString();
    for (final source in values) {
      if (source.wireName == value) return source;
    }
    return null;
  }
}

/// Immutable acceptance evidence persisted atomically with a root user message.
///
/// It lives in the root row's `root_acceptance` metadata, survives terminal
/// work-item pruning and semantic history rewrites, and is explicitly stripped
/// from fork/replay copies so copied history never proves local acceptance.
class RootAcceptanceEvidence {
  static const String metadataKey = 'root_acceptance';
  static const int currentVersion = 1;
  static const _uuid = Uuid();

  final int version;
  final String sessionId;
  final String messageId;
  final String turnId;
  final String requestId;
  final String payloadDigest;
  final String acceptanceId;
  final RootAcceptanceSource source;
  final String? workItemId;
  final int? attempt;
  final String? batchTurnId;

  const RootAcceptanceEvidence({
    required this.version,
    required this.sessionId,
    required this.messageId,
    required this.turnId,
    required this.requestId,
    required this.payloadDigest,
    required this.acceptanceId,
    required this.source,
    this.workItemId,
    this.attempt,
    this.batchTurnId,
  });

  /// Canonical digest over the semantic root payload.
  static String digestFor({
    required String content,
    required List<String> attachmentIds,
    String? workspaceId,
    String? executionRoot,
  }) {
    final payload = jsonEncode(<String, Object?>{
      'role': 'user',
      'content': content,
      'attachment_ids': attachmentIds,
      'workspace_id': workspaceId ?? '',
      'execution_root': executionRoot ?? '',
    });
    return sha256.convert(utf8.encode(payload)).toString();
  }

  static String digestOfMessage(Message message) => digestFor(
    content: message.content ?? '',
    attachmentIds: message.attachments.map((a) => a.id).toList(growable: false),
    workspaceId: message.metadata?['workspace_id']?.toString(),
    executionRoot: message.metadata?['execution_root']?.toString(),
  );

  static RootAcceptanceEvidence create({
    required Database db,
    required String sessionId,
    required Message message,
    required RootAcceptanceSource source,
    String? workItemIdOverride,
    int? attemptOverride,
    String? batchTurnId,
  }) {
    final identity = MessageHistoryIdentity.read(message);
    final requestId = identity.requestId ?? '';
    String? workItemId = workItemIdOverride;
    int? attempt = attemptOverride;
    if (workItemId == null && requestId.isNotEmpty) {
      final rows = db.select(
        '''
        SELECT work_item_id, attempt FROM session_work_items
        WHERE session_id = ? AND request_id = ?
        ORDER BY sequence DESC LIMIT 1
        ''',
        [sessionId, requestId],
      );
      if (rows.isNotEmpty) {
        workItemId = rows.first['work_item_id']?.toString();
        attempt = (rows.first['attempt'] as num?)?.toInt();
      }
    }
    return RootAcceptanceEvidence(
      version: currentVersion,
      sessionId: sessionId,
      messageId: identity.messageId,
      turnId: identity.turnId,
      requestId: requestId,
      payloadDigest: digestOfMessage(message),
      acceptanceId: _uuid.v4(),
      source: source,
      workItemId: workItemId,
      attempt: attempt,
      batchTurnId: batchTurnId,
    );
  }

  Map<String, dynamic> toMetadata() => <String, dynamic>{
    'version': version,
    'session_id': sessionId,
    'message_id': messageId,
    'turn_id': turnId,
    'request_id': requestId,
    'payload_digest': payloadDigest,
    'acceptance_id': acceptanceId,
    'source': source.wireName,
    if (workItemId != null) 'work_item_id': workItemId,
    if (attempt != null) 'attempt': attempt,
    if (batchTurnId != null) 'batch_turn_id': batchTurnId,
  };

  static RootAcceptanceEvidence? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final version = map['version'];
    final source = RootAcceptanceSource.tryParse(map['source']);
    String? readString(String key) {
      final value = map[key]?.toString();
      return value == null || value.isEmpty ? null : value;
    }

    if (version is! int ||
        version != currentVersion ||
        source == null ||
        readString('session_id') == null ||
        readString('message_id') == null ||
        readString('turn_id') == null ||
        readString('request_id') == null ||
        readString('payload_digest') == null ||
        readString('acceptance_id') == null) {
      return null;
    }
    final attemptRaw = map['attempt'];
    return RootAcceptanceEvidence(
      version: version,
      sessionId: readString('session_id')!,
      messageId: readString('message_id')!,
      turnId: readString('turn_id')!,
      requestId: readString('request_id')!,
      payloadDigest: readString('payload_digest')!,
      acceptanceId: readString('acceptance_id')!,
      source: source,
      workItemId: readString('work_item_id'),
      attempt: attemptRaw is int ? attemptRaw : int.tryParse('$attemptRaw'),
      batchTurnId: readString('batch_turn_id'),
    );
  }

  /// Attaches evidence to [message] metadata (replacing any stale value).
  static Message attach(Message message, RootAcceptanceEvidence evidence) {
    return message.copyWith(
      metadata: {
        ...?message.metadata,
        metadataKey: evidence.toMetadata(),
      },
    );
  }

  /// Returns [message] unchanged when it already carries valid evidence for
  /// this session/request; otherwise creates and attaches fresh evidence.
  static Message ensureAttached(
    Database db,
    String sessionId,
    Message message, {
    required RootAcceptanceSource source,
    String? workItemIdOverride,
    int? attemptOverride,
    String? batchTurnId,
  }) {
    final identity = MessageHistoryIdentity.read(message);
    final existing = rootAcceptanceFrom(message.metadata?[metadataKey]);
    if (existing != null &&
        existing.sessionId == sessionId &&
        existing.requestId == (identity.requestId ?? '') &&
        existing.messageId == identity.messageId &&
        existing.turnId == identity.turnId) {
      return message;
    }
    return attach(
      message,
      create(
        db: db,
        sessionId: sessionId,
        message: message,
        source: source,
        workItemIdOverride: workItemIdOverride,
        attemptOverride: attemptOverride,
        batchTurnId: batchTurnId,
      ),
    );
  }

  static RootAcceptanceEvidence? rootAcceptanceFrom(Object? raw) =>
      tryParse(raw);

  /// Strips evidence from a copied history row (fork/replay copies).
  static Message strip(Message message) {
    if (message.metadata?[metadataKey] == null) return message;
    final metadata = Map<String, dynamic>.from(message.metadata!);
    metadata.remove(metadataKey);
    return message.copyWith(metadata: metadata);
  }
}

enum RootAcceptanceClassificationKind {
  acceptedNew,
  duplicateNoOp,
  conflict,
  expired,
}

class RootAcceptanceClassification {
  final RootAcceptanceClassificationKind kind;
  final String? code;
  final String? messageId;
  final String? turnId;
  final String? requestId;
  final String? existingMessageId;

  const RootAcceptanceClassification({
    required this.kind,
    this.code,
    this.messageId,
    this.turnId,
    this.requestId,
    this.existingMessageId,
  });

  bool get isDuplicateNoOp =>
      kind == RootAcceptanceClassificationKind.duplicateNoOp;
  bool get isConflict => kind == RootAcceptanceClassificationKind.conflict;
  bool get isExpired => kind == RootAcceptanceClassificationKind.expired;
  bool get isAcceptedNew =>
      kind == RootAcceptanceClassificationKind.acceptedNew;
}

/// Session-bounded, targeted acceptance evidence lookup and classification.
class RootAcceptanceStore {
  static const String _nonTerminalStates =
      "('queued', 'running', 'waiting', 'blocked', 'resuming')";

  const RootAcceptanceStore();

  /// Selects active root candidates using the identity column before any
  /// payload decode, with a guarded legacy JSON fallback for rows whose
  /// `input_kind` column was never populated. Malformed legacy rows remain
  /// candidates so callers can fail closed instead of skipping corruption.
  static List<Row> _selectActiveRootCandidates({
    required Database db,
    required String sessionId,
    String? requestId,
    String? messageId,
  }) {
    final identityColumn = messageId != null ? 'message_id' : 'request_id';
    final identityValue = messageId ?? requestId;
    assert(identityValue != null && identityValue.isNotEmpty);
    return db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ? AND $identityColumn = ?
        AND COALESCE(history_status, ?) = ?
        AND (
          input_kind = ?
          OR (
            input_kind IS NULL
            AND (
              NOT json_valid(data)
              OR CASE WHEN json_valid(data)
                THEN json_type(data) END != 'object'
              OR COALESCE(
                   CASE WHEN json_valid(data)
                     THEN json_extract(data, '\$.role') END,
                   ''
                 ) IN ('user', '')
            )
            AND COALESCE(
                 CASE WHEN json_valid(data)
                   THEN json_extract(data, '\$.metadata.input_kind') END,
                 ''
               ) != ?
            AND COALESCE(
                 CASE WHEN json_valid(data)
                   THEN json_extract(data, '\$.metadata.steer') END,
                 0
               ) != 1
          )
        )
      ORDER BY id DESC
      ''',
      [
        sessionId,
        identityValue,
        MessageHistoryIdentity.active,
        MessageHistoryIdentity.active,
        MessageHistoryIdentity.rootTurn,
        MessageHistoryIdentity.steer,
      ],
    );
  }

  static ({List<Message> roots, bool corrupt}) _decodeRootCandidates(
    Iterable<Row> rows,
  ) {
    final roots = <Message>[];
    for (final row in rows) {
      try {
        final message = MessageHistoryIdentity.fromRow(row);
        if (!MessageHistoryIdentity.isRootUser(message)) {
          if (row['input_kind']?.toString() ==
              MessageHistoryIdentity.rootTurn) {
            return (roots: const <Message>[], corrupt: true);
          }
          continue;
        }
        roots.add(message);
      } catch (_) {
        return (roots: const <Message>[], corrupt: true);
      }
    }
    return (roots: roots, corrupt: false);
  }

  /// Classifies a raw send against durable acceptance evidence before any
  /// repair or new work is attempted.
  ///
  /// [incomingDigest] is the canonical digest of the new request payload.
  RootAcceptanceClassification classify({
    required Database db,
    required String sessionId,
    required String requestId,
    required String incomingDigest,
  }) {
    final rows = _selectActiveRootCandidates(
      db: db,
      sessionId: sessionId,
      requestId: requestId,
    );
    final decoded = _decodeRootCandidates(rows);
    if (decoded.corrupt) {
      final first = rows.isEmpty ? null : rows.first;
      return RootAcceptanceClassification(
        kind: RootAcceptanceClassificationKind.expired,
        code: 'acceptance_evidence_expired',
        requestId: requestId,
        messageId: first?['message_id']?.toString(),
        turnId: first?['turn_id']?.toString(),
      );
    }
    final rootMessages = decoded.roots;
    if (rootMessages.isEmpty) {
      return RootAcceptanceClassification(
        kind: RootAcceptanceClassificationKind.acceptedNew,
        requestId: requestId,
      );
    }
    final message = rootMessages.first;
    final identity = MessageHistoryIdentity.read(message);
    final rawEvidence = message.metadata?[RootAcceptanceEvidence.metadataKey];
    final hasEvidenceKey = message.metadata?.containsKey(
          RootAcceptanceEvidence.metadataKey,
        ) ==
        true;
    final hasActiveWork = hasActiveNonTerminalWorkItem(
      db: db,
      sessionId: sessionId,
      requestId: requestId,
    );
    if (rootMessages.length > 1) {
      // Ambiguous duplicate roots fail closed.
      return RootAcceptanceClassification(
        kind: RootAcceptanceClassificationKind.expired,
        code: 'acceptance_evidence_expired',
        requestId: requestId,
        messageId: identity.messageId,
        turnId: identity.turnId,
      );
    }
    if (hasEvidenceKey) {
      final evidence = RootAcceptanceEvidence.tryParse(rawEvidence);
      if (evidence == null ||
          evidence.sessionId != sessionId ||
          evidence.requestId != requestId ||
          evidence.messageId != identity.messageId ||
          evidence.turnId != identity.turnId) {
        return RootAcceptanceClassification(
          kind: RootAcceptanceClassificationKind.expired,
          code: 'acceptance_evidence_expired',
          requestId: requestId,
          messageId: identity.messageId,
          turnId: identity.turnId,
        );
      }
      if (evidence.payloadDigest == incomingDigest) {
        return RootAcceptanceClassification(
          kind: RootAcceptanceClassificationKind.duplicateNoOp,
          code: 'duplicate_request',
          requestId: requestId,
          messageId: identity.messageId,
          turnId: identity.turnId,
          existingMessageId: identity.messageId,
        );
      }
      return RootAcceptanceClassification(
        kind: RootAcceptanceClassificationKind.conflict,
        code: 'request_id_conflict',
        requestId: requestId,
        messageId: identity.messageId,
        turnId: identity.turnId,
        existingMessageId: identity.messageId,
      );
    }
    // Legacy root row without evidence is supported only while an owning
    // non-terminal work item tied to that request remains.
    if (!hasActiveWork) {
      return RootAcceptanceClassification(
        kind: RootAcceptanceClassificationKind.expired,
        code: 'acceptance_evidence_expired',
        requestId: requestId,
        messageId: identity.messageId,
        turnId: identity.turnId,
      );
    }
    final legacyDigest = RootAcceptanceEvidence.digestOfMessage(message);
    if (legacyDigest == incomingDigest) {
      return RootAcceptanceClassification(
        kind: RootAcceptanceClassificationKind.duplicateNoOp,
        code: 'duplicate_request',
        requestId: requestId,
        messageId: identity.messageId,
        turnId: identity.turnId,
        existingMessageId: identity.messageId,
      );
    }
    return RootAcceptanceClassification(
      kind: RootAcceptanceClassificationKind.conflict,
      code: 'request_id_conflict',
      requestId: requestId,
      messageId: identity.messageId,
      turnId: identity.turnId,
      existingMessageId: identity.messageId,
    );
  }

  static bool hasActiveNonTerminalWorkItem({
    required Database db,
    required String sessionId,
    required String? requestId,
  }) {
    final normalized = requestId?.trim();
    if (normalized == null || normalized.isEmpty) return false;
    final rows = db.select(
      '''
      SELECT 1 FROM session_work_items
      WHERE session_id = ? AND request_id = ?
        AND state IN $_nonTerminalStates
      LIMIT 1
      ''',
      [sessionId, normalized],
    );
    return rows.isNotEmpty;
  }

  /// Verifies that the active accepted root evidence matches [workItem] and
  /// its original attempt binding. Returns `false` when evidence is missing,
  /// corrupt, mismatched or ambiguous (except legacy rows without evidence
  /// owned by this active non-terminal work item).
  static bool verifyForRecovery({
    required Database db,
    required String sessionId,
    required String messageId,
  }) {
    final rows = _selectActiveRootCandidates(
      db: db,
      sessionId: sessionId,
      messageId: messageId,
    );
    final decoded = _decodeRootCandidates(rows);
    return !decoded.corrupt && decoded.roots.length == 1;
  }

  /// Validates [workItem] using message/turn identity carried in its payload
  /// or event metadata when present, and its exact attempt binding.
  static bool verifyForWorkItemPayload({
    required Database db,
    required String sessionId,
    required String workItemId,
    required String? requestId,
    required int attempt,
    required Map<String, dynamic> payload,
  }) {
    final metadata = payload['eventMetadata'];
    final messageId = payload['message_id']?.toString() ??
        (metadata is Map ? metadata['message_id']?.toString() : null);
    final turnId = payload['turn_id']?.toString() ??
        (metadata is Map ? metadata['turn_id']?.toString() : null);
    return verifyForWorkItem(
      db: db,
      sessionId: sessionId,
      workItemId: workItemId,
      requestId: requestId,
      messageId: messageId,
      turnId: turnId,
      attempt: attempt,
    );
  }

  /// Validates the accepted-root evidence against the claimed work item and
  /// its original attempt binding. Missing/corrupt evidence or a mismatched
  /// binding fails closed; legacy rows without evidence are supported only
  /// while an active non-terminal work item tied to that request remains.
  static bool verifyForWorkItem({
    required Database db,
    required String sessionId,
    required String workItemId,
    required String? requestId,
    required String? messageId,
    required String? turnId,
    required int attempt,
  }) {
    final active = db.select(
      '''
      SELECT * FROM session_work_items
      WHERE work_item_id = ? AND session_id = ?
        AND state IN ('running', 'resuming', 'waiting', 'blocked')
      LIMIT 1
      ''',
      [workItemId, sessionId],
    );
    if (active.isEmpty) return false;
    final work = active.first;
    final workRequestId =
        requestId ?? work['request_id']?.toString();
    final normalizedRequest = workRequestId?.trim();
    if (normalizedRequest == null || normalizedRequest.isEmpty) return false;

    final rows = _selectActiveRootCandidates(
      db: db,
      sessionId: sessionId,
      messageId: messageId != null && messageId.isNotEmpty ? messageId : null,
      requestId: normalizedRequest,
    );
    final decoded = _decodeRootCandidates(rows);
    if (decoded.corrupt || decoded.roots.length != 1) return false;
    final message = decoded.roots.first;
    final identity = MessageHistoryIdentity.read(message);
    if (identity.requestId != normalizedRequest) return false;
    if (turnId != null &&
        turnId.isNotEmpty &&
        identity.turnId.isNotEmpty &&
        identity.turnId != turnId) {
      return false;
    }
    final metadata = message.metadata;
    final hasEvidenceKey =
        metadata?.containsKey(RootAcceptanceEvidence.metadataKey) == true;
    if (!hasEvidenceKey) {
      // Legacy row: supported while tied to the active non-terminal work item.
      return work['state'] != 'cancelled' && work['state'] != 'completed';
    }
    final evidence = RootAcceptanceEvidence.tryParse(
      metadata?[RootAcceptanceEvidence.metadataKey],
    );
    if (evidence == null ||
        evidence.sessionId != sessionId ||
        evidence.requestId != normalizedRequest ||
        evidence.messageId != identity.messageId ||
        (identity.turnId.isNotEmpty && evidence.turnId != identity.turnId)) {
      return false;
    }
    if (evidence.workItemId != workItemId) return false;
    if (evidence.attempt != null && evidence.attempt != attempt) return false;
    final batchTurnId = evidence.batchTurnId;
    if (evidence.source == RootAcceptanceSource.promotedBatch &&
        batchTurnId != null &&
        batchTurnId != identity.turnId &&
        batchTurnId != turnId) {
      return false;
    }
    return true;
  }
}
