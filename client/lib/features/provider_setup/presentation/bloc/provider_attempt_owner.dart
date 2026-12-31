/// Owns one provider-setup attempt end to end.
///
/// Beginning an attempt mints the only token whose late answers may publish;
/// ending it invalidates every in-flight answer at once. A create answer that
/// arrives for an ended attempt is deleted by the caller and nothing else is
/// touched. A successful commit (Use, or Done on an empty slot) protects the
/// instance from cleanup; a failed delete is recorded, never swallowed. A
/// credential write still in flight for the draft joins its deletion: the
/// delete is sent only after that exact write returns, success or failure.
class ProviderAttemptOwner {
  int _generation = 0;
  bool _active = false;
  String? provisionalId;
  String? committedId;
  String? typedDisplayName;
  Future<Object?>? credentialWrite;
  String? credentialWriteInstanceId;
  final Set<String> failedDeletes = <String>{};

  int get generation => _generation;
  bool get isActive => _active;
  bool get isCommitted => committedId != null;

  int begin() {
    _generation++;
    _active = true;
    provisionalId = null;
    committedId = null;
    typedDisplayName = null;
    credentialWrite = null;
    credentialWriteInstanceId = null;
    failedDeletes.clear();
    return _generation;
  }

  void rememberTypedName(String name) => typedDisplayName = name;

  void trackCredentialWrite(String instanceId, Future<Object?> write) {
    credentialWriteInstanceId = instanceId;
    credentialWrite = write;
  }

  void clearCredentialWrite(String instanceId, Future<Object?> write) {
    if (credentialWriteInstanceId == instanceId && identical(credentialWrite, write)) {
      credentialWrite = null;
      credentialWriteInstanceId = null;
    }
  }

  Future<Object?>? credentialWriteFor(String instanceId) =>
      credentialWriteInstanceId == instanceId ? credentialWrite : null;

  int? capture() => _active ? _generation : null;

  bool isCurrent(int? token) =>
      token != null && _active && token == _generation;

  /// Legacy flows without an attempt token always pass.
  bool isCurrentFor(int? token) => token == null || isCurrent(token);

  void end() {
    _generation++;
    _active = false;
  }

  void registerProvisional(String instanceId) {
    if (_active && committedId == null) provisionalId = instanceId;
  }

  void markCommitted(String instanceId) {
    committedId = instanceId;
    provisionalId = null;
    failedDeletes.remove(instanceId);
  }

  void noteDeleteFailed(String instanceId) => failedDeletes.add(instanceId);

  void noteDeleted(String instanceId) {
    failedDeletes.remove(instanceId);
    if (provisionalId == instanceId) provisionalId = null;
    if (credentialWriteInstanceId == instanceId) {
      credentialWrite = null;
      credentialWriteInstanceId = null;
    }
  }
}
