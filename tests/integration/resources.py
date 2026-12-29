#!/usr/bin/env python3
"""Fails if baremTTY uses more memory, files, threads or CPU time than it should.

usage: resources.py [--report] [--minutes=N] PATH_TO_BAREMTTY

Runs the terminal in a private sway, lets a program put it under load, and looks at the process from
outside after each step. The limits are about a third above what 0.3.0 needs, so they catch
mistakes and not noise. The first round leaves holes in the heap, because long lines of the history
are replaced by short ones. From the second round on nothing may be added: that would be a leak.
A picture of the same screen after each round must not change either.

--report prints the numbers without judging them. --minutes repeats the load for that long, with
other random sequences and sizes in every round.
"""
import json
import os
import random
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path[:0] = [str(ROOT / "benchmarks"), str(ROOT / "tests" / "integration")]

MIB = 1024  # memory_of() counts in KiB


# ---- Inside of the terminal ----

def lines(rng):
    """10 MB of colored text, enough to fill the history several times."""
    words = ["error", "warning", "src/main.c", "0x7ffe", "linking", "ok", "terminal"]
    block = "".join("".join(f"\x1b[38;5;{rng.randrange(256)}m{rng.choice(words)} " for _ in range(12)) + "\x1b[m\r\n" for _ in range(1000))
    return [block] * (10_000_000 // len(block))


def characters(rng):
    """More different characters, clusters and links than the caches may keep."""
    parts = []
    for start in range(0x4E00, 0x4E00 + 12_000, 40):
        parts.append("".join(chr(start + i) for i in range(40)) + "\r\n")
    for i in range(40_000):
        parts.append(chr(0x61 + i % 26) + chr(0x300 + i // 26 % 0x70) + chr(0x300 + i // 2912 % 0x70))
        if i % 60 == 59:
            parts.append("\r\n")
    for i in range(6_000):
        parts.append(f"\x1b]8;;https://example.com/{i}\x1b\\link {i}\x1b]8;;\x1b\\\r\n")
    return parts


def sequences(rng):
    """Strings without an end, large parameters, titles, stacks and modes."""
    parts = ["\x1b]2;" + "x" * 1_000_000 + "\x07", "\x1bP" + "y" * 1_000_000 + "\x1b\\", "\x1b[" + "9;" * 100_000 + "m"]
    parts += ["\x1b[>1u"] * 10_000 + ["\x1b[<1u"] * 10_000 + ["\x1b[22;0t"] * 10_000 + ["\x1b[?1049h", "\x1b[?1049l"] * 1_000
    parts += ["\x1b]52;c;" + "QUJD" * 100_000 + "\x07", "\x1bc"]
    return parts


def alternate(rng):
    """In and out of full-screen programs."""
    return ["\x1b[?1049h\x1b[2J\x1b[H" + "".join(f"\x1b[{row}H\x1b[4{row % 8}m row {row} \x1b[K" for row in range(1, 40)) + "\x1b[m\x1b[?1049l"] * 2_000


def noise(rng):
    """Random control sequences, with many mistakes in them."""
    pieces = ["\x1b[", "\x1b]", "\x1bP", "\x1b", "\x1b\\", "\x07", "?", ">", "=", "$", " ", ";", ":", "\r", "\n", "\t", "\b", "e\u0301", "世", "👩\u200d🚀", "\x9b", "abc"]
    pieces += [str(n) for n in (0, 1, 2, 5, 7, 38, 48, 1000, 65536, 2**31, 2**64)] + [chr(c) for c in range(0x40, 0x7F)]
    parts = ["".join(rng.choice(pieces) for _ in range(2_000)) for _ in range(500)]
    # Modes that would change what the rest of the test sees, and the end of an unfinished string.
    return parts + ["\x18\x1b\\\x1bc"]


def picture(rng):
    """The same every time, with a history of the same length: it shows in the scroll bar."""
    return ["\x1bc\x1b[3J\x1b[?25l" + "\r\n" * 300 + "\x1b[2J"] + [f"\x1b[{row};{row}H\x1b[3{row % 8};4{(row + 3) % 8}mrow {row} é 世界 👍🏽 ─┼─ \x1b[4:3mcurly\x1b[m" for row in range(1, 30)]


def images(rng):
    """More pixels than the terminal keeps, shown at many sizes."""
    import base64
    import zlib
    for i in range(80):
        width, height = 1500, 800
        color = bytes(rng.randrange(256) for _ in range(3))
        data = base64.b64encode(zlib.compress(color * (width * height), 1)).decode()
        yield f"\x1b_Ga=T,q=2,f=24,o=z,s={width},v={height},c={rng.randrange(20, 200)},r={rng.randrange(5, 50)};{data}\x1b\\\r\n"


def long_lines(_):
    yield from ("x" * 200 + "\r\n" for _ in range(11_000))


def no_history(_):
    yield "\x1b[H\x1b[2J\x1b[3J"


def no_images(rng):
    return ["\x1b_Ga=d,d=A\x1b\\\x1b[2J\x1b[3J\x1b[H"]


def swallow():
    """Reads what is pasted."""
    os.write(1, b"\x1b[?2004h\x1b]2;ready\x07")
    data = b""
    while not data.endswith(b"\x1b[201~"):
        data += os.read(0, 65536)
    os.write(1, b"\x1b[?2004l")
    if len(data) != 1_000_000 + 12:
        raise SystemExit(f"{len(data)} bytes pasted")


def child(directory):
    import termios
    import tty

    before = termios.tcgetattr(0)
    tty.setraw(0)
    while True:
        command, _, seed = (directory / "command").open().read().strip().partition(" ")
        if command == "quit":
            break
        if command == "swallow":
            swallow()
            (directory / "done").write_text("")
            continue
        for part in globals()[command](random.Random(int(seed or 1))):
            data = part.encode()
            while data:
                data = data[os.write(1, data):]
        # The noise asks questions too, whose answers come first.
        os.write(1, b"\x1b[5;7H\x1b[6n")
        answer = b""
        while not answer.endswith(b"\x1b[5;7R"):
            answer += os.read(0, 65536)
        (directory / "done").write_text("")
    termios.tcsetattr(0, termios.TCSANOW, before)


# ---- Outside ----

def main():
    from session import Session, children_of, cpu_seconds, memory_of, wakeups
    from virtual_keyboard import VirtualKeyboard

    report = "--report" in sys.argv
    terminal = os.path.abspath([a for a in sys.argv[1:] if not a.startswith("--")][0])
    minutes = sum(float(a.split("=")[1]) for a in sys.argv[1:] if a.startswith("--minutes="))
    failures = []

    def check(what, value, limit, unit=""):
        good = value <= limit
        if not good:
            failures.append(what)
        print(f"{'     ' if report else 'ok   ' if good else 'FAIL '}{what:52} {value:10.2f} {unit:4}" + ("" if report else f" (limit {limit:g})"))

    with Session(1920, 1200, 60, software=True) as session:
        command, done = session.directory / "command", session.directory / "done"
        os.mkfifo(command)
        keyboard = VirtualKeyboard("us", session.environment)
        # Of further tabs: a full history, and the end at Ctrl+D.
        shell = session.directory / "shell"
        shell.write_text("#!/bin/sh\nseq -f 'line %0100.f' 12000\nread _\n")
        shell.chmod(0o700)
        process = session.start([terminal, "--no-config", "--diagnostics", f"--set=shell.program={shell}", "-e", sys.executable, "-I", __file__, "--child", str(session.directory)],
                                stderr=open(session.directory / "messages", "w"))
        pid = process.pid

        def tell(text):
            done.unlink(missing_ok=True)
            command.write_text(text + "\n")
            if text not in ("quit", "swallow"):
                session.wait_until(lambda: done.exists() or process.poll() is not None, f"no answer to {text}", 30)
                if process.poll() is not None:
                    raise SystemExit(f"FAIL: the terminal ended during {text}")
                time.sleep(0.2)

        def finished():
            session.wait_until(lambda: done.exists() or process.poll() is not None, "no answer", 30)

        def keys(*names):
            for name in names:
                keyboard.key(name, 1)
            for name in reversed(names):
                keyboard.key(name, 0)
            time.sleep(0.02)

        def zoom():
            for name in ["equal"] * 12 + ["minus"] * 20 + ["equal"] * 5 + ["0"]:
                keys("leftctrl", name)
            time.sleep(0.2)

        def paste():
            owner = session.start(["wl-copy", "--foreground"], stdin=subprocess.PIPE, stderr=subprocess.DEVNULL)
            owner.stdin.write(b"0123456789" * 100_000)
            owner.stdin.close()
            time.sleep(0.2)
            tell("swallow")
            time.sleep(0.2)
            keys("leftctrl", "leftshift", "v")
            finished()
            owner.terminate()
            owner.wait()

        def starts():
            """Ten more windows, which end on their own."""
            for _ in range(10):
                other = session.start([terminal, "--no-config", "-e", "sh", "-c", "printf 'x%.0s' $(seq 100)"], stderr=subprocess.DEVNULL)
                if other.wait(5) != 0:
                    failures.append(f"a window ended with {other.returncode}")

        def tabs():
            """Three more tabs, closed again."""
            for _ in range(3):
                keys("leftctrl", "leftshift", "t")
                time.sleep(0.2)
            for _ in range(3):
                keys("leftctrl", "d")
                time.sleep(0.1)

        def panes():
            """Three more shells in panes, closed again."""
            for key in "oeo":
                keys("leftctrl", "leftshift", key)
                time.sleep(0.2)
            for _ in range(3):
                keys("leftctrl", "d")
                time.sleep(0.1)

        def screenshot():
            tell("picture")
            return subprocess.run(["grim", "-t", "ppm", "-"], env=session.environment, capture_output=True, check=True).stdout

        def resizes(seed=1):
            rng = random.Random(seed)
            session.message('[app_id="baremtty"] floating enable')
            for _ in range(60):
                session.message(f'[app_id="baremtty"] resize set {rng.randint(100, 1900)} {rng.randint(100, 1100)}')
                time.sleep(0.01)
            session.message('[app_id="baremtty"] floating disable')
            time.sleep(0.3)

        session.wait_until(lambda: '"baremtty"' in session.message("-t", "get_tree"), "no window")
        time.sleep(0.5)
        start = memory_of(pid)
        check("memory of its own after the start", start["private"] / MIB, 18, "MiB")
        check("resident memory after the start", start["rss"] / MIB, 30, "MiB")
        check("threads", start["threads"], 1)
        check("open files after the start", start["descriptors"], 8)

        cycles = []
        pictures = []
        started = time.monotonic()
        while len(cycles) < 3 or time.monotonic() < started + minutes * 60:
            cycle = {}
            seed = len(cycles) + 1 if minutes else 1
            for step, load in {
                "lines": lambda: tell(f"lines {seed}"), "characters": lambda: tell("characters"), "sequences": lambda: tell("sequences"),
                "alternate": lambda: tell("alternate"), "noise": lambda: tell(f"noise {seed}"), "zoom": zoom, "paste": paste,
                "tabs": tabs, "panes": panes, "resizes": lambda: resizes(seed),
            }.items():
                load()
                cycle[step] = memory_of(pid)
            starts()
            pictures.append(screenshot())
            cycles.append(cycle)
            if minutes:
                print(f"round {len(cycles)} after {time.monotonic() - started:4.0f} s: {cycle['resizes']['private'] / MIB:.1f} MiB, {cycle['resizes']['anonymous'] / MIB:.1f} without frames, {cycle['resizes']['descriptors']} files", flush=True)
            if cycle["resizes"]["private"] > 300 * MIB:
                raise SystemExit("FAIL: far too much memory")
        check("pictures that differ from the first one", sum(p != pictures[0] for p in pictures), 0)
        check("children that nobody has waited for", sum(Path(f"/proc/{c}/stat").read_text().rsplit(")")[-1].split()[0] == "Z" for c in children_of(pid)), 0)
        limits = dict.fromkeys(cycles[0], 60)
        for step, limit in limits.items():
            check(f"memory of its own after {step}, at most", max(c[step]["private"] for c in cycles) / MIB, limit, "MiB")
        for step in limits:
            # Without the buffers of the frames, of which there are two or three. The highest of the first rounds
            # against the lowest of the last ones: a leak lifts all of them.
            early = max(c[step]["anonymous"] for c in cycles[1:max(2, len(cycles) // 4)])
            late = min(c[step]["anonymous"] for c in cycles[-max(1, len(cycles) // 4):])
            check(f"  growth after {step} since the second round", max(0, late - early) / MIB, 4, "MiB")
        check("most resident memory ever", cycles[-1]["resizes"]["peak_rss"] / MIB, 140, "MiB")
        check("memory moved to swap", cycles[-1]["resizes"]["swap"] / MIB, 0, "MiB")
        check("open files at the end", cycles[-1]["resizes"]["descriptors"], start["descriptors"])
        check("threads at the end", cycles[-1]["resizes"]["threads"], 1)

        # Only lines that are as long as this need as much memory. It goes back to the system with them.
        tell("long_lines")
        check("memory of its own with a history of long lines, at most", memory_of(pid)["private"] / MIB, 80, "MiB")
        tell("no_history")
        check("memory of its own without it, at most", memory_of(pid)["private"] / MIB, 40, "MiB")

        # Images scroll the screen, so the history has to be full before.
        tell("lines 1")
        shown, removed = [], []
        for _ in range(3):
            tell("images")
            shown.append(memory_of(pid)["private"] / MIB)
            tell("no_images")
            removed.append(memory_of(pid)["private"] / MIB)
        # 256 MiB of images, 80 MiB of them scaled, and what was there before.
        check("memory of its own with too many images, at most", max(shown), 450, "MiB")
        check("memory of its own without them again, at most", max(removed), 40, "MiB")
        check("  growth since the first time", max(0, removed[-1] - removed[0]), 4, "MiB")

        # The cursor may still blink for ten seconds with other settings. By default it does not.
        time.sleep(1)
        cpu, woken = cpu_seconds(pid), wakeups(pid)
        time.sleep(4)
        check("CPU time in 4 s without anything to do", (cpu_seconds(pid) - cpu) * 1000, 1, "ms")
        check("wakeups in this time", wakeups(pid) - woken, 2)
        tell("quit")
        process.wait(5)
        check("exit status", process.returncode, 0)
        if report:
            print(json.dumps(cycles))
        del keyboard
    if failures and not report:
        raise SystemExit(f"FAIL: {', '.join(failures)}")


if len(sys.argv) > 2 and sys.argv[1] == "--child":
    child(Path(sys.argv[2]))
else:
    main()
