#!/usr/bin/env python3
"""Compares the output throughput of terminal emulators under the same conditions.

usage: compare.py [--repetitions=N] [--megabytes=N] [name=]COMMAND...
       compare.py [--megabytes=N] --write-workloads=DIRECTORY

A command is the part before the program to run, for example "foot" or "alacritty -e". Each
terminal gets a headless sway of its own that composites on the GPU, one after the other, with a
window of 1920x1200 pixels. The percentage after a rate is the largest deviation of a repetition
from the median. See docs/benchmarks.md for the method and its limits.
"""
import json
import os
import random
import shlex
import signal
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
# A message bus without services to start: they would outlive the terminal and use the user's files.
BUS_CONFIG = """<busconfig><type>session</type><listen>unix:dir={directory}</listen>
<policy context="default"><allow send_destination="*" eavesdrop="true"/>
<allow eavesdrop="true"/><allow own="*"/></policy></busconfig>"""
# Ptyxis starts programs through the systemd of the user, which the private session does not have.
SYSTEMD_RUN = """#!/bin/sh
while [ "${1#-}" != "$1" ]; do shift; done
exec "$@"
"""
SWAY_CONFIG = "xwayland disable\noutput HEADLESS-1 resolution 1920x1200@60Hz\ndefault_border none\n"


def workloads(directory, size):
    """The same data for everyone, from a fixed seed."""
    rng = random.Random(1)
    words = ["error", "warning", "src/main.c", "0x7ffe", "linking", "ok", "the", "terminal", "of", "request", "12345", "[done]"]

    def fill(make_line):
        parts, length = [], 0
        while length < size:
            part = make_line().encode()
            parts.append(part)
            length += len(part)
        return b"".join(parts)

    def plain():
        return " ".join(rng.choice(words) for _ in range(rng.randint(1, 20))) + "\r\n"

    def colored():
        return "".join(f"\x1b[{rng.choice([0, 1, 3, 4])};38;5;{rng.randrange(256)}m{rng.choice(words)} " for _ in range(12)) + "\x1b[m\r\n"

    def unicode():
        return "".join(rng.choice("ąćęłńóśźżéüñçßабвгдежαβγδεζ世界你好日本語한국어→✓│─") for _ in range(60)) + "\r\n"

    def screen():
        cells = (
            f"\x1b[{rng.randint(1, 60)};{rng.randint(1, 180)}H\x1b[38;2;{rng.randrange(256)};{rng.randrange(256)};90;48;5;{rng.randrange(256)}m{rng.choice(words)}"
            for _ in range(20)
        )
        return "".join(cells)

    makers = {"plain": plain, "colored": colored, "unicode": unicode, "screen": screen, "short_lines": lambda: "y\r\n"}
    paths = []
    for name, maker in makers.items():
        path = directory / name
        path.write_bytes(fill(maker))
        paths.append(str(path))
    return paths


def memory_of(pid):
    """Proportional set size of a process and its children except for the measurement, in MiB."""
    total = 0
    pending = [pid]
    while pending:
        current = pending.pop()
        try:
            if b"measure.py" in Path(f"/proc/{current}/cmdline").read_bytes():
                if current != pid:
                    continue
            for line in Path(f"/proc/{current}/smaps_rollup").read_text().splitlines():
                if line.startswith("Pss:"):
                    total += int(line.split()[1])
            pending += map(int, Path(f"/proc/{current}/task/{current}/children").read_text().split())
        except (OSError, IndexError):
            pass
    return total / 1024


def cpu_seconds(pid):
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")


