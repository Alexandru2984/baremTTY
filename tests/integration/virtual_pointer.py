#!/usr/bin/env python3
"""Virtual pointer device controlled by lines on stdin: `move X Y`, `press`, `release`
(the left button, or `press middle`) and `scroll STEPS`.

usage: virtual_pointer.py OUTPUT_WIDTH OUTPUT_HEIGHT

A headless compositor announces wl_pointer only while a pointer device exists, and command line
tools remove theirs as soon as they exit. This one stays until stdin is closed. It speaks just
enough of the Wayland wire protocol to use wlr-virtual-pointer-unstable-v1.
"""
import os
import socket
import struct
import sys
import time

DISPLAY, REGISTRY, CALLBACK, MANAGER, POINTER = range(1, 6)
INTERFACE = b"zwlr_virtual_pointer_manager_v1\0"
BUTTONS = {"left": 0x110, "right": 0x111, "middle": 0x112}

extent = tuple(int(argument) for argument in sys.argv[1:3])
connection = socket.socket(socket.AF_UNIX)
connection.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"]))


def request(target, opcode, payload=b""):
    connection.sendall(struct.pack("=IHH", target, opcode, 8 + len(payload)) + payload)


def receive(size):
    data = b""
    while len(data) < size:
        chunk = connection.recv(size - len(data))
        if not chunk:
            raise SystemExit("the compositor closed the connection")
        data += chunk
    return data


def string(text):
    return struct.pack("=I", len(text)) + text + b"\0" * (-len(text) % 4)


request(DISPLAY, 1, struct.pack("=I", REGISTRY))  # wl_display.get_registry
request(DISPLAY, 0, struct.pack("=I", CALLBACK))  # wl_display.sync
manager = None
while True:
    sender, opcode, size = struct.unpack("=IHH", receive(8))
    body = receive(size - 8)
    if sender == REGISTRY and opcode == 0 and INTERFACE in body:
        manager = struct.unpack_from("=I", body)[0]
    if sender == CALLBACK:
        break
if manager is None:
    raise SystemExit("the compositor has no virtual pointer support")

request(REGISTRY, 0, struct.pack("=I", manager) + string(INTERFACE) + struct.pack("=II", 1, MANAGER))
request(MANAGER, 0, struct.pack("=II", 0, POINTER))  # create_virtual_pointer on any seat

for line in sys.stdin:
    command, *arguments = line.split()
    now = time.monotonic_ns() // 1_000_000 & 0xFFFFFFFF
    if command == "move":
        request(POINTER, 1, struct.pack("=5I", now, *map(int, arguments), *extent))  # motion_absolute
    elif command == "scroll":  # one wheel detent is 15 units, sent as 24.8 fixed point
        steps = int(arguments[0])
        request(POINTER, 5, struct.pack("=I", 0))  # axis_source wheel
        request(POINTER, 7, struct.pack("=2I2i", now, 0, steps * 15 * 256, steps))  # axis_discrete
    else:
        button = BUTTONS[arguments[0] if arguments else "left"]
        request(POINTER, 2, struct.pack("=3I", now, button, command == "press"))
    request(POINTER, 4)  # frame
