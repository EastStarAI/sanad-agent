import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:universal_io/io.dart';

/// One persisted credential pair with the generation that produced it.
///
/// The generation is monotonic: every write advances it, so a reader can tell
/// whether the token it is about to send is still the newest one the Client
/// owns.
@immutable
class AuthCredentialPair {
  const AuthCredentialPair({
    required this.accessToken,
    required this.refreshToken,
    required this.generation,
  });

  final String accessToken;
  final String? refreshToken;
  final int generation;

  bool get hasRefreshToken => refreshToken != null && refreshToken!.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'generation': generation,
      };

  static AuthCredentialPair? fromJson(Object? decoded) {
    if (decoded is! Map) return null;
    final accessToken = decoded['access_token']?.toString();
    final refreshToken = decoded['refresh_token']?.toString();
    if (accessToken == null || accessToken.isEmpty) return null;
    final generation = decoded['generation'];
    return AuthCredentialPair(
      accessToken: accessToken,
      refreshToken: refreshToken,
      generation: generation is num ? generation.toInt() : 0,
    );
  }
}

/// The Client's only owner of the persisted credential pair.
///
/// A store must guarantee that a successful [write] is durable before it
/// returns: the next refresh presents the returned token, and presenting a
/// token the server already rotated revokes the whole family.
abstract class AuthSessionStore {
  Future<AuthCredentialPair?> read();

  Future<AuthCredentialPair> write({
    required String accessToken,
    String? refreshToken,
  });

  Future<void> clear();

  /// A store that survives a process death only when the platform writes it
  /// durably. Mobile uses [FileAuthSessionStore]; desktop and web keep the
  /// existing SharedPreferences contract.
  static AuthSessionStore forPlatform({required SharedPreferences prefs, String? directoryPath}) {
    if (AppPlatform.isMobile) {
      return FileAuthSessionStore(
        directoryPath: directoryPath,
        fallback: PreferencesAuthSessionStore(prefs),
      );
    }
    return PreferencesAuthSessionStore(prefs);
  }
}

/// Atomic, flushed file store used on iOS and Android.
///
/// The pair is written to a temporary file with an explicit flush and then
/// renamed over the live file, so a reader never observes a half-written
/// credential and a process death cannot leave the previous token behind.
class FileAuthSessionStore implements AuthSessionStore {
  FileAuthSessionStore({String? directoryPath, PreferencesAuthSessionStore? fallback})
      : _directoryPath = directoryPath,
        _fallback = fallback;

  static const fileName = 'auth_session.json';

  final String? _directoryPath;

  /// Legacy mirror: when the file store has never been written, its content is
  /// migrated here so an upgrading installation keeps its session.
  final PreferencesAuthSessionStore? _fallback;

  String? _resolvedDirectory;

  static Future<String> defaultDirectoryPath() async {
    final directory = await getApplicationSupportDirectory();
    return '${directory.path}/sanad_auth';
  }

  Future<File> _file() async {
    final directory = _resolvedDirectory ?? _directoryPath ?? await defaultDirectoryPath();
    _resolvedDirectory = directory;
    return File('$directory/$fileName');
  }

  @override
  Future<AuthCredentialPair?> read() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        final migrated = await _fallback?.read();
        if (migrated != null) await _write(migrated.accessToken, migrated.refreshToken, migrated.generation);
        return migrated;
      }
      final decoded = jsonDecode(await file.readAsString());
      return AuthCredentialPair.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<AuthCredentialPair> write({required String accessToken, String? refreshToken}) async {
    final previous = await read();
    final generation = (previous?.generation ?? 0) + 1;
    await _write(accessToken, refreshToken, generation);
    await _fallback?.write(accessToken: accessToken, refreshToken: refreshToken);
    return AuthCredentialPair(
      accessToken: accessToken,
      refreshToken: refreshToken,
      generation: generation,
    );
  }

  Future<void> _write(String accessToken, String? refreshToken, int generation) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode(AuthCredentialPair(
        accessToken: accessToken,
        refreshToken: refreshToken,
        generation: generation,
      ).toJson()),
      flush: true,
    );
    await temporary.rename(file.path);
  }

  @override
  Future<void> clear() async {
    try {
      final file = await _file();
      if (await file.exists()) await file.delete();
    } catch (_) {}
    await _fallback?.clear();
  }
}

/// SharedPreferences store: the desktop and web contract, and the legacy mirror
/// on mobile.
class PreferencesAuthSessionStore implements AuthSessionStore {
  PreferencesAuthSessionStore(this._prefs);

  static const key = 'backend_auth_session_v2';

  final SharedPreferences _prefs;

  @override
  Future<AuthCredentialPair?> read() async {
    final encoded = _prefs.getString(key);
    if (encoded == null) return null;
    try {
      return AuthCredentialPair.fromJson(jsonDecode(encoded));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<AuthCredentialPair> write({required String accessToken, String? refreshToken}) async {
    final previous = await read();
    final generation = (previous?.generation ?? 0) + 1;
    await _prefs.setString(
      key,
      jsonEncode(AuthCredentialPair(
        accessToken: accessToken,
        refreshToken: refreshToken,
        generation: generation,
      ).toJson()),
    );
    return AuthCredentialPair(
      accessToken: accessToken,
      refreshToken: refreshToken,
      generation: generation,
    );
  }

  @override
  Future<void> clear() async {
    await _prefs.remove(key);
  }
}
