"""Opt-in durability rehearsal using real CLI processes and a private loopback reader."""

import argparse
from http.server import BaseHTTPRequestHandler
import json
from pathlib import Path
import re
import select
from socketserver import TCPServer
import subprocess
import sys
import tempfile
import time

from owned_files import directory
from stability_lab import CheckFailed, Lab, guard, programs, resident_bytes

ROOT = Path(__file__).resolve().parents[1]


def fragment(chapter, part):
    # Two distinct single-line fragments. Each fits, but together they exceed
    # the current LibreTranslate request budget of 2,000 UTF-16 units.
    return f"sample-{chapter}-{part}-" + ("a" if part == 1 else "b") * 1200


def answer(chapter, part):
    return f"reponse-{chapter}-{part}"


class Request(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        fixture = self.server
        size = int(self.headers["Content-Length"])
        guard(self.path == "/translate" and 0 < size <= 8192
              and not self.headers.get("Authorization") and not self.headers.get("Cookie"),
              "providerRequest")
        payload = json.loads(self.rfile.read(size))
        chapter, part, interrupt = fixture.expected
        guard(payload == {"q": [fragment(chapter, part)], "source": "auto",
                          "target": "fr", "format": "text"}, "providerSequence")
        fixture.seen = True
        fixture.lab.report["providerRequests"] += 1
        if interrupt:
            # The request arrived. No response reaches the original caller.
            interrupt()
            return
        response = json.dumps({"translatedText": [answer(chapter, part)]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(response)))
        self.end_headers()
        self.wfile.write(response)


class Provider(TCPServer):
    def __init__(self, lab):
        self.lab = lab
        super().__init__(("127.0.0.1", 0), Request)

    def get_request(self):
        sock, client = super().get_request()
        sock.settimeout(self.lab.budget(3))
        return sock, client

    def handle_error(self, *_):
        raise  # Never log a traceback containing socket details.

    def exchange(self, chapter, part, interrupt=None):
        self.expected = (chapter, part, interrupt)
        self.seen = False
        self.timeout = self.lab.budget()
        self.handle_request()
        guard(self.seen, "providerTimeout")

    def quiet(self):
        guard(not select.select([self], [], [], 0)[0], "unexpectedRequest")


def seed(lab, provider, count):
    chapters = [{"title": f"Part {i}", "text": fragment(i, 1) + "\n" + fragment(i, 2)}
                for i in range(1, count + 1)]
    book = lab.rpc("save_book", title="Synthetic", author="Rehearsal", chapters=chapters)
    guard(book["id"] == 1, "seed")
    endpoint = f"http://127.0.0.1:{provider.server_address[1]}"
    settings = lab.rpc("reading_server_set", revision=lab.rpc("reading_rules_revision"),
                       server={"provider": "libreTranslate", "endpoint": endpoint,
                               "source": "auto", "target": "fr", "model": "", "prompt": ""})
    guard(settings["server"]["endpoint"] == endpoint + "/translate", "destination")


def checkpoint(queue, chapter, status, identity=None):
    rows = [r for r in queue["items"] if r["bookId"] == 1 and r["chapter"] == chapter]
    guard(not queue["paused"] and queue["nextOffset"] is None and len(rows) == 1, "queue")
    row = rows[0]
    guard(re.fullmatch("[0-9a-f]{32}", row["id"])
          and (identity is None or identity == row["id"]), "jobIdentity")
    guard((row["status"], row["done"], row["total"], row["saved"])
          == (status, 1, 2, False), "checkpoint")
    return row


def verify(lab, count, chapter, fraction, saved):
    result = lab.call("database", "verify")
    counts = result["counts"]
    guard(result["status"] == "healthy" and counts["books"] == 1
          and counts["chapters"] == counts["downloadedChapters"] == count, "integrity")
    latest = lab.call("book", "progress", "1")
    guard(latest["chapter"] == chapter and latest["progress"] == fraction, "progress")
    entries = lab.call("translation", "list", "--book", "1")["items"]
    guard(len(entries) == saved and {e["chapter"] for e in entries} == set(range(1, saved + 1)),
          "savedSet")
    queue = lab.call("translation", "queue")
    completed = [item for item in queue["items"] if item["status"] == "completed"]
    guard(queue["total"] == len(queue["items"]) == chapter
          and not queue["paused"] and queue["nextOffset"] is None
          and {item["chapter"] for item in completed} == set(range(1, saved + 1))
          and all(item["done"] == item["total"] == 2 and item["saved"] for item in completed),
          "durableQueue")
    lab.report["integrityChecks"] += 1
    lab.usage()


def retry(lab, provider, chapter, identity, issue):
    provider.quiet()
    queue = lab.call("translation", "queue")
    row = checkpoint(queue, chapter, "failed", identity)
    guard(row["issue"] == issue, "retryReason")
    # Explicit retry only, after the original host stopped for interrupted jobs.
    with lab.command("translation", "retry", "--id", identity, "--target", "fr",
                     "--yes", "--consent") as child:
        provider.exchange(chapter, 2)
        task = lab.result(child)
    guard(task["id"] == identity and task["done"] == task["total"] == 2
          and task["saved"] and task["status"] == "completed", "completion")
    saved = lab.rpc("translation_get", bookId=1, chapterIndex=chapter - 1, matching=True)
    guard(saved["text"] == answer(chapter, 1) + "\n" + answer(chapter, 2), "assembly")
    lab.report["completed"] += 1
    lab.usage()


def exercise(lab, provider, options):
    count = options.rounds * options.jobs
    fraction = options.reads / 64
    report = lab.report
    chapter = 0
    pending = None
    for _ in range(options.rounds):
        with lab.server():
            if pending is None:
                seed(lab, provider, count)
            else:
                retry(lab, provider, chapter, pending, "interrupted")
            samples = [resident_bytes(lab.child)]
            for step in range(options.jobs):
                chapter += 1
                stop = step + 1 == options.jobs
                identity = None

                def during_read():
                    nonlocal identity
                    item = checkpoint(lab.call("translation", "queue"), chapter, "running")
                    identity = item["id"]
                    for n in range(1, options.reads + 1):
                        page = lab.call("book", "read", "1", "--chapter", str(chapter),
                                        "--limit", "32")
                        guard(page["text"] == fragment(chapter, 1)[:32], "chapter")
                        lab.call("book", "progress", "1", "--chapter", str(chapter),
                                 "--progress", str(n / 64))
                        report["readWritePairs"] += 1
                    checkpoint(lab.call("translation", "queue"), chapter, "running", identity)
                    samples.append(resident_bytes(lab.child))
                    if stop:
                        lab.interrupt()
                    else:
                        report["droppedReplies"] += 1

                with lab.command("translate", "--book", "1", "--chapter", str(chapter),
                                 "--target", "fr", "--consent") as translating:
                    provider.exchange(chapter, 1)
                    provider.exchange(chapter, 2, during_read)
                    error = lab.result(translating, failed=True)
                guard(error["code"] == "unavailable", "interruption")
                if stop:
                    pending = identity
                else:
                    retry(lab, provider, chapter, identity, "unavailable")
            report["serverRssBytes"].append(samples)
        # Reopen through distinct, exclusive local CLI processes before restarting.
        verify(lab, count, chapter, fraction, chapter - 1)
        checkpoint(lab.call("translation", "queue"), chapter, "failed", pending)
    with lab.server():
        retry(lab, provider, chapter, pending, "interrupted")
        verify(lab, count, chapter, fraction, count)
    verify(lab, count, chapter, fraction, count)
    provider.quiet()
    guard(report["providerRequests"] == 3 * count and report["completed"] == count, "requests")


class Options(argparse.ArgumentParser):
    def error(self, message):
        raise CheckFailed("arguments")


def main(argv, *, root=ROOT):
    start = time.monotonic()
    report = dict(version=1, ok=False, serverStarts=0, forcedStops=0, droppedReplies=0,
                  unexpectedServerExits=0, providerRequests=0, readWritePairs=0,
                  integrityChecks=0, completed=0, serverRssBytes=[])
    try:
        parser = Options(description=__doc__, allow_abbrev=False)
        parser.add_argument("--target", default="engine")
        parser.add_argument("--release", action="store_true")
        parser.add_argument("--rounds", default=2, type=int)
        parser.add_argument("--jobs", default=3, type=int)
        parser.add_argument("--reads", default=2, type=int)
        parser.add_argument("--seconds", default=90, type=int)
        args = parser.parse_args(argv)
        guard(1 <= args.rounds <= 8 and 2 <= args.jobs <= 16 and 1 <= args.reads <= 16
              and 10 <= args.seconds <= 1200, "arguments")
        binaries = programs(root, args.target, args.release)
        report.update(rounds=args.rounds, jobsPerRound=args.jobs, readsPerJob=args.reads,
                      budgetSeconds=args.seconds, books=1,
                      chapters=args.rounds * args.jobs, build="release" if args.release else "debug")
        home = directory(root, ".local", "stability")
        with tempfile.TemporaryDirectory(prefix="run-", dir=home) as work:
            lab = Lab(Path(work), binaries, args.seconds, report)
            with Provider(lab) as provider:
                exercise(lab, provider, args)
        report["ok"] = True
    except CheckFailed as error:
        report["failure"] = str(error)
    except (TimeoutError, subprocess.TimeoutExpired):
        report["failure"] = "timeout"
    except KeyboardInterrupt:
        report["failure"] = "interrupted"
    except Exception:
        report["failure"] = "fixture"
    report["elapsedMs"] = round((time.monotonic() - start) * 1000)
    print(json.dumps(report, separators=(",", ":"), sort_keys=True))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
