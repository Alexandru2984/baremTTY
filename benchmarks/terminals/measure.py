#!/usr/bin/env python3
"""Runs inside of a terminal and measures how fast it takes in output.

usage: measure.py RESULT_FILE START_TIME REPETITIONS raw|cooked FILE...

Every file is written to the terminal and followed by a request for the cursor position. The time
ends with the answer, that is when the terminal has interpreted everything before it. What it has
drawn until then is not known. Each file is written once more in advance, which is not counted.

In the mode "cooked" the kernel processes the output like that of most programs. It hands over every
line by itself then, and is slower than most terminals.
"""
import json
import os
import sys
import termios
import time
import tty

result_path, started, repetitions, mode, files = sys.argv[1], float(sys.argv[2]), int(sys.argv[3]), sys.argv[4], sys.argv[5:]
startup = time.time() - started
terminal = os.open("/dev/tty", os.O_RDWR)
before = termios.tcgetattr(terminal)
tty.setraw(terminal)
if mode == "cooked":
    attributes = termios.tcgetattr(terminal)
    attributes[1] |= termios.OPOST | termios.ONLCR
    termios.tcsetattr(terminal, termios.TCSANOW, attributes)


def send(data):
    view = memoryview(data)
    while view:
        view = view[os.write(terminal, view[:65536]) :]


def wait_for_answer():
    send(b"\x1b[6n")
    answer = b""
    while not answer.endswith(b"R"):
        answer += os.read(terminal, 64)


def let_look(name):
    """Waits until the harness has looked at the memory."""
    marker = f"{result_path}.{name}"
    open(marker, "w").close()
    while os.path.exists(marker):
        time.sleep(0.005)


wait_for_answer()
first_answer = time.time() - started
results = {}
if files:
    time.sleep(0.5)  # the window may still get its final size
    let_look("start")
size = os.get_terminal_size(terminal)
for path in files:
    with open(path, "rb") as file:
        data = file.read()
    times = []
    for repetition in range(-1, repetitions):
        send(b"\x1b[m\x1b[H\x1b[2J")
        wait_for_answer()
        start = time.perf_counter()
        send(data)
        wait_for_answer()
        if repetition >= 0:
            times.append(time.perf_counter() - start)
    name = os.path.basename(path)
    results[name] = {"bytes": len(data), "seconds": times}
    let_look(name)
termios.tcsetattr(terminal, termios.TCSANOW, before)
with open(result_path + ".part", "w") as file:
    json.dump({"columns": size.columns, "rows": size.lines, "startup": startup, "first_answer": first_answer, "workloads": results}, file)
os.rename(result_path + ".part", result_path)
