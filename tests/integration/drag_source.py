#!/usr/bin/env python3
"""A window that fills its place, and from which data can be dragged with the pointer.

usage: drag_source.py TYPE DATA [TYPE DATA...]

Every TYPE is offered. Prints `ready` once the window is shown, `accepted TYPE` or `refused` as the answer of the
window under the pointer, `sent TYPE` when somebody asked for the data, and
at last `finished` or `cancelled`. The window has the application ID `dragsource`. Like virtual_pointer.py this
speaks just enough of the Wayland wire protocol.
"""
import array
import os
import socket
import struct
import sys

offered = dict(zip(sys.argv[1::2], sys.argv[2::2]))
connection = socket.socket(socket.AF_UNIX)
connection.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"]))
DISPLAY, REGISTRY, SYNC, COMPOSITOR, SHM, SEAT, WM, DATA_MANAGER, SURFACE, XDG_SURFACE, TOPLEVEL, POINTER, DEVICE, POOL, BUFFER, SOURCE = range(1, 17)  # in the order of creation
names, received, descriptors = {}, b"", []


def request(target, opcode, form="", *values, descriptor=None):
    body = b""
    for kind, value in zip(form, values):
        if kind == "s":
            text = value.encode() + b"\0"
            body += struct.pack("=I", len(text)) + text + b"\0" * (-len(text) % 4)
        else:
            body += struct.pack("=" + kind, value)
    data = struct.pack("=IHH", target, opcode, 8 + len(body)) + body
    rights = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [descriptor]))] if descriptor is not None else []
    connection.sendmsg([data], rights)


def next_event():
    global received
    while len(received) < 8 or len(received) < struct.unpack_from("=H", received, 6)[0]:
        data, rights, _, _ = connection.recvmsg(65536, socket.CMSG_SPACE(64))
        if not data:
            raise SystemExit("the compositor closed the connection")
        for _, _, content in rights:
            descriptors.extend(array.array("i", content[: len(content) // 4 * 4]))
        received += data
    sender, opcode, size = struct.unpack_from("=IHH", received)
    body, received = received[8:size], received[size:]
    return sender, opcode, body


def string_at(body, offset):
    length = struct.unpack_from("=I", body, offset)[0]
    return body[offset + 4 : offset + 3 + length].decode()


def bind(interface, version, number):
    request(REGISTRY, 0, "IsII", names[interface], interface, version, number)


def show(width, height):
    """A buffer of one color. The memory is all zeros, which is black."""
    size = width * height * 4
    memory = os.memfd_create("buffer")
    os.ftruncate(memory, size)
    request(SHM, 0, "Ii", POOL, size, descriptor=memory)
    request(POOL, 0, "Iiiiii", BUFFER, 0, width, height, width * 4, 1)
    request(SURFACE, 1, "Iii", BUFFER, 0, 0)
    request(SURFACE, 2, "iiii", 0, 0, width, height)
    request(SURFACE, 6)


def say(text):
    print(text, flush=True)


request(DISPLAY, 1, "I", REGISTRY)
request(DISPLAY, 0, "I", SYNC)
while True:
    sender, opcode, body = next_event()
    if sender == REGISTRY and opcode == 0:
        names[string_at(body, 4)] = struct.unpack_from("=I", body)[0]
    if sender == SYNC:
        break
for interface, version, number in (("wl_compositor", 4, COMPOSITOR), ("wl_shm", 1, SHM), ("wl_seat", 5, SEAT), ("xdg_wm_base", 1, WM), ("wl_data_device_manager", 3, DATA_MANAGER)):
    bind(interface, version, number)
request(COMPOSITOR, 0, "I", SURFACE)
request(WM, 2, "II", XDG_SURFACE, SURFACE)
request(XDG_SURFACE, 1, "I", TOPLEVEL)
request(TOPLEVEL, 3, "s", "dragsource")
request(SEAT, 0, "I", POINTER)
request(DATA_MANAGER, 1, "II", DEVICE, SEAT)
request(SURFACE, 6)

width = height = 0
shown = dragging = False
while True:
    sender, opcode, body = next_event()
    if sender == DISPLAY and opcode == 0:
        raise SystemExit("protocol error: " + string_at(body, 8))
    if sender == WM:
        request(WM, 3, "I", *struct.unpack("=I", body))  # pong
    elif sender == TOPLEVEL and opcode == 0:
        width, height = struct.unpack_from("=ii", body)
    elif sender == XDG_SURFACE:
        request(XDG_SURFACE, 4, "I", *struct.unpack("=I", body))
        if not shown:
            show(width or 300, height or 200)
            shown = True
            say("ready")
        else:
            request(SURFACE, 6)
    elif sender == POINTER and opcode == 3 and not dragging:  # a button
        serial, _, _, pressed = struct.unpack("=IIII", body)
        if pressed:
            dragging = True
            request(DATA_MANAGER, 0, "I", SOURCE)
            for mime_type in offered:
                request(SOURCE, 0, "s", mime_type)
            request(SOURCE, 2, "I", 1 | 2)  # copying or moving
            request(DEVICE, 0, "IIII", SOURCE, SURFACE, 0, serial)
    elif sender == SOURCE and opcode == 0:  # target
        say("accepted " + string_at(body, 0) if struct.unpack_from("=I", body)[0] else "refused")
    elif sender == SOURCE and opcode == 1:  # send
        with os.fdopen(descriptors.pop(0), "wb") as pipe:
            pipe.write(offered[string_at(body, 0)].encode())
        say("sent " + string_at(body, 0))
    elif sender == SOURCE and opcode in (2, 4):
        say("cancelled" if opcode == 2 else "finished")
        break
