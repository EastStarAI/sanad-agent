import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Counts the `dart:io` file operations production discovery performs.
class IoOperationCounts {
  int stats = 0;
  int reads = 0;
  int lists = 0;
  final List<String> listedPaths = <String>[];

  void reset() {
    stats = 0;
    reads = 0;
    lists = 0;
    listedPaths.clear();
  }
}

/// Runs [body] with every `File` / `Directory` the code constructs wrapped to
/// count stat, read, and list operations without touching the filesystem.
Future<T> countIoOperations<T>(
  IoOperationCounts counts,
  Future<T> Function() body, {
  Duration operationDelay = Duration.zero,
}) => IOOverrides.runZoned(
  body,
  createFile: (path) => _CountingFile(
    path,
    Zone.root.run(() => File(path)),
    counts,
    operationDelay,
  ),
  createDirectory: (path) => _CountingDirectory(
    path,
    Zone.root.run(() => Directory(path)),
    counts,
    operationDelay,
  ),
);

class _CountingFile implements File {
  _CountingFile(this.path, this._inner, this._counts, this._delay);

  @override
  final String path;
  final File _inner;
  final IoOperationCounts _counts;
  final Duration _delay;

  Future<void> _pause() =>
      _delay > Duration.zero ? Future<void>.delayed(_delay) : Future<void>.value();

  @override
  File get absolute => _inner.absolute;

  @override
  Future<bool> exists() async {
    _counts.stats++;
    await _pause();
    return _inner.exists();
  }

  @override
  bool existsSync() {
    _counts.stats++;
    return _inner.existsSync();
  }

  @override
  Future<FileStat> stat() async {
    _counts.stats++;
    await _pause();
    return _inner.stat();
  }

  @override
  FileStat statSync() {
    _counts.stats++;
    return _inner.statSync();
  }

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async {
    _counts.reads++;
    await _pause();
    return _inner.readAsString(encoding: encoding);
  }

  @override
  Future<Uint8List> readAsBytes() async {
    _counts.reads++;
    await _pause();
    return _inner.readAsBytes();
  }

  @override
  Future<String> resolveSymbolicLinks() => _inner.resolveSymbolicLinks();

  @override
  String resolveSymbolicLinksSync() => _inner.resolveSymbolicLinksSync();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('counting File: $invocation');
}

class _CountingDirectory implements Directory {
  _CountingDirectory(this.path, this._inner, this._counts, this._delay);

  @override
  final String path;
  final Directory _inner;
  final IoOperationCounts _counts;
  final Duration _delay;

  Future<void> _pause() =>
      _delay > Duration.zero ? Future<void>.delayed(_delay) : Future<void>.value();

  @override
  Directory get absolute => _inner.absolute;

  @override
  Directory get parent => _inner.parent;

  @override
  Future<bool> exists() async {
    _counts.stats++;
    await _pause();
    return _inner.exists();
  }

  @override
  bool existsSync() {
    _counts.stats++;
    return _inner.existsSync();
  }

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    _counts.lists++;
    _counts.listedPaths.add(path);
    if (_delay <= Duration.zero) {
      return _inner.list(recursive: recursive, followLinks: followLinks);
    }
    return Future<void>.delayed(_delay).asStream().asyncExpand(
      (_) => _inner.list(recursive: recursive, followLinks: followLinks),
    );
  }

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) {
    _counts.lists++;
    _counts.listedPaths.add(path);
    return _inner.listSync(recursive: recursive, followLinks: followLinks);
  }

  @override
  Future<String> resolveSymbolicLinks() => _inner.resolveSymbolicLinks();

  @override
  String resolveSymbolicLinksSync() => _inner.resolveSymbolicLinksSync();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('counting Directory: $invocation');
}
