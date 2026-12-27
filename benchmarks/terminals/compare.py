#!/usr/bin/env python3
"""Compares terminal emulators under the same conditions.

usage: compare.py [OPTION...] [NAME=]COMMAND...
       compare.py [--megabytes=N] --write-workloads=DIRECTORY

  --rounds=N        every terminal is started this often, in another order each time (3)
  --repetitions=N   times each file is written per round, after one that is not counted (3)
  --megabytes=N     size of each file (10)
  --cooked          with the processing of line ends by the kernel, as for most programs
  --startups=N      measure only the time until the first answer, with N starts each
  --json=FILE       write every single value, the versions and the system

A command is the part before the program to run, for example "foot" or "alacritty -e". Every start
gets a headless sway of its own that composites on the GPU, with a window of 1920x1200 pixels. See
docs/benchmarks.md for the method and its limits.
"""
import json
import os
import random
import shlex
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE.parent))
from session import Session, children_of, cpu_seconds, memory_of, system  # noqa: E402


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


def is_measurement(pid):
    try:
        return b"measure.py" in Path(f"/proc/{pid}/cmdline").read_bytes()
    except OSError:
        return False


def memory_of_all(terminal, session):
    """The terminal, its helpers without the measurement, and the compositor, each in KiB."""
    result = {"terminal": memory_of(terminal), "helpers": 0, "compositor": memory_of(session.sway.pid)["pss"]}
    for child in children_of(terminal):
        if not is_measurement(child):
            try:
                result["helpers"] += memory_of(child)["pss"]
            except OSError:
                pass
    return result


def start(session, command, files, repetitions, mode="raw"):
    """One start of a terminal, from its creation to the end of the measurement in it."""
    result = session.directory / "result.json"
    result.unlink(missing_ok=True)
    memory = {}
    started = time.time()
    measure = [sys.executable, "-I", str(HERE / "measure.py"), str(result), repr(started), str(repetitions), mode, *files]
    with open(session.directory / "log", "w") as log:
        terminal = session.start([*command, *measure], stdout=log, stderr=log, start_new_session=True)
    while not result.exists():
        for name in ["start", *(Path(file).name for file in files)]:
            marker = Path(f"{result}.{name}")
            if marker.exists():
                time.sleep(0.05)
                memory[name] = memory_of_all(terminal.pid, session)
                cpu = cpu_seconds(terminal.pid)
                marker.unlink()
        if time.time() > started + 20 + 3 * repetitions * max(1, len(files)):
            raise RuntimeError("no result in time: " + (session.directory / "log").read_text()[-400:])
        if terminal.poll() is not None and not result.exists():
            raise RuntimeError("the terminal ended early: " + (session.directory / "log").read_text()[-400:])
        time.sleep(0.002)
    measured = json.loads(result.read_text())
    if files:
        measured |= {"memory": memory, "cpu": cpu}
    try:
        terminal.wait(3)
    except subprocess.TimeoutExpired:
        terminal.terminate()
        terminal.wait()
    return measured


def version_of(command):
    """What the terminal says about itself. Some know another option, some print more lines."""
    program = next(word for word in command if word != "env" and "=" not in word)
    for option in ("--version", "+version"):
        environment = {**os.environ, **dict(word.split("=", 1) for word in command[: command.index(program)] if "=" in word)}
        try:
            output = subprocess.run([program, option], env=environment, capture_output=True, text=True, timeout=5)
        except (OSError, subprocess.TimeoutExpired):
            continue
        if output.returncode == 0 and output.stdout.strip():
            return output.stdout.strip().splitlines()[0]
    return "unknown"


def outliers(values):
    """How many values lie more than 1.5 times the range of the middle half away from it."""
    if len(values) < 4:
        return 0
    low, _, high = statistics.quantiles(values, n=4)
    margin = 1.5 * (high - low)
    return sum(value < low - margin or value > high + margin for value in values)


