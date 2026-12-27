"""Run one approved Android profile journey and emit only bounded numeric evidence."""
import argparse
import json
import re
import secrets
import subprocess
import sys
import time

import owned_files
from render_report import Invalid, fields, number, quantiles, require, unique
from startup_device import COMPONENT, PACKAGE, ROOT, Device, inspect, token, upgrade_allowed, verified_copy

WORK = dict(fixture=1, books=24, chapters=72, paragraphs=420)
VIEW = 'widthPx heightPx pixelRatio textScale displayHz'.split()
PHASES = 'firstFrameUs shelfUs bookUs chapterUs interactiveUs reopenUs reopenInteractiveUs'.split()
STAGES = frozenset('engine path open preferences setup save reopen verify compare seal '
                   'upgrade newer health totals incomplete missing '
                   'launch shelf book read back home timing warm visibility'.split())


def events(lines, nonce):
    token(nonce)
    marker = f'NextReader startup {nonce} '
    rows = []
    for line in lines:
        if marker not in line:
            continue
        data = line.split(marker,1)[1]
        require(len(data) <= 4096 and len(rows) < 3)
        try:
            row = json.loads(data, object_pairs_hook=unique)
        except (ValueError, RecursionError):
            raise Invalid('invalid_measurement') from None
        require(type(row) is dict)
        number(row.get('version'), 1, 1, True)
        if row.get('kind') == 'failed':
            stage = row.get('stage')
            require(type(stage) is str and stage in STAGES, 'incomplete_probe')
            raise Invalid('startup_' + stage)
        require(row.get('kind') in ('seeded','verified','sample'), 'incomplete_probe')
        rows.append(row)
    return rows


def sample(row, condition, iteration):
    fields(row, ['version','kind','iteration','condition','clockBoundUs','guardUs','observerUs',
                 'rssBytes','peakRssBytes',*WORK,*VIEW,*PHASES])
    number(row['version'], 1, 1, True)
    number(row['iteration'], iteration, iteration, True)
    require(row['kind']=='sample' and row['condition']==condition)
    for key, value in WORK.items():
        number(row[key], value, value, True)
    for key in ('widthPx','heightPx'):
        number(row[key],1,65536,True)
    for key in ('pixelRatio','textScale'):
        number(row[key],0.01,100)
    number(row['displayHz'],1,1000)
    number(row['clockBoundUs'],1,25000,True)
    number(row['guardUs'],0,10_000_000,True)
    number(row['observerUs'],0,10_000_000,True)
    for key in PHASES:
        number(row[key],1,60_000_000,True)
    require(row['firstFrameUs'] <= row['shelfUs'] and row['chapterUs'] <= row['interactiveUs']
            and row['reopenUs'] <= row['reopenInteractiveUs'])
    for key in ('rssBytes','peakRssBytes'):
        if row[key] is not None:
            number(row[key],1,2**40,True)
    if row['rssBytes'] is not None and row['peakRssBytes'] is not None:
        require(row['rssBytes'] <= row['peakRssBytes'])


