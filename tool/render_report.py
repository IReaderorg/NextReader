"""Validate one probe stream and optionally compare matched rendering runs."""
import argparse
import json
import math
import re
import stat
import sys
from pathlib import Path

REPEATED = ('previewQuery', 'shelfOpen', 'shelfScroll', 'chapterFirstFrame', 'readerScroll')
LINE = re.compile(rb'NextReader render (local|[0-9a-f]{32}) (\{[^\r\n]*\})\s*$')
LIMIT = 4 * 1024 * 1024
BOUNDS = {
    'books': (1000, 30000), 'queryBooks': (1000, 1000), 'paragraphs': (120, 2000),
    'repeats': (1, 10), 'scrollMs': (500, 10000), 'idleSeconds': (2, 30),
    'sessionSeconds': (0, 3600), 'targetHz': (24, 240),
}


class Invalid(Exception):
    """Only fixed error categories may cross the command boundary."""


def require(condition, code='invalid_measurement'):
    if not condition:
        raise Invalid(code)


def fields(value, expected):
    require(type(value) is dict and value.keys() == set(expected))


def number(value, lower=0, upper=2**53-1, integer=False):
    require(type(value) in ((int,) if integer else (int, float))
            and lower <= value <= upper and math.isfinite(value))


def repeated(work):
    if 'chromeVersion' in work:
        return ('previewQuery', 'shelfOpen', 'shelfScroll', 'chapterEnter', 'readerScroll')
    return REPEATED


