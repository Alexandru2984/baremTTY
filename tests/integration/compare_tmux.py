#!/usr/bin/env python3
"""Compares the terminal with tmux, an independent implementation, on random control sequences.

usage: compare_tmux.py <screen_dump binary> [number of cases] [seed]

Both interpret the same output on a screen of the same size and have to end up with the same text
and cursor position. Left out is what tmux cannot show or where it differs from xterm, which is the
reference for this terminal:
- it prints tabs and line drawing characters in their original form and has no forward tabulation,
- it leaves the cursor in its column when lines are inserted or deleted, and does so even outside
  of the scrolling region,
- it does not erase the last column while a wrap is pending, moves the cursor from behind that
  column, and overwrites a character when a row wraps in insert mode,
- it does not blank all inserted cells (ICH) near the end of a row,
- a backspace can take it back to the end of the previous row,
- it has a single saved cursor for both screens, restores it when the alternate screen is left
  without having been entered, and forgets a pending wrap then,
- it can keep half of a wide character, and the old text in a last column too narrow for one.
"""
import random
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

COLUMNS, ROWS = 24, 9
if not shutil.which("tmux"):
    print("SKIPPED: tmux is not installed")
    sys.exit(77)
dump = str(Path(sys.argv[1]).resolve())
cases = int(sys.argv[2]) if len(sys.argv) > 2 else 60
seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
rng = random.Random(seed)


def number(limit):
    return rng.choice(["", str(rng.randint(1, limit))])


def position():
    return f"\x1b[{rng.randint(1, ROWS)};{rng.randint(1, COLUMNS)}H"


def piece(wide):
    """One step of a case. Those with wide characters neither erase nor insert, see above."""
    kind = rng.randrange(20)
    if wide and 12 <= kind < 16:
        return f"\x1b[{rng.randint(1, ROWS)};{rng.randint(1, COLUMNS - 4)}H" + rng.choice(["世界", "😀", "x世"])
    if kind < 6:
        return rng.choice(["hello", "x", "terminal emulator", "ab cd", "0123456789" * 3, "ż€"])
    if kind < 8:
        moving = rng.choice(["\n", "\b", "\x1bD", "\x1bM", "\x1b[Z"])
        return rng.choice(["\r\n", "\r", f"\x1b[{rng.randint(1, ROWS)};{rng.randint(2, COLUMNS)}H{moving}"])
    if kind < 10:
        return position()
    if kind < 12:
        return position() + f"\x1b[{number(6)}{rng.choice('ABCDEFG')}"
    if kind < 14:
        return position() + f"\x1b[{rng.choice(['', '0', '1', '2'])}{rng.choice('JK')}"
    if kind < 16:
        return position() + f"\x1b[{number(5)}{rng.choice('PX')}"
    if kind < 18:
        top, bottom = rng.randint(1, 4), rng.randint(5, ROWS)
        region = f"\x1b[{top};{bottom}r\x1b[{rng.randint(top, bottom)};{rng.randint(1, COLUMNS)}H"
        return region + rng.choice(["", f"\x1b[{number(5)}L\r", f"\x1b[{number(5)}M\r"])
    return rng.choice([
        "\x1b[r", "\x1bE", f"\x1b[{number(5)}S", position() + f"\x1b[{rng.randint(1, ROWS)}d",
        "" if wide else f"\x1b[4;{rng.randint(1, COLUMNS - 10)}H\x1b[{number(5)}@",
        "\x1b[1;31m", "\x1b[m",
        position() + "\x1b7saved" + position() + "\x1b8",
        "" if wide else f"\x1b[{rng.randint(1, ROWS)};3H\x1b[4hinsert\x1b[4l",
        position() + "\x1b[?1049h" + position() + "alternate\x1b[?1049l",
    ])


def tmux(server, *arguments):
    return subprocess.run(["tmux", "-L", server, "-f", "/dev/null", *arguments], capture_output=True, text=True, check=False).stdout


failures = 0
server = f"baremtty-{seed}-{time.time_ns()}"
with tempfile.TemporaryDirectory() as directory:
    streams = []
    for case in range(cases):
        pieces = [piece(case % 2) for _ in range(rng.randint(3, 60))]
        path = Path(directory, f"{case}.txt")
        path.write_bytes("".join(pieces).encode())
        streams.append(pieces)
        script = f"stty raw -echo; cat {path}; touch {path}.done; exec sleep 100"
        command = ["new-session" if case == 0 else "new-window", "-d", *(["-x", str(COLUMNS), "-y", str(ROWS)] if case == 0 else [])]
        tmux(server, *command, script)
        if case == 0:
            tmux(server, "set-option", "-g", "status", "off")
    try:
        deadline = time.time() + 30
        while time.time() < deadline and len(list(Path(directory).glob("*.done"))) < cases:
            time.sleep(0.05)
        time.sleep(0.5)
        windows = tmux(server, "list-windows", "-F", "#{window_id} #{pane_width}x#{pane_height} #{cursor_x},#{cursor_y}").split("\n")[:-1]
        for case, window in enumerate(windows):
            identifier, size, cursor = window.split()
            if size != f"{COLUMNS}x{ROWS}":
                sys.exit(f"tmux gave the window a size of {size}")
            expected = [line.rstrip() for line in tmux(server, "capture-pane", "-p", "-t", identifier).split("\n")[:ROWS]]
            data = Path(directory, f"{case}.txt").read_bytes()
            output = subprocess.run([dump, str(COLUMNS), str(ROWS)], input=data, capture_output=True, check=True).stdout.decode()
            actual = [line.rstrip() for line in output.split("\n")[: ROWS + 1]]
            # tmux counts a pending wrap as a position behind the last column.
            x, y = map(int, cursor.split(","))
            expected.append(f"{min(x, COLUMNS - 1)},{y}")
            if actual != expected:
                failures += 1
                if failures <= 3:
                    print(f"case {case}: {''.join(streams[case])!r}")
                    for mine, theirs in zip(actual, expected):
                        print(f"  {'  ' if mine == theirs else '->'} {mine:<{COLUMNS}} | {theirs}")
    finally:
        socket = tmux(server, "display-message", "-p", "#{socket_path}").strip()
        tmux(server, "kill-server")
        if socket:
            Path(socket).unlink(missing_ok=True)
print(f"{cases - failures} of {cases} screens are the same as in tmux")
sys.exit(failures > 0)
