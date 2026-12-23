/// One outcome of a workspace file read.
///
/// Every Agent refusal maps to exactly one state, and a state is never a
/// dialog: callers render it and the Client never falls back to a local read.
enum WorkspaceFileReadState {
  content,
  binary,
  outsideWorkspace,
  tooLarge,
  missing,
  unsupported,
  refused,
  failed,
}

/// One bounded page of a workspace file, or the single state that replaced it.
class WorkspaceFileContent {
  const WorkspaceFileContent({
    required this.state,
    this.path = '',
    this.content = '',
    this.size = 0,
    this.modifiedAt,
    this.redacted = false,
    this.truncated = false,
    this.nextOffset,
    this.revision = '',
    this.code,
  });

  /// A peer that never advertised `workspace_file_read_v1`.
  ///
  /// Resolved before sending: an old Agent silently ignores an unknown
  /// command, so waiting for a reply would be a request with no answer.
  const WorkspaceFileContent.unsupported(this.path)
    : state = WorkspaceFileReadState.unsupported,
      content = '',
      size = 0,
      modifiedAt = null,
      redacted = false,
      truncated = false,
      nextOffset = null,
      revision = '',
      code = null;

  const WorkspaceFileContent._failed(String path)
    : this(state: WorkspaceFileReadState.failed, path: path);

  final WorkspaceFileReadState state;

  /// The workspace-relative path the caller asked for.
  final String path;
  final String content;
  final int size;
  final DateTime? modifiedAt;

  /// A project environment file was redacted before paging.
  final bool redacted;

  /// More lines exist after this page; [nextOffset] continues it.
  final bool truncated;
  final int? nextOffset;

  /// Opaque token of the file revision this page came from.
  final String revision;

  /// The Agent's typed code for a [WorkspaceFileReadState.refused] reply.
  final String? code;

  /// Decodes the Agent reply for [path].
  ///
  /// A missing or malformed reply is [WorkspaceFileReadState.failed], never a
  /// local read. A refusal keeps the Agent's code and carries no content or
  /// file metadata.
  factory WorkspaceFileContent.fromReply(
    String path,
    Map<String, dynamic>? reply,
  ) {
    if (reply == null) return WorkspaceFileContent._failed(path);
    final rawPayload = reply['payload'];
    final payload = rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : reply;
    final event = reply['event']?.toString();
    if (event == 'error') {
      final code = payload['code']?.toString();
      return WorkspaceFileContent(
        state: _stateForCode(code),
        path: path,
        code: code,
      );
    }
    if (event != 'workspace_file_content') {
      return WorkspaceFileContent._failed(path);
    }
    final binary = payload['binary'] == true;
    return WorkspaceFileContent(
      state: binary
          ? WorkspaceFileReadState.binary
          : WorkspaceFileReadState.content,
      path: path,
      content: payload['content']?.toString() ?? '',
      size: (payload['size'] as num?)?.toInt() ?? 0,
      modifiedAt: DateTime.tryParse(payload['modified_at']?.toString() ?? ''),
      redacted: payload['redacted'] == true,
      truncated: payload['truncated'] == true,
      nextOffset: (payload['next_offset'] as num?)?.toInt(),
      revision: payload['revision']?.toString() ?? '',
    );
  }

  static WorkspaceFileReadState _stateForCode(String? code) => switch (code) {
    'outside_workspace' => WorkspaceFileReadState.outsideWorkspace,
    'not_found' => WorkspaceFileReadState.missing,
    'too_large' => WorkspaceFileReadState.tooLarge,
    null || '' => WorkspaceFileReadState.failed,
    _ => WorkspaceFileReadState.refused,
  };
}
