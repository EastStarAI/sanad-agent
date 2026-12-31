/// The fixed sample sentences and the small on-disk cache of cloud samples.
library;

import 'dart:io';
import 'dart:typed_data';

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

/// Cloud samples under `<sanadHome>/models/tts/samples/`: one PCM file per
/// provider template, model, voice and sentence version. The oldest files are
/// removed to stay inside [kReadAloudSampleCacheMaxBytes].
class ReadAloudSampleCache {
  ReadAloudSampleCache({required this.sanadHome});

  final String sanadHome;

  String get root => '$sanadHome/models/tts/samples';

  /// Cache key: provider template, model, voice and sentence version (the
  /// sentence's language and version).
  static String keyFor({
    required String templateId,
    required String model,
    required String voiceId,
    required String language,
  }) =>
      '$templateId|$model|$voiceId|$language-v$kReadAloudSampleSentenceVersion';

  String pathFor(String key) => '$root/${_fileName(key)}.pcm';

  /// The cached PCM of [key], or null when no sample was kept.
  Future<Uint8List?> read(String key) async {
    final file = File(pathFor(key));
    if (!file.existsSync()) return null;
    try {
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      // Touching the file keeps the least recently heard sample alive.
      await file.setLastModified(DateTime.now());
      return bytes;
    } on Object {
      return null;
    }
  }

  Future<void> write(String key, Uint8List pcm) async {
    if (pcm.isEmpty) return;
    final target = File(pathFor(key));
    try {
      await target.parent.create(recursive: true);
      final temp = File('${target.path}.tmp.$pid');
      await temp.writeAsBytes(pcm, flush: true);
      await temp.rename(target.path);
      await _prune();
    } on Object {
      // A cache that cannot be written never fails a sample.
    }
  }

  Future<void> _prune() async {
    final folder = Directory(root);
    if (!folder.existsSync()) return;
    final files = <({File file, DateTime modified, int size})>[];
    await for (final entity in folder.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.pcm')) continue;
      final stat = await entity.stat();
      files.add((file: entity, modified: stat.modified, size: stat.size));
    }
    files.sort((a, b) => a.modified.compareTo(b.modified));
    var total = files.fold<int>(0, (sum, entry) => sum + entry.size);
    for (final entry in files) {
      if (total <= kReadAloudSampleCacheMaxBytes) break;
      try {
        await entry.file.delete();
        total -= entry.size;
      } on Object {
        // A later prune tries again.
      }
    }
  }

  static String _fileName(String key) =>
      key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
}

/// Wraps the cloud engine of one sample: a cached sample is served from disk
/// with no request, and a fresh answer is cached only after it completed.
class CachedReadAloudSampleEngine implements TtsEngine {
  CachedReadAloudSampleEngine({
    required this.inner,
    required this.cache,
    required this.key,
  });

  final TtsEngine inner;
  final ReadAloudSampleCache cache;
  final String key;

  @override
  List<TtsVoice> get voices => inner.voices;

  @override
  Stream<Uint8List> speak(
    String text, {
    required String id,
    TtsVoice voice = TtsVoice.male,
    double speed = 1.0,
  }) async* {
    final cached = await cache.read(key);
    if (cached != null) {
      yield cached;
      return;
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
    await cache.write(key, bytes.takeBytes());
  }

  @override
  Future<void> cancel(String id) => inner.cancel(id);

  @override
  Future<void> close() => inner.close();
}
