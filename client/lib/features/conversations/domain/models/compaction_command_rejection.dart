/// A correlated `session.compact_result` rejection that arrived before the
/// compaction claimed a lifecycle tile.
///
/// The transport raises it so presentation can show one localized sentence
/// from the same stage/cause/reason vocabulary as a failed tile; a failed
/// outcome that names a compaction id already has its tile and stays silent.
class CompactionCommandRejection extends StateError {
  final String reason;
  final String? stage;
  final String? cause;

  CompactionCommandRejection({
    required this.reason,
    this.stage,
    this.cause,
  }) : super(reason);
}