def run(command, files, repetitions):
    with tempfile.TemporaryDirectory(prefix="terminals.", ignore_cleanup_errors=True) as name:
        directory = Path(name)
        runtime = directory / "runtime"
        runtime.mkdir(mode=0o700)
        (directory / "config").write_text(SWAY_CONFIG)
        programs = directory / "bin"
        programs.mkdir()
        (programs / "systemd-run").write_text(SYSTEMD_RUN)
        (programs / "systemd-run").chmod(0o700)
        environment = {key: value for key, value in os.environ.items() if key not in ("DISPLAY", "WAYLAND_DISPLAY", "SWAYSOCK", "DBUS_SESSION_BUS_ADDRESS")}
        environment |= {
            "XDG_RUNTIME_DIR": str(runtime),
            # Default settings, whatever the user has configured.
            "XDG_CONFIG_HOME": str(directory / "empty"),
            "XDG_DATA_HOME": str(directory / "empty"),
            "XDG_STATE_HOME": str(directory / "empty"),
            "GSETTINGS_BACKEND": "memory",
            "GIO_USE_VFS": "local",
            "GTK_A11Y": "none",
            "PATH": f"{programs}:{os.environ['PATH']}",
            "WLR_BACKENDS": "headless",
            "WLR_LIBINPUT_NO_DEVICES": "1",
        }
        (directory / "bus").write_text(BUS_CONFIG.format(directory=runtime))
        bus = subprocess.Popen(["dbus-daemon", "--nofork", "--print-address", f"--config-file={directory / 'bus'}"], env=environment, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        environment["DBUS_SESSION_BUS_ADDRESS"] = bus.stdout.readline().strip()
        sway = subprocess.Popen(["sway", "-c", str(directory / "config")], env=environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        terminal = None
        try:
            socket = runtime / "wayland-1"
            deadline = time.time() + 5
            while not socket.exists():
                if time.time() > deadline:
                    raise RuntimeError("sway did not start")
                time.sleep(0.02)
            environment["WAYLAND_DISPLAY"] = "wayland-1"
            result = directory / "result.json"
            started = time.time()
            measure = [sys.executable, "-I", str(HERE / "measure.py"), str(result), repr(started), str(repetitions), *files]
            with open(directory / "log", "w") as log:
                terminal = subprocess.Popen([*command, *measure], env=environment, stdout=log, stderr=log, start_new_session=True)
            while not result.exists():
                if time.time() > started + 20 + 2 * repetitions:
                    raise RuntimeError("no result in time: " + (directory / "log").read_text()[-400:])
                if terminal.poll() is not None and not result.exists():
                    raise RuntimeError("the terminal ended early: " + (directory / "log").read_text()[-400:])
                time.sleep(0.02)
            measured = json.loads(result.read_text())
            measured["memory"] = memory_of(terminal.pid)
            measured["cpu"] = cpu_seconds(terminal.pid)
            return measured
        finally:
            for process in (terminal, sway, bus):
                if process and process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                    try:
                        process.wait(3)
                    except subprocess.TimeoutExpired:
                        process.kill()


def main():
    repetitions, megabytes, commands = 5, 20, []
    for argument in sys.argv[1:]:
        if argument.startswith("--repetitions="):
            repetitions = int(argument.split("=")[1])
        elif argument.startswith("--megabytes="):
            megabytes = int(argument.split("=")[1])
        elif argument.startswith("--write-workloads="):
            directory = Path(argument.split("=", 1)[1])
            directory.mkdir(parents=True, exist_ok=True)
            print(*workloads(directory, megabytes * 1_000_000))
            return
        else:
            name, separator, command = argument.partition("=")
            if not separator or " " in name or "/" in name:
                name, command = Path(shlex.split(argument)[0]).name, argument
            commands.append((name, shlex.split(command)))
    with tempfile.TemporaryDirectory(prefix="workloads.", dir=os.environ.get("BENCH_DIR")) as directory:
        files = workloads(Path(directory), megabytes * 1_000_000)
        names = [Path(file).name for file in files]
        print(f"MB/s, median of {repetitions} runs with {megabytes} MB each")
        print(f"{'':10} {'size':>8} " + " ".join(f"{name:>12}" for name in names) + f" {'ready ms':>9} {'cpu s':>6} {'PSS MiB':>8}")
        for name, command in commands:
            try:
                result = run(command, files, repetitions)
            except RuntimeError as error:
                print(f"{name:10} failed: {error}")
                continue
            rates = []
            for workload in names:
                entry = result["workloads"][workload]
                values = [entry["bytes"] / 1e6 / seconds for seconds in entry["seconds"]]
                median = statistics.median(values)
                spread = max(abs(value - median) for value in values) / median
                rates.append(f"{median:7.1f} {spread:4.0%}")
            size = f"{result['columns']}x{result['rows']}"
            print(f"{name:10} {size:>8} " + " ".join(rates)
                  + f" {result['first_answer'] * 1000:9.0f} {result['cpu']:6.1f} {result['memory']:8.0f}", flush=True)


main()
