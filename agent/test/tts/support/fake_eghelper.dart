// Fake Egyptian voice helper for worker tests: same protocol, no Python.
//
// Usage: fake_eghelper.dart <mode> <state-file>
// Modes:
//   normal, slow, garbage, crash-once, crash-always
//   delayed-ready        answers ready after 600 ms
//   never-ready          never answers ready
//   queue                one sentence at a time, four chunks, cancel-aware
//   late-cancel          like queue, but a cancelled sentence emits one late
//                        sound frame for its id before acking
//   crash-on-cancel      exits 7 instead of acking a cancel
//   oversized            writes a 40 KB stdout line with no newline
//   bad-sound-types      sound frame with an integer pcm
//   bad-error-types      error frame with list code and object message
//   stall                emits one sound then stays silent
//   close-stdout-once    closes stdout while alive on the first start only
//   ignore-quit          acknowledges quit but keeps running
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final mode = args.isNotEmpty ? args[0] : 'normal';
  final statePath = args.length > 1 ? args[1] : '';
  final state = statePath.isEmpty ? null : File(statePath);
  final crashMarker = statePath.isEmpty ? null : File('$statePath.crash');
  final closedMarker = statePath.isEmpty ? null : File('$statePath.closed');

  void note(String text) {
    state?.writeAsStringSync('$text\n', mode: FileMode.append, flush: true);
  }

  void send(Map<String, Object?> message) {
    stdout.writeln(jsonEncode(message));
  }

  void done(String id, {required bool cancelled, required int chunks}) {
    send(<String, Object?>{
      'type': 'done',
      'id': id,
      'cancelled': cancelled,
      'audio_s': chunks * 0.08,
    });
  }

  void sound(String id, int seq, String text, int voice) {
    final label = '$id:$voice:$seq:$text';
    final bytes = utf8.encode(label.length.isOdd ? '$label ' : label);
    send(<String, Object?>{
      'type': 'sound',
      'id': id,
      'seq': seq,
      'pcm': base64Encode(bytes),
    });
  }

  void sendReady() {
    send(<String, Object?>{
      'type': 'ready',
      'protocol': 1,
      'sample_rate': 24000,
      'voices': <String, int>{'male': 0, 'female': 1},
      'chunk_samples': 2048,
    });
  }

  note('start $pid');
  note('env ${(Platform.environment.keys.toList()..sort()).join(',')}');

  final queueMode =
      mode == 'queue' || mode == 'late-cancel' || mode == 'crash-on-cancel';

  // The queue modes own their input handling after ready.
  final jobs = <_Job>[];
  _Job? active;
  var pumping = false;

  Future<void> pump() async {
    if (pumping) return;
    pumping = true;
    while (jobs.isNotEmpty) {
      final job = jobs.removeAt(0);
      active = job;
      for (var seq = 0; seq < 4; seq++) {
        if (job.cancelled) {
          if (mode == 'late-cancel') {
            await Future<void>.delayed(const Duration(milliseconds: 80));
            sound(job.id, 99, job.text, job.voice);
          }
          send(<String, Object?>{'type': 'cancelled', 'id': job.id});
          done(job.id, cancelled: true, chunks: seq);
          active = null;
          break;
        }
        sound(job.id, seq, job.text, job.voice);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (identical(active, job) && !job.cancelled) {
        done(job.id, cancelled: false, chunks: 4);
        active = null;
      }
    }
    pumping = false;
  }

  // ── modes that answer speaks immediately ────────────────────────────────
  String? slowId;
  var slowSeq = 0;
  Timer? slowTimer;

  void handleSpeak(String id, String text, int voice) {
    note('speak $id');
    if (queueMode) {
      jobs.add(_Job(id, text, voice));
      unawaited(pump());
      return;
    }
    switch (mode) {
      case 'crash-always':
        note('crash $id');
        exit(7);
      case 'crash-once':
        if (crashMarker != null && !crashMarker.existsSync()) {
          note('crash $id');
          crashMarker.writeAsStringSync('1', flush: true);
          exit(7);
        }
      case 'garbage':
        stdout.writeln('still not json ][');
      case 'oversized':
        stdout.write('x' * 40000);
        unawaited(stdout.flush());
        return;
      case 'bad-sound-types':
        send(<String, Object?>{
          'type': 'sound',
          'id': id,
          'seq': 0,
          'pcm': 123,
        });
        return;
      case 'bad-error-types':
        send(<String, Object?>{
          'type': 'error',
          'id': id,
          'code': <String>['bad'],
          'message': <String, Object?>{'why': 'wrong'},
        });
        return;
      case 'stall':
        sound(id, 0, text, voice);
        return;
      case 'close-stdout-once':
        if (closedMarker != null && !closedMarker.existsSync()) {
          closedMarker.writeAsStringSync('1', flush: true);
          note('close-stdout');
          unawaited(() async {
            await stdout.flush();
            await stdout.close();
            await Completer<void>().future;
          }());
          return;
        }
      case 'slow':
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

  void handleCancel(Object? rawId) {
    final id = rawId.toString();
    if (queueMode) {
      if (mode == 'crash-on-cancel' && active != null && active!.id == id) {
        note('cancel $id');
        exit(7);
      }
      final queuedIndex = jobs.indexWhere((job) => job.id == id);
      if (queuedIndex >= 0) {
        final job = jobs.removeAt(queuedIndex);
        note('cancel ${job.id}');
        send(<String, Object?>{'type': 'cancelled', 'id': job.id});
        done(job.id, cancelled: true, chunks: 0);
        return;
      }
      if (active != null && active!.id == id) {
        note('cancel $id');
        active!.cancelled = true;
        return;
      }
      note('cancel $id');
      return;
    }
    note('cancel $id');
    send(<String, Object?>{'type': 'cancelled', 'id': id});
    if (slowId != null && slowId == id) {
      slowTimer?.cancel();
      slowTimer = null;
      slowId = null;
      done(id, cancelled: true, chunks: slowSeq);
    }
  }

  if (mode == 'startup-error') {
    send(<String, Object?>{
      'type': 'error',
      'id': null,
      'code': 'lexicon_missing',
      'message': 'missing cache',
    });
    await stdout.flush();
    exit(2);
  }
  if (mode == 'garbage') stdout.writeln('this is not json {');
  if (mode == 'delayed-ready') {
    await Future<void>.delayed(const Duration(milliseconds: 600));
  }
  if (mode != 'never-ready') {
    sendReady();
    await stdout.flush();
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
            if (mode != 'ignore-quit') exit(0);
            return;
          }
          if (command == 'cancel') {
            handleCancel(decoded['id']);
            return;
          }
          if (command == 'speak') {
            final id = '${decoded['id']}';
            final text = decoded['text'] as String? ?? '';
            final voice = decoded['voice'] as int? ?? 0;
            handleSpeak(id, text, voice);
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

class _Job {
  _Job(this.id, this.text, this.voice);

  final String id;
  final String text;
  final int voice;
  bool cancelled = false;
}
