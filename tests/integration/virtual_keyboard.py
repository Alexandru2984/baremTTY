#!/usr/bin/env python3
"""Virtual keyboard with a real layout, controlled by lines on stdin.

usage: virtual_keyboard.py LAYOUT[,LAYOUT...]

`press KEY`, `release KEY` and `tap KEY...` name keys as in linux/input-event-codes.h without KEY_,
such as `a`, `leftctrl` or `kpenter`. `layout N` switches to another layout, `sleep MS` waits.

wtype gives every character a key of its own, so nothing that depends on Shift, on the layout or on
the place of a key can be tested with it. This one uses libxkbcommon to compile the layout and to
follow the modifiers, and speaks just enough of the Wayland wire protocol to use
virtual-keyboard-unstable-v1.
"""
import array
import ctypes
import ctypes.util
import os
import re
import socket
import struct
import sys
import time

DISPLAY, REGISTRY, CALLBACK, MANAGER, SEAT, KEYBOARD = range(1, 7)
MANAGER_INTERFACE = b"zwp_virtual_keyboard_manager_v1\0"
SEAT_INTERFACE = b"wl_seat\0"

codes = {}
for line in open("/usr/include/linux/input-event-codes.h", encoding="ascii", errors="ignore"):
    if match := re.match(r"#define\s+KEY_(\w+)\s+(\d+)\b", line):
        codes[match[1].lower()] = int(match[2])


class Names(ctypes.Structure):
    _fields_ = [(name, ctypes.c_char_p) for name in ("rules", "model", "layout", "variant", "options")]


xkb = ctypes.CDLL(ctypes.util.find_library("xkbcommon"))
for name in ("xkb_context_new", "xkb_keymap_new_from_names", "xkb_state_new", "xkb_keymap_get_as_string"):
    getattr(xkb, name).restype = ctypes.c_void_p
xkb.xkb_keymap_new_from_names.argtypes = [ctypes.c_void_p, ctypes.POINTER(Names), ctypes.c_int]
xkb.xkb_keymap_get_as_string.argtypes = [ctypes.c_void_p, ctypes.c_int]
xkb.xkb_state_new.argtypes = [ctypes.c_void_p]
xkb.xkb_state_update_key.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int]
xkb.xkb_state_serialize_mods.argtypes = [ctypes.c_void_p, ctypes.c_int]

context = xkb.xkb_context_new(0)
layout = sys.argv[1].encode()
keymap = xkb.xkb_keymap_new_from_names(context, Names(b"evdev", b"pc105", layout, b"," * layout.count(b","), b""), 0)
if not keymap:
    raise SystemExit("unknown layout")
keymap_text = ctypes.string_at(xkb.xkb_keymap_get_as_string(keymap, 1)) + b"\0"
state = xkb.xkb_state_new(keymap)
group = 0

connection = socket.socket(socket.AF_UNIX)
connection.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"]))


def request(target, opcode, payload=b"", descriptors=()):
    message = struct.pack("=IHH", target, opcode, 8 + len(payload)) + payload
    ancillary = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", descriptors))] if descriptors else []
    connection.sendmsg([message], ancillary)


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
names = {}
while True:
    sender, opcode, size = struct.unpack("=IHH", receive(8))
    body = receive(size - 8)
    if sender == REGISTRY and opcode == 0:
        for interface in (MANAGER_INTERFACE, SEAT_INTERFACE):
            if interface in body:
                names[interface] = struct.unpack_from("=I", body)[0]
    if sender == CALLBACK:
        break
if len(names) < 2:
    raise SystemExit("the compositor has no virtual keyboard support")

request(REGISTRY, 0, struct.pack("=I", names[MANAGER_INTERFACE]) + string(MANAGER_INTERFACE) + struct.pack("=II", 1, MANAGER))
request(REGISTRY, 0, struct.pack("=I", names[SEAT_INTERFACE]) + string(SEAT_INTERFACE) + struct.pack("=II", 1, SEAT))
request(MANAGER, 0, struct.pack("=II", SEAT, KEYBOARD))  # create_virtual_keyboard
memory = os.memfd_create("keymap")
os.write(memory, keymap_text)
request(KEYBOARD, 0, struct.pack("=II", 1, len(keymap_text)), [memory])  # keymap


def key(name, pressed):
    code = codes[name]
    now = time.monotonic_ns() // 1_000_000 & 0xFFFFFFFF
    request(KEYBOARD, 1, struct.pack("=III", now, code, pressed))
    xkb.xkb_state_update_key(state, code + 8, pressed)
    modifiers()


def modifiers():
    depressed, latched, locked = (xkb.xkb_state_serialize_mods(state, 1 << i) for i in range(3))
    request(KEYBOARD, 2, struct.pack("=4I", depressed, latched, locked, group))


for line in sys.stdin:
    command, *arguments = line.split()
    if command == "sleep":
        time.sleep(int(arguments[0]) / 1000)
    elif command == "layout":
        group = int(arguments[0])
        modifiers()
    elif command == "tap":
        for name in arguments:
            key(name, 1)
            time.sleep(0.004)
            key(name, 0)
            time.sleep(0.004)
    else:
        for name in arguments:
            key(name, command == "press")
