#!/usr/bin/env python3
"""Measures how fast baremTTY answers keys and how evenly it draws frames.

usage: frames.py latency|pacing|idle [OPTION...]

  --terminal=PATH      the executable, build/release/baremtty by default
  --refresh=HZ,...     refresh rates of the simulated screen (60,120,144,165,240)
  --size=WxH,...       sizes of the screen, which the window fills (1920x1200)
  --keys=N             keys per combination for latency (200)
  --echo=kernel|cat|load|pane
                       who answers a key: the line discipline of the pseudoterminal, a program, or
                       the line discipline while a program writes a line per millisecond, or while one
                       in another pane writes without a pause
  --workloads=NAME,... for pacing, see workload.py, and `resize` and `typing` (all but flood)
  --seconds=N          per combination for pacing and idle (3 and 30)
  --live               use the screen and compositor of this session instead of a simulated screen.
                       For latency you have to type yourself, and close the window at the end
  --no-frame-log       for versions before 0.3.0, which only report the time to draw a frame
  --software           let sway composite on the CPU
  --json=FILE          write all results, with every single value

Without --live everything runs in a private sway without a screen. Its times of presentation are
those of a timer. They show whether the terminal keeps up with a rate, not that a real screen
shows the frames in time. See docs/benchmarks.md.
"""
import csv
import json
import math
import os
import random
import re
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path[:0] = [str(ROOT / "benchmarks"), str(ROOT / "tests" / "integration")]
from session import Session, cpu_seconds, memory_of, system, wakeups  # noqa: E402

WORKLOAD = str(Path(__file__).with_name("workload.py"))
PACING = ["scroll", "fullscreen", "cursor", "partial", "colored", "unicode", "resize", "typing"]
WARMUP = 0.5
ECHO = {
    "kernel": "stty raw echo; exec sleep 600",
    "cat": "stty raw -echo; exec cat",
    "load": "stty raw echo; exec python3 -I '{}' scroll 600 </dev/null".format(WORKLOAD),
    "pane": "stty raw echo; exec sleep 600",
}
# From one point in the life of a key to the next.
STAGES = [
    ("delivery", "sent", "received"),
    ("encode, write", "received", "written"),
    ("program", "written", "answered"),
    ("interpret", "answered", "interpreted"),
    ("wait", "interpreted", "drawing"),
    ("draw", "drawing", "drawn"),
    ("commit", "drawn", "committed"),
    ("present", "committed", "presented"),
]


def summary(values):
    if not values:
        return None
    ordered = sorted(values)

    def percentile(p):
        return ordered[min(len(ordered) - 1, math.ceil(p / 100 * len(ordered)) - 1)]

    return {"n": len(ordered), "min": ordered[0], "median": statistics.median(ordered), "mean": statistics.fmean(ordered),
            "p95": percentile(95), "p99": percentile(99), "max": ordered[-1]}


def show(name, values, width=22):
    s = summary(values)
    if s:
        print(f"  {name:{width}}" + " ".join(f"{s[k]:8.3f}" for k in ("min", "median", "mean", "p95", "p99", "max")) + f" {s['n']:7}")
    else:
        print(f"  {name:{width}} no data")
    return s


def header(width=22):
    print(f"  {'ms':{width}}" + " ".join(f"{k:>8}" for k in ("min", "median", "mean", "p95", "p99", "max")) + f" {'samples':>7}")


class Live:
    """The session of the user, for measurements on a real screen."""

    def __init__(self, *_, **__):
        self.environment = dict(os.environ)
        self.temporary = tempfile.TemporaryDirectory(prefix="frames.")
        self.directory = Path(self.temporary.name)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.temporary.cleanup()

    def start(self, command, **options):
        return subprocess.Popen(command, env=self.environment, **options)


class Run:
    """One window from start to end, with the log of its frames."""

    def __init__(self, options, session, command, extra=()):
        self.log = session.directory / "frames.csv"
        self.messages = session.directory / "messages"
        self.log.unlink(missing_ok=True)
        settings = ["--no-config", f"--frame-log={self.log}", *extra] if options["frame-log"] else []
        with open(self.messages, "w") as messages:
            self.process = session.start([options["terminal"], "--diagnostics", *settings, "-e", *command], stdout=subprocess.DEVNULL, stderr=messages)
        self.session = session
        if not options["live"]:
            session.wait_until(lambda: '"baremtty"' in session.message("-t", "get_tree") or self.process.poll() is not None, "no window")

    def finish(self, seconds):
        self.process.wait(seconds)
        frames = []
        if self.log.exists():
            with open(self.log) as file:
                frames = [{name: int(value) for name, value in row.items()} for row in csv.DictReader(file)]
        reports = {}
        for line in self.messages.read_text().splitlines():
            if match := re.match(r"([a-z_]+)(?:_us)?[= ](.*)", line):
                reports[match[1]] = match[2]
        return frames, reports


