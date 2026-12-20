// Standalone deterministic tests. No Flutter binding, device or wall clock.
import 'fixtures.dart';
import 'metrics.dart';

void check(bool value, String reason) {
  if (!value) throw StateError(reason);
}

void main() {
  final values = [90, 40, 20, 10, 30, 70, 50, 80, 60, 100];
  final summary = percentiles(values)!;
  check(
    summary['samples'] == 10 && summary['p50Us'] == 50,
    'nearest-rank median',
  );
  check(summary['p95Us'] == 100 && summary['p99Us'] == 100, 'upper tail');
  check(values.first == 90 && percentiles([]) == null, 'empty and immutable');
  final frame = FrameWindow(60);
  frame.tick(9, 10);
  frame.tick(10, 16677);
  frame.tick(11, 50010);
  check(!frame.engine(8, 100, 100, 200), 'ignore late preceding frame');
  check(frame.engine(10, 17000, 6000, 26000), 'matching engine frame');
  check(!frame.engine(10, 1, 1, 2), 'duplicate timing');
  check(frame.engine(9, 2000, 11000, 15000), 'out-of-order timing');
  final measured = frame.json;
  check(
    measured['frames'] == 3 && measured['timedFrames'] == 2,
    'partial callbacks',
  );
  check(
    measured['longIntervals'] == 1 && measured['longIntervalPct'] == 50,
    'display gaps',
  );
  check(
    measured['slowPipeline60'] == 1 && measured['slowPipeline120'] == 2,
    'parallel pipeline budgets',
  );
  check(
    measured['slowPipelinePct'] == 50,
    'engine denominator excludes missing timing',
  );
  final idle = FrameWindow(120).json;
  check(
    idle['frames'] == 0 && idle['slowPipelinePct'] == null,
    'idle is not zero jank',
  );
  final browser = FrameWindow(120)
    ..tick(0, 200)
    ..tick(0, 8500)
    ..tick(0, 25100);
  check(
    browser.json['frames'] == 3 && browser.json['timedFrames'] == 0,
    'web cadence',
  );
  check(browser.json['longIntervals'] == 1, 'high refresh target');

  final limit = FrameWindow(60, capacity: 2)
    ..tick(1, 1)
    ..tick(2, 2)
    ..tick(3, 3);
  check(
    limit.json['truncated'] == true && limit.json['frames'] == 2,
    'bounded samples',
  );
  check(
    processCpuUs('8 (synthetic name) S 1 2 3 4 5 6 7 8 9 10 101 7 45 4', 100) ==
        1080000,
    'process user + system',
  );
  check(
    processCpuUs('8 (renamed) task) S 1 2 3 4 5 6 7 8 9 10 101 7 45 4', 100) ==
        1080000,
    'rightmost close',
  );
  check(
    processCpuUs('', 100) == null && processCpuUs('bad', 0) == null,
    'unavailable CPU',
  );
  const first = Usage(rss: 1024, peak: 2048, cpu: 250000);
  const last = Usage(rss: 768, peak: 3072, cpu: 750000);
  final use = last.since(first, 2000000);
  check(
    use['cpuOneCorePct'] == 25 && use['rssDeltaBytes'] == -256,
    'units and reclaimed memory',
  );
  check(first.since(last, 1)['cpuOneCorePct'] == null, 'counter reset');
  check(
    const Usage().since(const Usage(), 0)['rssAfterBytes'] == null,
    'unsupported browser sample',
  );

  check(
    searchVolume(50) == 'Chronicle Volume 0050',
    'preserve existing query fixture',
  );
  check(shelfVolume(9999) == 'Volume 9999', 'fixed shelf order');
  final chapter = prose(420);
  check(
    chapter.split('\n').length == 420 && chapter.length > 30000,
    'long chapter fixture',
  );
  check(
    chapter == prose(420) && chapter != prose(421),
    'deterministic fixture',
  );
  check(allowedNonce('0123456789abcdef0123456789abcdef'), 'nonce');
  final fingerprint = const Workload().json;
  check(
    const bool.fromEnvironment('RENDER_CHROME')
        ? fingerprint['chromeVersion'] == 1
        : !fingerprint.containsKey('chromeVersion'),
    'floating navigation workload must be explicit and versioned',
  );
  check(
    !allowedNonce('private') && !allowedNonce('A' * 32),
    'arbitrary labels rejected',
  );
  check(
    const Workload().valid && !const Workload(books: -1).valid,
    'book bounds',
  );
  check(
    !const Workload(repeats: 0).valid &&
        !const Workload(sessionSeconds: 3601).valid,
    'run bounds',
  );
  check(
    !const Workload(paragraphs: 999999).valid &&
        !const Workload(targetHz: 0).valid,
    'fixture bounds',
  );
}
