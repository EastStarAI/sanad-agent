/// The fixed sample sentences and the complete-only cache of cloud samples.
///
/// One press costs at most one paid request; a stop before the provider
/// starts — during the disk lookup or the save — keeps nothing.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'tts_engine.dart';

/// Version of the fixed sample sentences; part of every cache key.
const int kReadAloudSampleSentenceVersion = 1;

/// The one fixed sample sentence per interface language.
const Map<String, String> kReadAloudSampleSentences = {
  'ar': 'أهلاً، هذه عيّنة قصيرة من صوت القراءة.',
  'en': 'Hello, this is a short sample of the reading voice.',
};

/// Bytes the sample cache may hold before the oldest files go.
const int kReadAloudSampleCacheMaxBytes = 2 * 1024 * 1024;

/// The fixed sentence for [language], or null for an unsupported language.
String? readAloudSampleSentence(String language) =>
    kReadAloudSampleSentences[language];

/// Cloud samples under `<sanadHome>/models/tts/samples/`. The file name is
/// the SHA-256 of the key (template, model, voice, language, sentence
/// version): unambiguous for any id characters and bounded in length.
class ReadAloudSampleCache {
  ReadAloudSampleCache({required this.sanadHome});

  final String sanadHome;
  static final _entryName = RegExp(r'^[0-9a-f]{64}\.pcm(?:\.tmp\.\d+)?$');
  late final _recovered = _prune().catchError((Object _) => false);

  String get root => '$sanadHome/models/tts/samples';

  static String keyFor({
    required String templateId,
    required String model,
    required String voiceId,
    required String language,
  }) => jsonEncode([
    templateId,
    model,
    voiceId,
    language,
    kReadAloudSampleSentenceVersion,
  ]);

  String pathFor(String key) => '$root/${sha256.convert(utf8.encode(key))}.pcm';

  /// The kept PCM of [key], or null on a miss. A file that cannot be touched
  /// still hits — only missing, empty or odd-length bytes miss — so a paid
  /// synthesis is never repeated over a timestamp failure.
  Future<Uint8List?> read(String key) async {
    final file = File(pathFor(key));
    try {
      await _recovered;
      if (await file.length() > kReadAloudSampleCacheMaxBytes) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length.isOdd) return null;
      try {
        await file.setLastModified(DateTime.now());
      } on Object {
        // The hit stands; a later prune tries the touch again.
      }
      return bytes;
    } on Object {
      return null;
    }
  }

  /// Keeps [pcm] unless [isCancelled] is true before the staging write or
  /// before its rename; a cancelled save leaves no staging file. A cache
  /// that cannot be written never fails a sample.
  Future<void> write(
    String key,
    Uint8List pcm, {
    bool Function()? isCancelled,
  }) async {
    if (pcm.isEmpty ||
        pcm.length.isOdd ||
        pcm.length > kReadAloudSampleCacheMaxBytes) {
      return;
    }
    if (isCancelled?.call() ?? false) return;
    final target = File(pathFor(key));
    final temp = File('${target.path}.tmp.$pid');
    try {
      await _recovered;
      if (isCancelled?.call() ?? false) return;
      if (!await _prune(reserve: pcm.length)) return;
      await target.parent.create(recursive: true);
      if (isCancelled?.call() ?? false) return;
      await temp.writeAsBytes(pcm, flush: true);
      if (isCancelled?.call() ?? false) return;
      // The Stop check and promotion must run in the same event-loop turn.
      temp.renameSync(target.path);
    } on Object {
      // A cache that cannot be written never fails a sample.
    } finally {
      if (temp.existsSync()) {
        try {
          await temp.delete();
        } on Object {
          // A later prune removes abandoned staging files.
        }
      }
    }
  }

  Future<bool> _prune({int reserve = 0}) async {
    final folder = Directory(root);
    if (!folder.existsSync()) return true;
    final files = <({File file, DateTime modified, int size})>[];
    var total = reserve;
    await for (final entity in folder.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!_entryName.hasMatch(name)) continue;
      final stat = await entity.stat();
      if (name.contains('.tmp.')) {
        try {
          await entity.delete();
        } on Object {
          total += stat.size;
        }
        continue;
      }
      total += stat.size;
      files.add((file: entity, modified: stat.modified, size: stat.size));
    }
    files.sort((a, b) => a.modified.compareTo(b.modified));
    for (final entry in files) {
      if (total <= kReadAloudSampleCacheMaxBytes) break;
      try {
        await entry.file.delete();
        total -= entry.size;
      } on Object {
        // A later prune tries again.
      }
    }
    return total <= kReadAloudSampleCacheMaxBytes;
  }
}

/// Serves a cached sample from disk with no request; caches a fresh answer
/// only after it completed and was not cancelled. [cancel] is checked after
/// the disk lookup, after the answer and before the save's rename.
class CachedReadAloudSampleEngine implements TtsEngine {
  CachedReadAloudSampleEngine({
    required this.inner,
    required this.cache,
    required this.key,
    this.cacheOnly = false,
    this.beforeRequest,
  });

  final TtsEngine inner;
  final ReadAloudSampleCache cache;
  final String key;
  final bool cacheOnly;
  final void Function()? beforeRequest;
  final Set<String> _cancelled = <String>{};

  @override
  List<TtsVoice> get voices => inner.voices;

  @override
  Stream<Uint8List> speak(
    String text, {
    required String id,
    TtsVoice voice = TtsVoice.male,
    double speed = 1.0,
  }) async* {
    try {
      final cached = await cache.read(key);
      if (_cancelled.remove(id)) return;
      beforeRequest?.call();
      if (cached != null) {
        yield cached;
        return;
      }
      if (cacheOnly) {
        throw const TtsException(
          'sample_not_cached',
          'overlapping sample was not kept',
        );
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in inner.speak(
        text,
        id: id,
        voice: voice,
        speed: speed,
      )) {
        bytes.add(chunk);
        yield chunk;
      }
      if (_cancelled.contains(id)) return;
      await cache.write(
        key,
        bytes.takeBytes(),
        isCancelled: () => _cancelled.contains(id),
      );
    } finally {
      _cancelled.remove(id);
    }
  }

  @override
  Future<void> cancel(String id) {
    _cancelled.add(id);
    return inner.cancel(id);
  }

  @override
  Future<void> close() => inner.close();
}