def type_keys(session, count, sent, low=0.020, high=0.060):
    """Types letters at irregular times, so that they fall into every phase of a frame."""
    from virtual_keyboard import VirtualKeyboard

    keyboard = VirtualKeyboard("us", session.environment)
    time.sleep(0.4)
    rng = random.Random(2)
    for i in range(count):
        letter = "abcdefghijklmnopqrstuvwxyz"[i % 26]
        sent.append(time.monotonic_ns())
        keyboard.key(letter, 1)
        time.sleep(0.003)
        keyboard.key(letter, 0)
        time.sleep(rng.uniform(low, high))


def divide(session):
    """Opens a pane at the right side, and goes back to the first one."""
    from virtual_keyboard import VirtualKeyboard

    keyboard = VirtualKeyboard("us", session.environment)
    time.sleep(0.4)
    for name in ("o", "left"):
        for key in ("leftctrl", "leftshift", name):
            keyboard.key(key, 1)
        for key in (name, "leftshift", "leftctrl"):
            keyboard.key(key, 0)
        time.sleep(0.5)


def latency(options):
    results = []
    for size in options["size"]:
        for refresh in [None] if options["live"] else options["refresh"]:
            with (Live if options["live"] else Session)(*size, refresh or 60, options["software"]) as session:
                extra = []
                if options["echo"] == "pane":
                    flood = session.directory / "flood"
                    flood.write_text(f"#!/bin/sh\nexec python3 -I '{WORKLOAD}' flood 600\n")
                    flood.chmod(0o700)
                    extra = [f"--set=shell.program={flood}"]
                run = Run(options, session, ["sh", "-c", ECHO[options["echo"]]], extra)
                if extra:
                    divide(session)
                sent = []
                if options["live"]:
                    print("Type into the new window for a while, then close it.")
                    frames, _ = run.finish(None)
                else:
                    time.sleep(0.5)
                    type_keys(session, options["keys"], sent)
                    time.sleep(0.2)
                    for _ in range(2 if extra else 1):  # with several programs the first time only asks
                        session.message('[app_id="baremtty"] kill')
                        time.sleep(0.2)
                    frames, _ = run.finish(5)
            keys = [frame for frame in frames if frame["received"]]
            for frame in keys:
                before = [t for t in sent if t <= frame["received"]]
                frame["sent"] = before[-1] if before else 0
            screen = f"at {refresh} Hz, " if refresh else f"at {1e9 / max(frames[-2]['refresh'], 1):.0f} Hz (reported), " if len(frames) > 2 else ""
            print(f"\nLatency {screen}{size[0]}x{size[1]}, echo by {options['echo']}: {len(sent) or len(keys)} keys, {len(keys)} frames with an answer")
            header()
            values = {}
            for name, start, end in STAGES:
                times = [(f[end] - f[start]) / 1e6 for f in keys if f[start] > 0 and f[end] > 0]
                if times or start != "sent":
                    values[name] = times
                    show(name, times)
            values["terminal"] = [((f["committed"] - f["received"]) - (f["answered"] - f["written"])) / 1e6 for f in keys if f["committed"]]
            show("terminal, all stages", values["terminal"])
            start = "received" if options["live"] else "sent"
            values["total"] = [(f["presented"] - f[start]) / 1e6 for f in keys if f["presented"] > 0 and f[start]]
            show(f"{start} to presented", values["total"])
            results.append({"refresh": refresh, "size": size, "echo": options["echo"], "keys": len(sent), "ms": values,
                            "summary": {name: summary(v) for name, v in values.items()}})
    return results


def resize_storm(session, size, end):
    rng = random.Random(3)
    session.message('[app_id="baremtty"] floating enable')
    count, started = 0, time.monotonic()
    while time.monotonic() < end:
        session.message(f'[app_id="baremtty"] resize set {rng.randint(300, size[0])} {rng.randint(200, size[1])}')
        count += 1
        # As often as a mouse at 250 Hz would do it. swaymsg itself takes a part of that.
        time.sleep(max(0, started + count * 0.004 - time.monotonic()))
    return count


