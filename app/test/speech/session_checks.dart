import 'dart:async';
import 'dart:typed_data';

import 'package:nextreader/features/speech/domain/speech_server.dart';
import 'package:nextreader/features/speech/domain/server_session.dart';
import 'package:nextreader/features/speech/domain/speech.dart';

class _Speech implements SpeechSynthesis {
  String? received;
  Completer<Uint8List>? pending;
  int cancelled = 0;
  @override
  Future<Uint8List> render(SpeechServer server, String passage) {
    received = passage;
    pending = Completer<Uint8List>();
    return pending!.future;
  }

  @override
  void cancel() {
    cancelled++;
  }
}

void _check(bool value, String error) {
  if (!value) throw StateError(error);
}

Future<void> sessionChecks() async {
  const first = Narration(title: 'One', text: 'First. Secret!', bookId: 1);
  const next = Narration(title: 'Two', text: 'Meow. Cat.', bookId: 1);
  const other = Narration(title: 'Other', text: 'Do not send.', bookId: 2);
  const server = SpeechServer(
    kind: ServerKind.coqui,
    address: 'https://reader.example.org/api/tts',
  );
  final synth = _Speech();
  final session = ServerSession(synth);
  _check(session.start(first) == null, 'System speech is always the default');
  final token = session.start(first.using(server))!;
  _check(
    session.forBook(1) == server && session.forBook(2) == null,
    'only this book may reuse its active server',
  );
  Future<Uint8List?> request(
    String token,
    Narration n, {
    int offset = 0,
    int size = 5,
    String job = 'a',
  }) => session.request({
    'renderer': token,
    'request': job,
    'id': n.id,
    'start': offset,
    'length': size,
  });
  _check(await request('old', first) == null, 'wrong session');
  _check(await request(token, first, offset: -1) == null, 'negative');
  _check(
    await request(token, first, offset: 0x7fffffffffffffff) == null,
    'offset overflow',
  );
  _check(await request(token, first, size: 321) == null, 'oversize');
  _check(await request(token, first, size: 16) == null, 'beyond text');
  _check(await request(token, next) == null, 'not authorized');
  session.stage(first.id, other);
  _check(
    await request(token, other) == null && synth.received == null,
    'wrong book',
  );
  final wave = request(token, first);
  _check(synth.received == 'First', 'send only current span');
  final cancelled = synth.cancelled;
  session.cancel({'renderer': token, 'request': 'wrong'});
  _check(synth.cancelled == cancelled, 'old request may not cancel active');
  session.cancel({'renderer': token, 'request': 'a'});
  _check(synth.cancelled == cancelled + 1, 'abort current job');
  synth.pending!.complete(Uint8List(15));
  _check(await wave == null, 'cancelled response ignored');
  session.stage(first.id, next);
  session.stage(first.id, null);
  _check(
    await request(token, next) == null,
    'queue removal releases permission',
  );
  session.stage(first.id, next);
  const replacement = Narration(title: 'Later', text: 'Later.', bookId: 1);
  final reject = session.replace(first.id, replacement);
  reject(false);
  _check(await request(token, replacement) == null, 'rejected switch revoked');
  final superseded = session.replace(first.id, replacement);
  final following = request(token, next, job: 'b');
  superseded(true);
  _check(synth.received == 'Meow.', 'queued chapter receives same engine');
  synth.pending!.complete(Uint8List(2));
  _check((await following)?.length == 2, 'receive active audio');
  _check(
    await request(token, replacement) == null,
    'natural transition wins over delayed jump',
  );
  final accept = session.replace(next.id, replacement);
  accept(true);
  _check(
    await request(token, next) == null,
    'release previous chapter after accepted switch',
  );
  final waiting = request(token, replacement, job: 'c');
  _check(
    synth.received == 'Later',
    'accepted chapter available before playback resumes',
  );
  _check(session.start(other) == null, 'different play resets permission');
  synth.pending!.complete(Uint8List(22));
  _check(
    await waiting == null && await request(token, first) == null,
    'previous playback revoked',
  );
  final fresh = session.start(first.using(server))!;
  session.release({'renderer': token});
  _check(fresh != token && session.active == server, 'late releases ignored');
  session.release({'renderer': fresh});
  _check(session.active == null, 'end releases prose and server');
}

Future<void> main() async {
  await sessionChecks().timeout(const Duration(seconds: 3));
}