def report(rows, *, lab, repeats, android_ms=None):
    number(lab,1,9999,True)
    number(repeats,1,10,True)
    require(len(rows) == 2 * repeats)
    if android_ms is not None:
        require(len(android_ms)==repeats)
        for value in android_ms:
            if value is not None:
                number(value,0,120000,True)
    conditions = ('cold','warm')
    for index,row in enumerate(rows):
        sample(row,conditions[index%2],1+index//2)
        require(all(row[k]==rows[0][k] for k in VIEW),'viewport_changed')
    summary = {c:{k:quantiles([r[k] for r in rows if r['condition']==c])
                  for k in PHASES} for c in conditions}
    return dict(version=1, kind='readerStartup', lab=lab, platform='android', mode='profile',
                abi='arm64', workload=WORK, repeats=repeats, samples=rows,
                androidLaunchTotalMs=android_ms,summary=summary)


def journey(device, apk, mode, iteration):
    expected = apk['digest']
    require(mode in ('seed','resume','check','measure') and device.installed()==expected
            and not device.pid(), 'unexpected_process')
    nonce = secrets.token_hex(16)
    result = device.shell('am','start','-W','--user',device.user,'-n',COMPONENT,
                          '--es','startupOwner',apk['owner'],'--es','nonce',nonce,
                          '--es','mode',mode,'--ei','iteration',str(iteration),wait=60)
    # On a slow launch Android may stop waiting before Flutter reports the
    # verified journey. Only the exact process, nonce and complete event set
    # count. A timeout never provides an Android launch time.
    statuses = re.findall(r'^Status: ([^\s]+)[ \t]*\r?$', result, re.M)
    require(statuses in (['ok'], ['timeout']), 'launch_failed')
    elapsed = (re.search(r'^TotalTime: (\d{1,6})\s*$', result, re.M)
               if statuses == ['ok'] else None)
    pid = device.pid()
    require(pid, 'launch_failed')
    try:
        until = time.monotonic() + 90
        captured = []
        while time.monotonic() < until:
            require(device.pid()==pid,'process_changed')
            log = device.adb('logcat','--pid='+pid,'-t','128','-s','flutter')
            found = events(log.splitlines(),nonce)
            if mode != 'measure' and found:
                require(len(found)==1)
                row=found[0]
                fields(row,('version','kind','iteration'))
                number(row['iteration'],0,0,True)
                require(row['kind']==('seeded' if mode in ('seed', 'resume') else 'verified'))
                return None
            for row in found:
                if row not in captured:
                    require(len(captured) < 2)
                    sample(row, ('cold','warm')[len(captured)],iteration)
                    captured.append(row)
            if len(captured)==2:
                return captured, int(elapsed[1]) if elapsed else None
            time.sleep(0.35)
        raise Invalid('probe_timed_out')
    finally:
        # Only the foreground process just started, under the same signed APK.
        require(device.installed()==expected, 'cleanup_scope_changed')
        current = device.pid()
        if current != '':  # Only a device-confirmed exit skips force-stop.
            require(current == pid, 'cleanup_scope_changed')
            device.shell('am','force-stop','--user',device.user,PACKAGE)
            require(not device.pid(),'cleanup_failed')


def prepare(device, home, action):
    current = device.installed()
    require(not device.pid(),'unexpected_process')
    if action=='fresh':
        require(current is None,'probe_already_installed')
        path, apk = device.build(home)
        device.install(path,None)
        active = dict(apk,digest=path.stem)
        journey(device,active,'seed',0)
    else:
        require(current and action in ('reuse','upgrade','resume'),'no_matching_probe')
        previous = verified_copy(home,current)
        active = dict(inspect(previous),digest=current)
        if action in ('upgrade', 'resume'):
            path, new = device.build(home)
            upgrade_allowed(active,new)
            if action == 'upgrade':
                journey(device,active,'check',0)
            device.install(path,current)
            active = dict(new,digest=path.stem)
            if action == 'resume':
                # Only a paired, unsealed, synthetic installation may resume.
                # Android validates private storage before Flutter can open it.
                journey(device,active,'resume',0)
    journey(device,active,'check',0)
    return active


def run(args):
    device = Device(args.device)
    device.authorize()
    home = owned_files.directory(ROOT,'.local','startup')
    with owned_files.lease(home/'active.lock'):
        active = prepare(device,home,args.action)
        rows, launch = [], []
        for iteration in range(1,args.repeats+1):
            values, elapsed = journey(device,active,'measure',iteration)
            rows.extend(values)
            launch.append(elapsed)
        return report(rows,lab=args.lab,repeats=args.repeats,android_ms=launch)


def main(argv=None):
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument('--device',required=True)
    parser.add_argument('--lab',type=int,required=True)
    parser.add_argument('--repeats',type=int,default=3)
    parser.add_argument('--action',choices=['fresh','reuse','upgrade','resume'],default='fresh')
    try:
        args = parser.parse_args(argv)
        number(args.lab,1,9999,True)
        number(args.repeats,1,10,True)
        out=run(args)
    except Invalid as error:
        out=dict(version=1,error=str(error))
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError,KeyboardInterrupt):
        out=dict(version=1,error='probe_unavailable')
    print(json.dumps(out,separators=(',',':'),allow_nan=False))
    return 2 if 'error' in out else 0


if __name__ == '__main__':
    sys.exit(main())