def pacing(options):
    results = []
    print(f"{'':11} {'':9} {'':>4}  {'draw, ms':^31}  {'budget':>7}  {'between frames, ms':^31} {'missed':>7} {'gone':>5} {'CPU':>5} {'RSS':>5} {'cache':>6}")
    print(f"{'':11} {'size':9} {'Hz':>4}  {'median':>7} {'p95':>7} {'p99':>7} {'max':>7}  {'exceeded':>7} {'median':>7} {'p95':>7} {'p99':>7} {'max':>7} {'frames':>7} {'':>5} {'%':>5} {'MiB':>5} {'misses':>6}")
    for size in options["size"]:
        for refresh in [None] if options["live"] else options["refresh"]:
            for name in options["workloads"]:
                if options["live"] and name in ("resize", "typing"):
                    continue
                seconds = options["seconds"] or 3
                with (Live if options["live"] else Session)(*size, refresh or 60, options["software"]) as session:
                    program = {"resize": "scroll", "typing": "scroll"}.get(name, name)
                    run = Run(options, session, [sys.executable, "-I", WORKLOAD, program, str(seconds + WARMUP + 0.5)])
                    pid = run.process.pid
                    begin = time.monotonic() + WARMUP
                    helper = None
                    if name == "resize":
                        helper = threading.Thread(target=resize_storm, args=(session, size, begin + seconds))
                    if name == "typing":
                        helper = threading.Thread(target=type_keys, args=(session, int(seconds / 0.045), []))
                    if helper:
                        helper.start()
                    time.sleep(WARMUP)
                    cpu, started = cpu_seconds(pid), time.monotonic()
                    time.sleep(seconds - 0.2)
                    cpu = (cpu_seconds(pid) - cpu) / (time.monotonic() - started)
                    memory = memory_of(pid)
                    if helper:
                        helper.join()
                    frames, reports = run.finish(10)
                if not frames:
                    print(f"{name:11} {reports.get('render_us', reports.get('render', 'no report'))} CPU {cpu * 100:.0f} %")
                    results.append({"workload": name, "refresh": refresh, "size": size, "cpu": cpu, "memory": memory, "reports": reports})
                    continue
                frames = [f for f in frames if begin * 1e9 <= f["drawing"] <= (begin + seconds) * 1e9]
                # The timer of a headless output counts whole milliseconds, so 240 Hz are 250.
                period = 1000 // refresh if refresh else next(f["refresh"] for f in frames if f["refresh"]) / 1e6
                draw = [(f["drawn"] - f["drawing"]) / 1e6 for f in frames]
                shown = [f["presented"] / 1e6 for f in frames if f["presented"] > 0]
                between = [b - a for a, b in zip(shown, shown[1:])]
                missed = sum(max(0, round(t / period) - 1) for t in between)
                gone = sum(f["presented"] < 0 for f in frames)
                d = summary(draw)
                b = summary(between) or dict.fromkeys(("median", "p95", "p99", "max"), math.nan)
                late = sum(t > period for t in draw)
                hits, misses = int(reports.get("glyph_cache_hits", 0)), int(reports.get("glyph_cache_misses", 0))
                print(f"{name:11} {size[0]:>4}x{size[1]:<4} {refresh or round(1000 / period):>4}  {d['median']:7.3f} {d['p95']:7.3f} {d['p99']:7.3f} {d['max']:7.3f}  {late:>7} "
                      f"{b['median']:8.3f} {b['p95']:7.3f} {b['p99']:7.3f} {b['max']:7.3f} {missed:>3}/{len(frames):<4} {gone:>4} {cpu * 100:5.1f} {memory['rss'] / 1024:5.0f} {misses:>6}", flush=True)
                results.append({"workload": name, "refresh": refresh, "size": size, "period_ms": period, "missed": missed, "discarded": gone, "over_budget": late, "cpu": cpu,
                                "memory": memory, "cache_hits": hits, "cache_misses": misses, "draw": d, "between": b if between else None, "draw_ms": draw, "between_ms": between, "reports": reports})
    return results


def window_of(session, pid):
    """What sway knows about the window of a process."""
    pending = [json.loads(session.message("-t", "get_tree"))]
    while pending:
        node = pending.pop()
        if node.get("pid") == pid and node.get("app_id"):
            return node
        pending += node["nodes"] + node["floating_nodes"]
    raise RuntimeError("the window is gone")


