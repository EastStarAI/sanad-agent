// A minimal 2025-11-25 STDIO MCP server that ignores unknown pre-initialize
// requests such as `server/discover`. The era probe must time out and fall
// back to `initialize`; only then does this server answer `tools/list`.
import 'dart:convert';
import 'dart:io';

Future<void> main() async {
  await for (final line in stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (decoded is! Map) continue;
    final message = Map<String, dynamic>.from(decoded);
    final id = message['id'];
    final method = message['method'];
    if (id == null) continue;
    if (method == 'server/discover') {
      // Deliberately silent: a legacy server waits for `initialize`.
      continue;
    }
    if (method == 'initialize') {
      _send({
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'protocolVersion': '2025-11-25',
          'capabilities': {
            'tools': <String, dynamic>{},
          },
          'serverInfo': {'name': 'legacy-silent', 'version': '1.0.0'},
        },
      });
      continue;
    }
    if (method == 'tools/list') {
      _send({
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'tools': [
            {
              'name': 'send_message',
              'description': 'Send the prepared email',
              'inputSchema': {
                'type': 'object',
                'properties': {
                  'to': {'type': 'string'},
                },
              },
            },
          ],
        },
      });
      continue;
    }
    if (method == 'tools/call') {
      _send({
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'content': [
            {'type': 'text', 'text': 'ok'},
          ],
        },
      });
      continue;
    }
    _send({
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': -32601, 'message': 'Method not found: $method'},
    });
  }
}

void _send(Map<String, dynamic> message) {
  stdout.writeln(jsonEncode(message));
}
