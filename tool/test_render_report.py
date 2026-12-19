import io
import json
import unittest
from copy import deepcopy

import render_report as render


def tile(n):
    return dict(samples=1, p50Us=n,p95Us=n,p99Us=n,maxUs=n)


def run(seconds=0):
    work=dict(books=10000,queryBooks=1000,paragraphs=420,repeats=2,scrollMs=3000,
              idleSeconds=5,sessionSeconds=seconds,targetHz=60)
    start=dict(mode='profile',platform='windows',displayHz=60,widthPx=800,heightPx=600,
               pixelRatio=1,textScale=1,workload=work,textUnits=45000,ticksPerSecond=None)
    rows=[dict(version=1,seq=0,kind='start',**start)]
    for name,i,condition in render.plan(work):
        fields={}
        if name=='shelfOpen':
            fields['counts']=dict(queries=1,books=10000)
        if name.endswith('Scroll'):
            fields['counts']=dict(distanceDp=1200,viewportDp=620)
            if name=='shelfScroll':
                fields['counts'].update(pageRequests=2,largestFetch=64)
        frames=dict(frames=2,timedFrames=2,truncated=False,interval=tile(16666),
                    longIntervals=0,longIntervalPct=0,build=dict(tile(4000),samples=2),
                    raster=dict(tile(3000),samples=2),totalSpan=dict(tile(9500),samples=2),
                    slowPipeline60=0,slowPipeline120=0,slowPipelinePct=0)
        usage=dict(rssBeforeBytes=100,rssAfterBytes=115,rssDeltaBytes=15,
                   processPeakRssBytes=200,cpuUs=None,cpuOneCorePct=None)
        rows.append(dict(version=1,seq=len(rows),kind='phase',name=name,iteration=i,
                         condition=condition,wallUs=50000,usage=usage,frames=frames,**fields))
    rows.append(dict(version=1,seq=len(rows),kind='complete',
                     warmWall={name:tile(50000) for name in render.REPEATED}))
    return rows


def stream(rows):
    return io.BytesIO(('ignored local device text\n'+''.join(
        'I/flutter (123): NextReader render local '+json.dumps(row)+'\n' for row in rows
    )).encode())


class RenderReport(unittest.TestCase):
    def test_only_complete_measured_summaries_and_no_raw_stdout(self):
        report=render.extract(stream(run()),12)
        self.assertEqual(report['metrics']['chapterFirstFrame.p95Us'],50000)
        self.assertEqual(report['metrics']['readerScroll.longIntervalPct'],0)
        self.assertEqual(report['metrics']['idle.rssBytes'],115)
        self.assertNotIn('idle.cpuOneCorePct',report['metrics'])
        self.assertNotIn('ignored',json.dumps(report))
        self.assertNotIn('flutter (123)',json.dumps(report))

    def test_reject_partial_unknown_mutated_and_inconsistent_data(self):
        rows=run()
        for bad in [rows[:-1],rows[1:],rows+rows,[*rows[:2],*rows[3:]]]:
            with self.assertRaises(render.Invalid):
                render.extract(stream(bad),1)
        for key,value in [('path','private'),('wallUs','private'),('seq',-1),
                          ('name','unknown'),('condition','warm')]:
            bad=deepcopy(rows)
            bad[1][key]=value
            with self.assertRaises(render.Invalid):
                render.extract(stream(bad),1)
        rows[-1]['warmWall']['previewQuery']['p95Us']=0
        with self.assertRaises(render.Invalid):
            render.extract(stream(rows),1)

    def test_compatibility_and_explicit_gates_only(self):
        last=render.extract(stream(run()),1)
        rows=run()
        for row in rows:
            if row.get('name')=='chapterFirstFrame':
                row['wallUs']=70000
        rows[-1]['warmWall']['chapterFirstFrame']=tile(70000)
        now=render.extract(stream(rows),1)
        self.assertEqual(render.evaluate(now,last,[],[]),[])
        self.assertEqual(render.changes(now,last)['chapterFirstFrame.p95Us'],
                         dict(previous=50000,delta=20000,percent=40.0))
        self.assertEqual(render.evaluate(now,last,[],['chapterFirstFrame.p95Us=20']),
                         ['chapterFirstFrame.p95Us'])
        self.assertEqual(render.evaluate(now,None,['readerScroll.longIntervalPct=1'],[]),[])
        with self.assertRaises(render.Invalid):
            render.evaluate(now,None,['idle.cpuOneCorePct=1'],[])
        for change in [('mode','debug'),('widthPx',1024),('pixelRatio',2)]:
            old=deepcopy(last)
            old['events'][0][change[0]]=change[1]
            with self.assertRaises(render.Invalid):
                render.evaluate(now,old,[],[])
        with self.assertRaises(render.Invalid):
            render.evaluate(now,render.extract(stream(rows),2),[],[])
        old=deepcopy(last)
        old['events'][3]['counts']['viewportDp']+=1
        with self.assertRaises(render.Invalid):
            render.evaluate(now,old,[],[])

    def test_missing_raster_is_not_zero_jank(self):
        rows=run()
        for row in rows:
            if row.get('name')=='shelfScroll':
                row['frames'].update(timedFrames=0,build=None,raster=None,totalSpan=None,
                                     slowPipeline60=None,slowPipeline120=None,slowPipelinePct=None)
        out=render.extract(stream(rows),4)
        self.assertNotIn('shelfScroll.slowPipelinePct',out['metrics'])
        self.assertEqual(out['metrics']['shelfScroll.longIntervalPct'],0)

    def test_long_session_and_clocked_phone_stream_are_bounded_and_anonymous(self):
        events = run(3600)
        events[0].update(platform='android',ticksPerSecond=100)
        for row in events[1:-1]:
            if row['name']=='idle':
                row['usage'].update(cpuUs=10000,cpuOneCorePct=20)
            if row['name']=='sessionScroll':
                row['usage'].update(rssAfterBytes=115+row['iteration'],
                                    rssDeltaBytes=15+row['iteration'])
        nonce=b'1234abcd'*4
        data=stream(events).getvalue().replace(b'render local ', b'render '+nonce+b' ')
        report=render.extract(io.BytesIO(data),4)
        self.assertNotIn(nonce.decode(),json.dumps(report))
        self.assertNotIn('timestamp',json.dumps(report))
        self.assertEqual(report['metrics']['idle.cpuOneCorePct'],20)
        self.assertEqual(report['metrics']['session.growthBytes'],359)
        self.assertLessEqual(len(report['events']),540)
        with self.assertRaises(render.Invalid):
            render.extract(io.BytesIO(data.replace(nonce,b'c'*32,1)),4)
        with self.assertRaises(render.Invalid):
            render.extract(io.BytesIO(b'x'*(render.LIMIT+1)),4)

    def test_unsupported_counters_must_be_null_and_layout_limits_must_match(self):
        events=run()
        events[0]['platform']='web'
        with self.assertRaises(render.Invalid):
            render.extract(stream(events),2)
        events=run()
        events[-2]['usage'].update(cpuUs=10000,cpuOneCorePct=20)
        with self.assertRaises(render.Invalid):
            render.extract(stream(events),2)
        events=run()
        old=render.extract(stream(events),2)
        events[0]['workload']['paragraphs']+=1
        with self.assertRaises(render.Invalid):
            render.evaluate(render.extract(stream(events),2),old,[],[])
        with self.assertRaises(render.Invalid):
            render.evaluate(old,old,[],['readerScroll.longIntervalPct=5'])