def plan(work):
    for i in range(work['repeats']):
        for name in repeated(work):
            yield name, i, 'warm' if i else 'first'
    yield 'idle', 0, 'steady'
    for i in range((work['sessionSeconds'] + 9) // 10):
        if i and i % 3 == 0:
            yield 'sessionChapter', i, 'steady'
        yield 'sessionScroll', i, 'steady'


def start(row):
    fields(row, 'version seq kind mode platform displayHz widthPx heightPx pixelRatio '
                'textScale workload textUnits ticksPerSecond'.split())
    require(row['kind'] == 'start' and row['mode'] in ('debug', 'profile', 'release'))
    require(row['platform'] in ('web', 'windows', 'android'))
    require(row['platform'] != 'android' or row['mode'] != 'release')
    for key in ('widthPx', 'heightPx', 'textUnits'):
        number(row[key], 1, 1000000, True)
    for key in ('pixelRatio', 'textScale'):
        number(row[key], 0.01, 100)
    if row['displayHz'] is not None:
        number(row['displayHz'], 1, 1000)
    if row['ticksPerSecond'] is not None:
        require(row['platform'] == 'android')
        number(row['ticksPerSecond'], 1, 100000, True)
    work = row['workload']
    require(type(work) is dict)
    bounds = BOUNDS
    if 'chromeVersion' in work:
        bounds = dict(BOUNDS, chromeVersion=(1, 1), disableAnimations=(0, 1), highContrast=(0, 1))
    fields(work, bounds)
    for key, (low, high) in bounds.items():
        number(work[key], low, high, True)


def quantiles(values):
    ordered = sorted(values)

    def at(p):
        return ordered[(len(ordered) * p + 99) // 100 - 1]

    return dict(samples=len(ordered), p50Us=at(50), p95Us=at(95),
                p99Us=at(99), maxUs=ordered[-1])


def samples(summary):
    if summary is None:
        return 0
    fields(summary, ('samples', 'p50Us', 'p95Us', 'p99Us', 'maxUs'))
    number(summary['samples'], 1, 8192, True)
    last = 0
    for key in ('p50Us', 'p95Us', 'p99Us', 'maxUs'):
        number(summary[key], last, integer=True)
        last = summary[key]
    return summary['samples']


def phase(row, expected, header):
    name, iteration, condition = expected
    keys = 'version seq kind name iteration condition wallUs usage frames'.split()
    count_keys = []
    if name == 'shelfOpen':
        count_keys = ['queries', 'books']
    if name.endswith('Scroll'):
        count_keys = ['distanceDp', 'viewportDp']
        if name == 'shelfScroll':
            count_keys += ['pageRequests', 'largestFetch']
    if count_keys:
        keys.append('counts')
        fields(row.get('counts'), count_keys)
        for value in row['counts'].values():
            number(value, integer=True)
    fields(row, keys)
    require(row['kind'] == 'phase' and row['name'] == name and row['condition'] == condition
            and type(row['iteration']) is int and row['iteration'] == iteration)
    number(row['wallUs'], integer=True)
    if name == 'shelfOpen':
        require(row['counts']['books'] == header['workload']['books'])
    usage = row['usage']
    fields(usage, 'rssBeforeBytes rssAfterBytes rssDeltaBytes processPeakRssBytes cpuUs cpuOneCorePct'.split())
    for key, value in usage.items():
        if value is not None:
            number(value, -2**53+1 if key == 'rssDeltaBytes' else 0,
                   integer=key != 'cpuOneCorePct')
    if header['ticksPerSecond'] is None:
        require(usage['cpuUs'] is None and usage['cpuOneCorePct'] is None)
    if header['platform'] == 'web':
        require(all(v is None for v in usage.values()))
    f = row['frames']
    fields(f, 'frames timedFrames truncated interval longIntervals longIntervalPct build raster '
              'totalSpan slowPipeline60 slowPipeline120 slowPipelinePct'.split())
    number(f['frames'], 0, 8192, True)
    number(f['timedFrames'], 0, f['frames'], True)
    require(f['truncated'] is False, 'truncated')
    timed = f['timedFrames']
    require(header['platform'] != 'web' or timed == 0)
    for key in ('build', 'raster', 'totalSpan'):
        require(samples(f[key]) == timed)
    intervals = samples(f['interval'])
    require(intervals <= max(0, f['frames']-1))
    require(intervals > 0 or not name.endswith('Scroll'), 'missing_frames')
    if 'chromeVersion' in header['workload'] and name not in ('idle', 'previewQuery'):
        require(f['frames'] > 0 and (header['platform'] == 'web' or timed == f['frames']),
                'missing_frames')
        if name.endswith('Scroll'):
            require(intervals == f['frames'] - 1, 'missing_frames')
    number(f['longIntervals'], 0, intervals, True)
    for key in ('slowPipeline60', 'slowPipeline120'):
        if timed:
            number(f[key], 0, timed, True)
        else:
            require(f[key] is None)
    for key, n in [('slowPipelinePct', timed), ('longIntervalPct', intervals)]:
        if n:
            number(f[key], 0, 100)
        else:
            require(f[key] is None)


def summarize(events, lab):
    number(lab, 1, 9999, True)
    require(type(events) is list and 3 <= len(events) <= 540, 'incomplete')
    for i, row in enumerate(events):
        require(type(row) is dict and row.get('version') == 1 and row.get('seq') == i)
    header = events[0]
    start(header)
    schedule = list(plan(header['workload']))
    require(len(schedule) == len(events)-2, 'incomplete')
    for row, expected in zip(events[1:-1], schedule):
        phase(row, expected, header)
    summary = events[-1]
    fields(summary, ('version', 'seq', 'kind', 'warmWall'))
    require(summary['kind'] == 'complete', 'incomplete')
    metrics = {}
    warm_wall = {}
    for name in repeated(header['workload']):
        warm = [r for r in events[1:-1] if r['name'] == name and r['condition'] == 'warm']
        if not warm:
            continue
        wall = quantiles([r['wallUs'] for r in warm])
        warm_wall[name] = wall
        if not name.endswith('Scroll'):
            metrics[name+'.p95Us'] = wall['p95Us']
            if name != 'chapterEnter':
                continue
        frames = [r['frames'] for r in warm]
        if name.endswith('Scroll') and all(r['interval']['samples'] == r['frames']-1 for r in frames):
            metrics[name+'.longIntervalPct'] = max(r['longIntervalPct'] for r in frames)
            metrics[name+'.intervalP95Us'] = max(r['interval']['p95Us'] for r in frames)
        if all(r['timedFrames'] == r['frames'] for r in frames):
            metrics[name+'.slowPipelinePct'] = max(r['slowPipelinePct'] for r in frames)
            if 'chromeVersion' in header['workload']:
                for stage in ('build', 'raster'):
                    metrics[name+'.'+stage+'P95Us'] = max(r[stage]['p95Us'] for r in frames)
    require(summary['warmWall'] == warm_wall)
    idle = next(r for r in events[1:-1] if r['name'] == 'idle')['usage']
    for src, dst in [('rssAfterBytes', 'idle.rssBytes'), ('cpuOneCorePct', 'idle.cpuOneCorePct')]:
        if idle[src] is not None:
            metrics[dst] = idle[src]
    memory = [r['usage']['rssAfterBytes'] for r in events[1:-1] if r['name'] == 'sessionScroll']
    if memory and None not in memory:
        metrics['session.peakSampleBytes'] = max(memory)
        if len(memory) > 1:
            metrics['session.growthBytes'] = memory[-1]-memory[0]
    return dict(version=1, lab=lab, events=events, metrics=metrics)


def unique(pairs):
    data = dict(pairs)
    require(len(data) == len(pairs))
    return data


def extract(stream, lab):
    events = []
    nonce = None
    raw = stream.read(LIMIT+1)
    require(len(raw) <= LIMIT, 'oversize')
    for line in raw.splitlines():
        match = LINE.search(line)
        if not match:
            continue
        require(nonce is None or nonce == match[1], 'mixed_runs')
        nonce = match[1]
        require(len(match[2]) < 4096 and len(events) < 540)
        value = json.loads(match[2], object_pairs_hook=unique)
        require(type(value) is dict)
        if value.get('kind') == 'failed':
            code = value.get('code')
            known = ('framework', 'workload', 'backgrounded', 'viewportChanged',
                     'notVisible', 'configuration')
            raise Invalid('probe_' + code if code in known else 'probe_failed')
        events.append(value)
    report = summarize(events, lab)
    require((nonce != b'local') == (events[0]['platform'] == 'android'))
    return report


def changes(current, old):
    results = {}
    for key, value in current['metrics'].items():
        if key in old['metrics']:
            previous = old['metrics'][key]
            delta = value - previous
            percent = round(delta * 100 / previous, 3) if previous > 0 else None
            results[key] = dict(previous=previous, delta=delta, percent=percent)
    return results


def evaluate(current, old, limits, relative):
    if old is not None:
        require(type(old) is dict and old.get('version') == 1 and old.get('lab') == current['lab'],
                'incompatible_baseline')
        previous = summarize(old.get('events'), old.get('lab'))
        require(previous['metrics'] == old.get('metrics') and previous['events'][0] == current['events'][0],
                'incompatible_baseline')
        for before, after in zip(previous['events'][1:-1], current['events'][1:-1]):
            if before['name'].endswith('Scroll'):
                for key in ('distanceDp', 'viewportDp'):
                    require(before['counts'][key] == after['counts'][key], 'incompatible_baseline')
    failed = set()
    for gates, compare in [(limits, False), (relative, True)]:
        for gate in gates:
            key, sep, text = gate.partition('=')
            require(sep and key in current['metrics'], 'unmeasured_objective')
            threshold = float(text)
            number(threshold)
            if compare:
                require(old is not None and old['metrics'].get(key, 0) > 0,
                        'missing_positive_baseline')
                threshold = old['metrics'][key] * (1 + threshold/100)
            if current['metrics'][key] > threshold:
                failed.add(key)
    return sorted(failed)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, exit_on_error=False)
    parser.add_argument('--lab', type=int)
    parser.add_argument('--baseline', type=Path)
    parser.add_argument('--max', action='append', default=[])
    parser.add_argument('--regress', action='append', default=[])
    try:
        args, extra = parser.parse_known_args(argv)
        require(not extra and args.lab is not None, 'invalid_arguments')
        report = extract(sys.stdin.buffer, args.lab)
        old = None
        if args.baseline is not None:
            info = args.baseline.lstat()
            require(stat.S_ISREG(info.st_mode) and info.st_size <= LIMIT, 'invalid_baseline')
            with args.baseline.open('rb') as file:
                data = file.read(LIMIT+1)
            require(len(data) <= LIMIT, 'invalid_baseline')
            old = json.loads(data, object_pairs_hook=unique)
            require(old is not None, 'invalid_baseline')
        report['regressions'] = evaluate(report, old, args.max, args.regress)
        if old is not None:
            report['changes'] = changes(report, old)
        print(json.dumps(report, separators=(',', ':'), allow_nan=False))
        return 1 if report['regressions'] else 0
    except (Invalid, ValueError, RecursionError, OSError, argparse.ArgumentError) as error:
        print(json.dumps({'version': 1, 'error': str(error) if isinstance(error, Invalid) else 'invalid_input'}))
        return 2


if __name__ == '__main__':
    sys.exit(main())
