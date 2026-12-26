import 'dart:async';

import 'package:nextreader/features/reader/domain/chapter_stream.dart';

ReaderSection _part(int index) {
  final text = (title: 'Part $index', text: 'Local test $index');
  return (
    index: index,
    original: text,
    prepared: text,
    images: null,
    highlightOffsets: null,
  );
}

void _check(bool value, String reason) {
  if (!value) throw StateError(reason);
}

Future<void> checkStream() async {
  final seen = <int>[];
  final stream = ChapterStream(
    anchor: _part(4),
    count: 80,
    available: (index) => index != 32,
    read: (index) async {
      seen.add(index);
      return _part(index);
    },
  );
  await stream.append();
  _check(seen.join(',') == '5,6', 'Initial prefetch is exactly two chapters');
  await stream.append();
  _check(
    seen.join(',') == '5,6,7,8,9',
    'Subsequent batches must be contiguous',
  );
  while (stream.hasMore) {
    await stream.append();
  }
  _check(
    stream.last == 31 && seen.length == 27 && !seen.contains(32),
    'Stopped at unavailable chapter',
  );
  _check(
    stream.resident <= ChapterStream.maxResident && stream.cached(5) == null,
    'Unbounded memory',
  );
  _check(
    (await stream.recall(5)).index == 5 && seen.last == 5,
    'Earlier chapter cannot be revisited',
  );
  _check(stream.resident <= ChapterStream.maxResident, 'Recall broke bound');
  final before = seen.length;
  await stream.append();
  _check(seen.length == before, 'Skipped an unavailable chapter');
  // Large files and text substitutions can otherwise turn a small chapter
  // count into several dozen megabytes of retained UTF-16 text.
  ReaderSection longPart(int index) {
    final raw = (title: 'Original $index', text: 'a' * (1024 * 1024));
    final edited = (title: raw.title, text: 'b' * (1024 * 1024));
    return (
      index: index,
      original: raw,
      prepared: edited,
      images: null,
      highlightOffsets: null,
    );
  }

  final large = ChapterStream(
    anchor: longPart(0),
    count: 8,
    available: (_) => true,
    read: (i) async => longPart(i),
  );
  await large.append();
  _check(
    large.resident == 2 && large.cached(0) == null,
    'The text budget did not evict older substitutions.',
  );
  large.dispose();

  final controls = Completer<void>();
  var parallel = 0;
  var peak = 0;
  var reloads = 0;
  bool rewinding = false;
  final rewind = ChapterStream(
    anchor: _part(0),
    count: 20,
    available: (_) => true,
    read: (i) async {
      if (rewinding) {
        reloads++;
        parallel++;
        if (parallel > peak) peak = parallel;
        await controls.future;
        parallel--;
      }
      return _part(i);
    },
  );
  while (rewind.hasMore) {
    await rewind.append();
  }
  rewinding = true;
  final back = Future.wait([
    for (final i in [0, 0, 1, 2, 3, 4, 5]) rewind.recall(i),
  ]);
  await Future<void>.delayed(Duration.zero);
  controls.complete();
  final result = await back;
  _check(
    result.length == 7 && reloads == 6 && peak <= 2,
    'Repeated jumps caused parallel, duplicate reloading.',
  );
  rewind.dispose();
  final gate = Completer<ReaderSection>();
  int calls = 0;
  final pending = ChapterStream(
    anchor: _part(0),
    count: 6,
    available: (_) => true,
    read: (index) {
      calls++;
      return gate.future;
    },
  );
  final first = pending.append();
  await pending.append();
  _check(calls == 1 && pending.loading, 'A second producer started');
  pending.dispose();
  gate.complete(_part(1));
  await first;
  _check(
    !pending.loading && pending.last == 0 && calls == 1,
    'Late update after disposal',
  );
  for (final kind in ['empty', 'failed', 'wrong index']) {
    final bad = ChapterStream(
      anchor: _part(0),
      count: 7,
      available: (_) => true,
      read: (i) async {
        if (i == 1) return _part(i);
        if (kind == 'failed') throw StateError('offline');
        if (kind == 'empty') {
          return (
            index: i,
            original: (title: '', text: ' '),
            prepared: (title: '', text: ' '),
            images: null,
            highlightOffsets: null,
          );
        }
        return _part(i + 1);
      },
    );
    await bad.append();
    _check(
      bad.last == 1 && !bad.hasMore && !bad.loading,
      'Unexpected $kind continuation',
    );
  }
}

Future<void> main() => checkStream();