def compare(commands, rounds, repetitions, megabytes, mode, record):
    order = random.Random(4)
    with tempfile.TemporaryDirectory(prefix="workloads.", dir=os.environ.get("BENCH_DIR")) as directory:
        files = workloads(Path(directory), megabytes * 1_000_000)
        for number in range(rounds):
            for name in order.sample(list(commands), len(commands)):
                print(f"\rround {number + 1} of {rounds}: {name:20}", end="", file=sys.stderr, flush=True)
                try:
                    with Session() as session:
                        entry = start(session, commands[name], files, repetitions, mode)
                except (RuntimeError, OSError) as error:
                    entry = {"error": str(error)}
                record["runs"].append({"terminal": name, "round": number, **entry})
        print("\r" + " " * 50 + "\r", end="", file=sys.stderr)
    names = [Path(file).name for file in files]
    print(f"MB/s, median and range of the middle half of {rounds} x {repetitions} runs with {megabytes} MB each, {mode}")
    print(f"{'':12} {'size':>8} " + " ".join(f"{name:>17}" for name in names) + f" {'outliers':>9} {'failed':>7}")
    good = {name: [run for run in record["runs"] if run["terminal"] == name and "error" not in run] for name in commands}
    for name, runs in good.items():
        failed = rounds - len(runs)
        if not runs:
            print(f"{name:12} failed: {next(run['error'] for run in record['runs'] if run['terminal'] == name)}")
            continue
        cells, odd = [], 0
        for workload in names:
            rates = [run["workloads"][workload]["bytes"] / 1e6 / seconds for run in runs for seconds in run["workloads"][workload]["seconds"]]
            low, median, high = statistics.quantiles(rates, n=4) if len(rates) > 1 else rates * 3
            odd += outliers(rates)
            cells.append(f"{median:7.1f} {low:4.0f}-{high:<4.0f}")
        print(f"{name:12} {runs[0]['columns']:>4}x{runs[0]['rows']:<3} " + " ".join(f"{cell:>17}" for cell in cells) + f" {odd:9} {failed:7}")
    print(f"\n{'':12} {'answer ms':>9} {'CPU s':>6} | {'after the start, MiB':^30} | {'after all output, MiB':^30} | {'':>7} {'':>5} {'sway':>5}")
    print(f"{'':12} {'':>9} {'':>6} | {'RSS':>6} {'PSS':>7} {'private':>7} {'helpers':>7} | {'RSS':>6} {'PSS':>7} {'private':>7} {'peak':>7} | {'threads':>7} {'files':>5} {'PSS':>5}")
    for name, runs in good.items():
        if not runs:
            continue

        def middle(pick):
            return statistics.median(pick(run) for run in runs)

        last = names[-1]
        columns = [middle(lambda run, k=k: run["memory"]["start"]["terminal"][k] / 1024) for k in ("rss", "pss", "private")]
        columns.append(middle(lambda run: run["memory"]["start"]["helpers"] / 1024))
        after = [middle(lambda run, k=k: run["memory"][last]["terminal"][k] / 1024) for k in ("rss", "pss", "private", "peak_rss")]
        print(f"{name:12} {middle(lambda run: run['first_answer']) * 1000:9.0f} {middle(lambda run: run['cpu']):6.2f} | "
              + "{:6.0f} {:7.0f} {:7.0f} {:7.0f} | ".format(*columns) + "{:6.0f} {:7.0f} {:7.0f} {:7.0f} | ".format(*after)
              + f"{middle(lambda run: run['memory'][last]['terminal']['threads']):7.0f} {middle(lambda run: run['memory'][last]['terminal']['descriptors']):5.0f} "
              + f"{middle(lambda run: run['memory'][last]['compositor'] / 1024):5.0f}")


def compare_startups(commands, count, record):
    print(f"Time from the creation of the process to the first answer of the terminal, {count} starts, ms")
    print("This includes the start of the Python program that asks, about 10 ms, for all alike.")
    print(f"{'':12} {'min':>8} {'median':>8} {'p95':>8} {'max':>8}")
    order = random.Random(5)
    sessions = {name: Session() for name in commands}
    try:
        for number in range(-1, count):
            for name in order.sample(list(commands), len(commands)):
                try:
                    entry = start(sessions[name], commands[name], [], 0)
                except (RuntimeError, OSError) as error:
                    entry = {"error": str(error)}
                # The first one reads files from the disk.
                record["runs"].append({"terminal": name, "round": number, **entry})
    finally:
        for session in sessions.values():
            session.close()
    for name in commands:
        times = sorted(run["first_answer"] * 1000 for run in record["runs"] if run["terminal"] == name and run["round"] >= 0 and "error" not in run)
        if not times:
            print(f"{name:12} failed: {next(run['error'] for run in record['runs'] if run['terminal'] == name)}")
            continue
        print(f"{name:12} {times[0]:8.1f} {statistics.median(times):8.1f} {times[max(0, -(-len(times) * 95 // 100) - 1)]:8.1f} {times[-1]:8.1f}")


def main():
    numbers = {"rounds": 3, "repetitions": 3, "megabytes": 10, "startups": 0}
    commands, output, mode = {}, None, "raw"
    for argument in sys.argv[1:]:
        option, _, value = argument.removeprefix("--").partition("=")
        if argument.startswith("--") and option in numbers:
            numbers[option] = int(value)
        elif argument == "--cooked":
            mode = "cooked"
        elif argument.startswith("--json="):
            output = value
        elif argument.startswith("--write-workloads="):
            directory = Path(value)
            directory.mkdir(parents=True, exist_ok=True)
            print(*workloads(directory, numbers["megabytes"] * 1_000_000))
            return
        elif argument.startswith("--"):
            raise SystemExit(__doc__)
        else:
            name, separator, command = argument.partition("=")
            if not separator or " " in name or "/" in name:
                name, command = Path(shlex.split(argument)[0]).name, argument
            commands[name] = shlex.split(command)
    if not commands:
        raise SystemExit(__doc__)
    record = {"system": system(), "options": numbers | {"mode": mode}, "terminals": {name: {"command": " ".join(command).replace(str(Path.home()), "~"), "version": version_of(command)}
                                                                    for name, command in commands.items()}, "runs": []}
    if numbers["startups"]:
        compare_startups(commands, numbers["startups"], record)
    else:
        compare(commands, numbers["rounds"], numbers["repetitions"], numbers["megabytes"], mode, record)
    if output:
        Path(output).write_text(json.dumps(record))


main()
