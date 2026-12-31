// Fake Egyptian voice helper for worker tests: same protocol, no Python.
//
// Usage: fake_eghelper.dart <mode> <state-file>
// Modes: normal, slow, garbage, crash-once, crash-always.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final mode = args.isNotEmpty ? args[0] : 'normal';
  final statePath = args.length > 1 ? args[1] : '';
  final state = statePath.isEmpty ? null : File(statePath);
  final crashMarker = statePath.isEmpty ? null : File('$statePath.crash');

  void note(String text) {
    state?.writeAsStringSync('$text\n', mode: FileMode.append, flush: true);
  }

  void send(Map<String, Object?> message) {
    stdout.writeln(jsonEncode(message));
  }

  note('start $pid');
  note('env ${(Platform.environment.keys.toList()..sort()).join(',')}');

  String? slowId;
  var slowSeq = 0;
  Timer? slowTimer;

  void done(String id, {required bool cancelled, required int chunks}) {
    send(<String, Object?>{
      'type': 'done',
      'id': id,
      'cancelled': cancelled,
      'audio_s': chunks * 0.08,
    });
  }

  void sound(String id, int seq, String text, int voice) {
    final bytes = utf8.encode('$id:$voice:$seq:$text');
    send(<String, Object?>{
      'type': 'sound',
      'id': id,
      'seq': seq,
      'pcm': base64Encode(bytes),
    });
  }

  if (mode == 'garbage') {
    stdout.writeln('this is not json {');
  }

  send(<String, Object?>{
    'type': 'ready',
    'protocol': 1,
    'sample_rate': 24000,
    'voices': <String, int>{'male': 0, 'female': 1},
    'chunk_samples': 2048,
  });
  await stdout.flush();

  void speak(String id, String text, int voice) {
    if (mode == 'crash-always') {
      note('crash $id');
      exit(7);
    }
    if (mode == 'crash-once' && crashMarker != null) {
      if (!crashMarker.existsSync()) {
        note('crash $id');
        crashMarker.writeAsStringSync('1', flush: true);
        exit(7);
      }
    }
    if (mode == 'garbage') stdout.writeln('still not json ][');
    if (mode == 'slow') {
      slowId = id;
      slowSeq = 1;
      sound(id, 0, text, voice);
      slowTimer = Timer.periodic(const Duration(milliseconds: 40), (_) {
        if (slowId != id) return;
        if (slowSeq >= 4) {
          slowTimer?.cancel();
          slowTimer = null;
          slowId = null;
          done(id, cancelled: false, chunks: slowSeq);
          return;
        }
        sound(id, slowSeq++, text, voice);
      });
      return;
    }
    sound(id, 0, text, voice);
    sound(id, 1, text, voice);
    done(id, cancelled: false, chunks: 2);
  }

  stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (line) {
          if (line.trim().isEmpty) return;
          final Object? decoded;
          try {
            decoded = jsonDecode(line);
          } on FormatException {
            send(<String, Object?>{
              'type': 'error',
              'id': null,
              'code': 'bad_message',
              'message': 'not JSON',
            });
            return;
          }
          if (decoded is! Map) return;
          final command = decoded['cmd'];
          if (command == 'quit') {
            note('quit');
            exit(0);
          }
          if (command == 'cancel') {
            final id = decoded['id'];
            send(<String, Object?>{'type': 'cancelled', 'id': id});
            if (slowId != null && slowId == id) {
              slowTimer?.cancel();
              slowTimer = null;
              slowId = null;
              note('cancel $id');
              done('$id', cancelled: true, chunks: slowSeq);
            } else {
              note('cancel $id');
            }
            return;
          }
          if (command == 'speak') {
            final id = '${decoded['id']}';
            final text = decoded['text'] as String? ?? '';
            final voice = decoded['voice'] as int? ?? 0;
            note('speak $id');
            speak(id, text, voice);
            return;
          }
          send(<String, Object?>{
            'type': 'error',
            'id': decoded['id'],
            'code': 'unknown_command',
            'message': 'unknown command',
          });
        },
        onDone: () {
          note('eof');
          exit(0);
        },
      );
}
