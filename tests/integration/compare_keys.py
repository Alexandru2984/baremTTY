#!/usr/bin/env python3
"""Compares the escape codes for keys with those of another terminal, normally kitty.

usage: compare_keys.py [--flags=N,N...] BAREMTTY OTHER [ARGUMENT...]

The other command has to run the program that is appended to it, and must not use keys itself:
`kitty --config NONE -o clear_all_shortcuts=yes`. Both terminals run inside of a
private headless sway and get the same keys from a virtual keyboard with a US layout, for each
combination of the enhancements of the keyboard protocol.

Differences to kitty 0.45 that are intended:
- F3 with modifiers is `CSI 1 ; n R` in the old encoding, as in the terminfo entry of xterm.
- Combinations without an old encoding, like Super+A, are not sent unless the program asks for the
  new one, and Esc keeps its old one.
- Enter, Tab and Backspace never report releases unless all keys are reported, also with modifiers.
- NumLock and CapsLock are not reported for the release of a key that produces text.
- Pressing CapsLock reports the lock as set.
- Ctrl and + changes the size of the text and never reaches the program.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

here = Path(__file__).resolve().parent
LOGGER = """
import os, sys, termios, time, tty, select
flags, path = int(sys.argv[1]), sys.argv[2]
tty.setraw(0)
if flags:
    os.write(1, b"\\x1b[>%du" % flags)
time.sleep(0.2)
termios.tcflush(0, termios.TCIFLUSH)
with open(path + ".tmp", "w") as log:
    os.rename(path + ".tmp", path)
    while True:
        data = os.read(0, 4096)
        if not data:
            break
        print(time.monotonic_ns(), data.hex(), file=log, flush=True)
"""
PLAIN = ["a", "1", "semicolon", "space", "enter", "tab", "backspace", "esc", "up", "left", "home", "delete", "pageup", "insert",
         "f1", "f3", "f4", "f5", "f12", "kp5", "kpenter", "kpplus", "kp7"]
MODIFIERS = [[], ["leftshift"], ["leftctrl"], ["leftalt"], ["leftmeta"], ["leftctrl", "leftshift"], ["leftalt", "leftshift"], ["leftctrl", "leftalt"]]

# Both terminals keep some combinations for themselves, and they are not the same ones.
RESERVED = {("leftctrl", "leftshift"), ("leftmeta",)}


def actions():
    for modifiers in MODIFIERS:
        if tuple(modifiers) in RESERVED:
            keys = ["a", "semicolon", "esc", "f12"] if modifiers != ["leftmeta"] else ["a"]
        else:
            keys = PLAIN
        for modifier in modifiers:
            yield f"press {modifier}"
        for key in keys:
            if modifiers == ["leftshift"] and key in ("pageup", "home", "insert", "up"):
                continue  # scroll or paste
            yield f"press {key}"
            yield f"release {key}"
        for modifier in reversed(modifiers):
            yield f"release {modifier}"
    for lock in ("numlock", "capslock"):
        yield f"press {lock}"
        yield f"release {lock}"
        for key in ("a", "kp5", "kpdot", "up", "enter"):
            yield f"press {key}"
            yield f"release {key}"
    yield "press leftshift"
    yield "press rightshift"
    yield "release leftshift"
    yield "release rightshift"


def run(command, flags, directory):
    runtime = directory / "runtime"
    runtime.mkdir(mode=0o700, parents=True)
    environment = {k: os.environ[k] for k in ("PATH", "LANG") if k in os.environ}
    environment |= {"HOME": str(directory), "XDG_RUNTIME_DIR": str(runtime), "XDG_CONFIG_HOME": str(directory / "config"), "WLR_BACKENDS": "headless", "WLR_LIBINPUT_NO_DEVICES": "1",
                    "WLR_RENDERER": "pixman", "DBUS_SESSION_BUS_ADDRESS": "disabled:", "LIBGL_ALWAYS_SOFTWARE": "1", "GSK_RENDERER": "cairo"}
    sway = subprocess.Popen(["sway", "-c", str(here / "sway.conf")], env=environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    terminal = keyboard = None
    try:
        environment["WAYLAND_DISPLAY"] = "wayland-1"
        wait_for(lambda: (runtime / "wayland-1").exists())
        time.sleep(0.2)
        log = directory / "keys"
        keyboard = subprocess.Popen([sys.executable, str(here / "virtual_keyboard.py"), "us"], env=environment, stdin=subprocess.PIPE, text=True)
        terminal = subprocess.Popen([*command, sys.executable, "-c", LOGGER, str(flags), str(log)], env=environment,
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        wait_for(log.exists)
        times = []
        for action in actions():
            times.append((time.monotonic_ns(), action))
            keyboard.stdin.write(action + "\n")
            keyboard.stdin.flush()
            time.sleep(0.012)
        time.sleep(0.2)
        result = [(action, "") for _, action in times]
        for line in log.read_text().splitlines():
            moment, data = line.split()
            index = max((i for i, (start, _) in enumerate(times) if start < int(moment)), default=0)
            result[index] = (result[index][0], result[index][1] + bytes.fromhex(data).decode(errors="replace"))
        return result
    finally:
        for process in (terminal, keyboard, sway):
            if process:
                process.terminate()
                process.wait(10)


def wait_for(condition):
    for _ in range(300):
        if condition():
            return
        time.sleep(0.05)
    raise SystemExit("timed out")


def main():
    arguments = sys.argv[1:]
    combinations = [0, 1, 2, 3, 5, 7, 8, 15, 31]
    if arguments[0].startswith("--flags="):
        combinations = [int(n) for n in arguments.pop(0).removeprefix("--flags=").split(",")]
    baremtty, *other = arguments
    work = Path(tempfile.mkdtemp(prefix="baremtty-keys."))
    results = {}
    try:
        def both(flags):
            results[flags] = [run(command, flags, work / f"{flags}-{i}") for i, command in enumerate(([baremtty, "-e"], other))]

        for i in range(0, len(combinations), 3):
            threads = [threading.Thread(target=both, args=(flags,)) for flags in combinations[i:i + 3]]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join()
    finally:
        shutil.rmtree(work, ignore_errors=True)
    different = total = 0
    for flags in combinations:
        held = []
        for (action, ours), (_, theirs) in zip(*results[flags], strict=True):
            total += 1
            if ours != theirs:
                different += 1
                print(f"flags {flags:2} {'+'.join(held):20} {action:18} {ours!r:24} other: {theirs!r}")
            verb, key = action.split()
            if verb == "press" and any(m in key for m in ("shift", "ctrl", "alt", "meta")):
                held.append(key)
            elif key in held:
                held.remove(key)
    print(f"{total - different} of {total} events give the same bytes")
    return 1 if different else 0


if __name__ == "__main__":
    sys.exit(main())