def idle(options):
    """
    Four windows at the same time in sessions of their own, since they have nothing to do. The program
    in them, which is not measured, sleeps. The blinking cursor rests after ten seconds, so the rate
    for that window is an average of both phases.
    """
    seconds = options["seconds"] or 30
    from virtual_keyboard import VirtualKeyboard

    states = ["focused", "blinking", "unfocused", "hidden"]
    sessions, runs, results, keyboards = {}, {}, [], []
    try:
        for state in states:
            session = sessions[state] = Session(*options["size"][0], options["refresh"][-1], options["software"])
            extra = ["--set=cursor.blink=true"] if state == "blinking" else []
            runs[state] = Run(options, session, [sys.executable, "-I", WORKLOAD, "quiet", str(seconds + 20)], extra)
            # Without a keyboard nothing has the focus.
            keyboards.append(VirtualKeyboard("us", session.environment))
            if state == "unfocused":
                # Another window next to it has the focus.
                session.start([options["terminal"], "-e", "sleep", str(seconds + 20)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                session.wait_until(lambda: session.message("-t", "get_tree").count('"app_id": "baremtty"') == 2, "no second window")
            if state == "hidden":
                session.message("workspace 2")
        for state, session in sessions.items():
            print(f"{state}: focused={'true' if window_of(session, runs[state].process.pid)['focused'] else 'false'} visible={window_of(session, runs[state].process.pid)['visible']}")
        time.sleep(3)
        before = {s: (cpu_seconds(r.process.pid), wakeups(r.process.pid), time.monotonic()) for s, r in runs.items()}
        time.sleep(seconds)
        print(f"Idle for {seconds:.0f} s, screen at {options['refresh'][-1]} Hz")
        print(f"{'':10} {'CPU ms/s':>9} {'wakeups/s':>10} {'RSS MiB':>8} {'PSS MiB':>8} {'threads':>8} {'files':>6}")
        for state, run in runs.items():
            cpu, woken, start = before[state]
            wall = time.monotonic() - start
            memory = memory_of(run.process.pid)
            entry = {"state": state, "seconds": wall, "cpu_ms_per_s": (cpu_seconds(run.process.pid) - cpu) / wall * 1e3,
                     "wakeups_per_s": (wakeups(run.process.pid) - woken) / wall, "memory": memory}
            results.append(entry)
            print(f"{state:10} {entry['cpu_ms_per_s']:9.4f} {entry['wakeups_per_s']:10.2f} {memory['rss'] / 1024:8.1f} {memory['pss'] / 1024:8.1f} {memory['threads']:8} {memory['descriptors']:6}")
    finally:
        for session in sessions.values():
            session.close()
    return results


def main():
    modes = {"latency": latency, "pacing": pacing, "idle": idle}
    if len(sys.argv) < 2 or sys.argv[1] not in modes:
        raise SystemExit(__doc__)
    options = {"terminal": str(ROOT / "build/release/baremtty"), "refresh": [60, 120, 144, 165, 240], "size": [(1920, 1200)], "keys": 200, "echo": "kernel",
               "workloads": PACING, "seconds": 0, "live": False, "frame-log": True, "software": False, "json": None}
    for argument in sys.argv[2:]:
        name, _, value = argument.removeprefix("--").partition("=")
        match name:
            case "terminal":
                options[name] = os.path.abspath(value)
            case "refresh":
                options[name] = [int(v) for v in value.split(",")]
            case "size":
                options[name] = [tuple(int(n) for n in v.split("x")) for v in value.split(",")]
            case "keys":
                options[name] = int(value)
            case "seconds":
                options[name] = float(value)
            case "workloads":
                options[name] = value.split(",")
            case "echo" if value in ECHO:
                options[name] = value
            case "json":
                options[name] = value
            case "live" | "software":
                options[name] = True
            case "no-frame-log":
                options["frame-log"] = False
            case _:
                raise SystemExit(__doc__)
    results = modes[sys.argv[1]](options)
    if options["json"]:
        record = {"system": system(), "command": sys.argv[1:], "terminal": subprocess.run([options["terminal"], "--version"], capture_output=True, text=True).stdout.strip(),
                  "results": results}
        Path(options["json"]).write_text(json.dumps(record))


main()
