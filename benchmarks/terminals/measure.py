#!/usr/bin/env python3
"""Runs inside of a terminal and measures how fast it takes in output.

usage: measure.py RESULT_FILE START_TIME REPETITIONS FILE...

Every file is written to the terminal and followed by a request for the cursor position. The time
ends with the answer, that is when the terminal has interpreted everything before it.
"""
import json
import os
import sys
import termios
import time
import tty

result_path, started, repetitions, files = sys.argv[1], float(sys.argv[2]), int(sys.argv[3]), sys.argv[4:]
startup = time.time() - started
terminal = os.open("/dev/tty", os.O_RDWR)
before = termios.tcgetattr(terminal)
tty.setraw(terminal)


def send(data):
    view = memoryview(data)
    while view:
        view = view[os.write(terminal, view[:65536]) :]


def wait_for_answer():
    send(b"\x1b[6n")
    answer = b""
    while not answer.endswith(b"R"):
        answer += os.read(terminal, 64)


wait_for_answer()
first_answer = time.time() - started
time.sleep(0.5)  # the window may still get its final size
size = os.get_terminal_size(terminal)
results = {}
for path in files:
    with open(path, "rb") as file:
        data = file.read()
    times = []
    for _ in range(repetitions):
        send(b"\x1b[m\x1b[H\x1b[2J")
        wait_for_answer()
        start = time.perf_counter()
        send(data)
        wait_for_answer()
        times.append(time.perf_counter() - start)
    results[os.path.basename(path)] = {"bytes": len(data), "seconds": times}
termios.tcsetattr(terminal, termios.TCSANOW, before)
with open(result_path + ".part", "w") as file:
    json.dump({"columns": size.columns, "rows": size.lines, "startup": startup, "first_answer": first_answer, "workloads": results}, file)
os.rename(result_path + ".part", result_path)
time.sleep(1)  # for the harness to look at the memory
