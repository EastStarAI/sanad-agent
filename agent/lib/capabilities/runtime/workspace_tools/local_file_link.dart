import 'dart:io';

const String _fileLinkPrefix = 'file://';
final RegExp _localFileLinkHost = RegExp(
  r'^localhost(?=/)',
  caseSensitive: false,
);
final RegExp _percentEscapes = RegExp(r'(?:%[0-9a-fA-F]{2})+');

bool isFileLink(String path) => path.toLowerCase().startsWith(_fileLinkPrefix);

/// Converts a local `file://` link to the plain path it names, or null when
/// the link names another host or no usable path.
///
/// Works on the text as written, never on [Uri]: Uri removes `..` segments
/// before an encoded separator is decoded and so names another file. Escapes
/// are decoded exactly once, and the result carries no authority: it goes
/// through the same resolver and scope check as a path the model typed.
String? localPathFromFileLink(String link, {bool? windows}) {
  final encoded = link
      .substring(_fileLinkPrefix.length)
      .replaceFirst(_localFileLinkHost, '');
  if (!encoded.startsWith('/') || encoded.contains(RegExp('[?#]'))) {
    return null;
  }
  // Every escape in a link must be well-formed; a lone or non-hex `%`
  // survives as literal text only in a plain path, never in a link.
  if (RegExp(r'%(?![0-9a-fA-F]{2})').hasMatch(encoded)) return null;
  final String path;
  try {
    // Only whole escapes are decoded: raw non-ASCII letters and a lone `%`
    // are already literal.
    path = encoded.replaceAllMapped(
      _percentEscapes,
      (match) => Uri.decodeComponent(match[0]!),
    );
  } on FormatException {
    return null;
  }
  if (path.contains('\x00')) return null;
  if (!(windows ?? Platform.isWindows)) return path;
  // `//server/share` is a network host written without an authority.
  if (RegExp(r'^[/\\]{2}').hasMatch(path)) return null;
  return RegExp(r'^/[A-Za-z]:').hasMatch(path) ? path.substring(1) : path;
}

/// The plain local path a tool path argument names: a local `file://` link
/// becomes the path it names, and anything else is returned trimmed. Returns
/// null for a remote or data source and for a `file://` link that names
/// another host, carries a query or fragment, or has a broken percent code.
/// The link itself carries no authority; scope checks run on the result.
String? plainToolPath(String input) {
  final trimmed = input.trim();
  if (isFileLink(trimmed)) return localPathFromFileLink(trimmed);
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('data:')) {
    return null;
  }
  // A raw Windows network-share path is remote, never a local file.
  if (trimmed.startsWith(r'\\') || trimmed.startsWith('//')) return null;
  return trimmed;
}
