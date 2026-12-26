#!/usr/bin/env python3
"""Runs inside of a terminal and keeps it busy.

usage: workload.py NAME SECONDS

Everything but `flood` pauses for about a millisecond after each update, so that every frame has
something new to show at any refresh rate, while the terminal has time to spare.
"""
import os
import random
import sys
import time

name, seconds = sys.argv[1], float(sys.argv[2])
rng = random.Random(1)
time.sleep(0.3)  # until the window has got its final size
size = os.get_terminal_size()
WORDS = ["error", "warning", "src/main.c", "0x7ffe", "linking", "ok", "the", "terminal", "of", "request", "12345", "[done]"]
LETTERS = "ąćęłńóśźżéüñçßабвгдежαβγδεζ世界你好日本語한국어→✓│─"
CLUSTERS = ["e\u0301", "👩‍🚀", "🇷🇴", "👍🏽", "न्त"]


def text():
    return " ".join(rng.choice(WORDS) for _ in range(rng.randint(3, 15)))


def scroll(step):
    return text() + "\r\n"


def fullscreen(step):
    """All rows change, as in a program that redraws everything."""
    rows = [f"\x1b[{row + 1}H\x1b[38;5;{(row + step) % 200 + 20}m{(row * 7919 + step) % 100000:<6}" + "abcdefghij"[(row + step) % 10] * (size.columns - 6)
            for row in range(size.lines)]
    return "\x1b[?2026h" + "".join(rows) + "\x1b[?2026l"


def cursor(step):
    return f"\x1b[{rng.randint(1, size.lines)};{rng.randint(1, size.columns)}H"


def partial(step):
    """A few numbers change in place, like in a monitor."""
    return "".join(f"\x1b[{5 + 3 * i};{10 + 12 * i}H\x1b[1;3{i + 1}m{rng.randrange(100000):>6}" for i in range(6))


def colored(step):
    return "".join(f"\x1b[38;5;{rng.randrange(256)};48;5;{rng.randrange(256)}m{rng.choice(WORDS)} " for _ in range(12)) + "\x1b[m\r\n"


def unicode(step):
    return "".join(rng.choice(LETTERS) if rng.random() < 0.9 else rng.choice(CLUSTERS) for _ in range(60)) + "\r\n"


def flood(step):
    return "".join(text() + "\r\n" for _ in range(200))


def quiet(step):
    time.sleep(0.1)
    return ""


workloads = {f.__name__: f for f in (scroll, fullscreen, cursor, partial, colored, unicode, flood, quiet)}
# Made in advance: the time to make them must not show.
make = workloads[name]
updates = [make(step).encode() for step in range(400 if name != "flood" else 20)] if name != "quiet" else [b""]
end = time.monotonic() + seconds
step = 0
while time.monotonic() < end:
    data = updates[step % len(updates)]
    step += 1
    while data:
        data = data[os.write(1, data):]
    if name != "flood":
        time.sleep(0.001)
