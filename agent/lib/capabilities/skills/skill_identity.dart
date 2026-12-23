import 'package:path/path.dart' as p;

/// Canonical identity of a skill name.
///
/// A skill is addressed by name but resolved as a path, so `graphify`,
/// `graphify/`, and `graphify/.` name the same skill. Policy keys and lookups
/// compare this identity so an alias cannot sidestep a switch.
abstract final class SkillIdentity {
  /// The canonical key for [value], or an empty string when it names no skill.
  static String canonical(String value) {
    var name = value.trim().replaceAll('\\', '/');
    name = name.replaceFirst(RegExp(r'^[/$]+'), '');
    if (name.isEmpty) return '';
    name = p.posix.normalize(name);
    while (name.startsWith('./')) {
      name = name.substring(2);
    }
    if (name == '.' || name == '..' || name.startsWith('../')) return '';
    return name.toLowerCase();
  }
}
