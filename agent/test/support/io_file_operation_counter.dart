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
  Future<T> Function() body,
) => IOOverrides.runZoned(
  body,
  createFile: (path) =>
      _CountingFile(path, Zone.root.run(() => File(path)), counts),
  createDirectory: (path) =>
      _CountingDirectory(path, Zone.root.run(() => Directory(path)), counts),
);

class _CountingFile implements File {
  _CountingFile(this.path, this._inner, this._counts);

  @override
  final String path;
  final File _inner;
  final IoOperationCounts _counts;

  @override
  File get absolute => _inner.absolute;

  @override
  Future<bool> exists() {
    _counts.stats++;
    return _inner.exists();
  }

  @override
  bool existsSync() {
    _counts.stats++;
    return _inner.existsSync();
  }

  @override
  Future<FileStat> stat() {
    _counts.stats++;
    return _inner.stat();
  }

  @override
  FileStat statSync() {
    _counts.stats++;
    return _inner.statSync();
  }

  @override
  Future<String> readAsString({Encoding encoding = utf8}) {
    _counts.reads++;
    return _inner.readAsString(encoding: encoding);
  }

  @override
  Future<Uint8List> readAsBytes() {
    _counts.reads++;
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
  _CountingDirectory(this.path, this._inner, this._counts);

  @override
  final String path;
  final Directory _inner;
  final IoOperationCounts _counts;

  @override
  Directory get absolute => _inner.absolute;

  @override
  Directory get parent => _inner.parent;

  @override
  Future<bool> exists() {
    _counts.stats++;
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
    return _inner.list(recursive: recursive, followLinks: followLinks);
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
