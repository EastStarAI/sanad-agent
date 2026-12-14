import '../utils/workspace_display_name.dart';

class DeviceWorkspace {
  final String id;
  final String name;
  final String path;
  final String trustState;
  final String availability;

  const DeviceWorkspace({
    required this.id,
    required this.name,
    required this.path,
    this.trustState = 'untrusted',
    this.availability = 'available',
  });

  bool get isAvailable => availability == 'available';

  /// The label this workspace may show to a user.
  ///
  /// Empty when the workspace has no human name and no folder to fall back to;
  /// a surface that gets an empty label omits the workspace segment instead of
  /// printing its identity.
  String get displayName =>
      resolveWorkspaceDisplayName(
        registeredName: name,
        path: path,
        workspaceId: id,
      ) ??
      '';

  factory DeviceWorkspace.fromJson(Map<String, dynamic> json) {
    final path = (json['path'] ?? '').toString();
    final id = (json['id'] ?? '').toString();
    final segments = path.split('/').where((segment) => segment.isNotEmpty).toList();
    final fallbackName = path.trim().isEmpty ? 'Workspace' : (segments.isEmpty ? path : segments.last);
    // An inventory entry whose `name` is really an identity is resolved to its
    // folder, so no consumer of `name` can render an identifier.
    final resolvedName =
        resolveWorkspaceDisplayName(
          name: (json['name'] ?? '').toString(),
          path: path,
          workspaceId: id,
        ) ??
        fallbackName;
    return DeviceWorkspace(
      id: id,
      name: resolvedName,
      path: path,
      trustState: (json['trust_state'] ?? 'untrusted').toString(),
      availability: (json['availability'] ?? (json['is_missing'] == true ? 'missing' : 'available')).toString(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DeviceWorkspace &&
        other.id == id &&
        other.name == name &&
        other.path == path &&
        other.trustState == trustState &&
        other.availability == availability;
  }

  @override
  int get hashCode => Object.hash(id, name, path, trustState, availability);
}
