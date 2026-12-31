#!/usr/bin/env python3
"""A day of work in several windows with several tabs each, none of which is ever cleared or closed.

usage: workday.py [--minutes=N] [--seed=N] [--only=NAME,...] [--hard=1] [--keep=DIRECTORY] PATH_TO_BAREMTTY

Three windows with eleven tabs are opened in the beginning and used until the end, in a private sway: one window
has the default settings, one a history of 100 000 lines. The virtual hands of everyday.py go from tab to tab and do
the things that are listed there, and those listed here, in random order. Meanwhile long jobs go on in other tabs: an
agent, a build, a monitor, a log. Nothing clears a screen or a history: old lines leave it only at the top, when it is full.

What is checked, besides the results of every command:
- a tab where nothing runs looks the same when one comes back to it, to the pixel;
- a job that ran in a hidden tab has ended well, and what it printed last can be found;
- no activity leaves a mode of the terminal behind that would change what the next program gets;
- one tab is for notes. Its history has room for all of them, so the first one has to be found until the end, and the top
  of its history, with a picture, has to look the same;
- in every round each window shows the same picture, and nothing happens in any of them while nobody does anything;
- in the end everything is cleared for the first time. The memory that is still in use then would be lost.

Servers are reached from the list of the terminal. Each connection has an sshd and keys of its own; it breaks now and then, and has to come back in
the same place. Nothing of the user's configuration of ssh is read.

With --hard=1 it is the day of somebody who does more at once: four windows with 25 tabs and up to twelve jobs, bursts of tabs that are opened,
looked at and closed, programs such as lazygit and fzf, and a break of ten minutes now and then. A fifth window has four tabs of four panes each. In
three of these something runs from morning to evening, and nothing may end them. The fourth has a shell that is used next to them.

DIRECTORY, by default build/workday, gets a log, measurements per window and round (rounds.csv), pictures of failures
and a summary. After a failure the test goes on. A file called `stop` in DIRECTORY ends it after the current round.
"""
import csv
import fcntl
import itertools
import json
import os
import random
import re
import shutil
import signal
import statistics
import struct
import subprocess
import sys
import termios
import time
import traceback
from pathlib import Path

sys.dont_write_bytecode = True
sys.path[:0] = [str(Path(__file__).resolve().parent)]
import everyday
from everyday import HEIGHT, PADDING, ROOT, WIDTH, Desk, Failure, Lost

TITLE_HEIGHT, TAB_WIDTH, BUTTON_WIDTH = 34, 220, 40
# Name, lines of history, tabs.
WINDOWS = [("work", 10000, ["notes", "agent", "code", "build", "shell"]), ("servers", 10000, ["remote", "logs", "monitor"]), ("archive", 100000, ["data", "search", "misc"])]
MOST_JOBS = 5
HARD_WINDOWS = [("work", 30000, ["notes", "agent", "code", "build", "shell", "review", "python", "docs"]), ("servers", 10000, ["remote", "logs", "monitor", "database", "proxy", "backup"]),
                ("archive", 100000, ["data", "search", "misc", "old", "dumps"]), ("projects", 10000, ["one", "two", "three", "four", "five", "six"])]
HARD_JOBS = 12
# Tabs of a window of their own, and what runs next to the shell in each of them.
STANDING_LINES = 20000
STANDING = {
    "agents": ["while :; do python3 -I agent.py $RANDOM 3000 0.05; sleep $((RANDOM % 60)); done"] * 3,
    "logging": ["while sleep 0.2; do echo \"$(date) GET /index.html $((RANDOM % 500))\"; done", "top -d 1", "while sleep 20; do cat /etc/services; done"],
    "builds": ["while :; do python3 -I work.py $RANDOM 2000; sleep 20; done", "watch -n 2 'date; ps aux | tail -20'", "while sleep 60; do grep -rn --color=always define /usr/include/linux | head -20000; done"],
    "metrics": ["htop --delay=10" if shutil.which("htop") else "top -d 2", "vmstat -t 1",
                "TMUX_TMPDIR=$PWD tmux -L standing -f /dev/null new-session 'top -d 2' ';' split-window -h 'while sleep 1; do date; done'"],
}
# Rounds from one break to the next, and seconds.
BREAK_AFTER, BREAK = 20, 600

# A shell that finds a name begins the life of a tab. Others belong to tabs and windows that are closed again.
BASHRC = r"""
if [ -s ~/.next ]; then
    read -r name <~/.next; rm ~/.next
    HOME=$HOME/tabs/$name; cd
    export TMUX_TMPDIR=$HOME
    . ~/rc
    echo $$ >~/.shell
else
    PS1='second$ '
    unset HISTFILE
fi
"""

SCRIPTS = {
    # On a screen of its own, so that nothing is lost.
    "same.py": r"""
import sys
w = sys.stdout.write
w("\x1b[?1049h\x1b[m\x1b[H\x1b[2J\x1b[?25l")
for row in range(1, 30): w(f"\x1b[{row};{row}H\x1b[3{row % 8};4{(row + 3) % 8}mrow {row} é 世界 👍🏽 ─┼─ \x1b[4:3mcurly\x1b[m")
sys.stdout.flush()
input()
w("\x1b[?25h\x1b[?1049l")
""",
    # Something that takes minutes and says what it does.
    "work.py": r"""
import random, sys, time
rng = random.Random(int(sys.argv[1]))
steps = int(sys.argv[2])
for i in range(1, steps + 1):
    name = f"src/{rng.choice(['core', 'net', 'ui', 'größe'])}/module_{rng.randrange(10**4)}.c"
    print(f"\x1b[32m[{i * 100 // steps:3}%]\x1b[m Building C object {name}.o")
    if rng.random() < 0.1: print(f"\x1b[1m{name}:{rng.randrange(900)}:7: \x1b[35mwarning: \x1b[munused variable ‘\x1b[1mresult\x1b[m’ [\x1b[1;35m-Wunused-variable\x1b[m]\n  int result = compute(a, b);\n      \x1b[1;35m^~~~~~\x1b[m")
    sys.stdout.flush()
    time.sleep(rng.uniform(0.01, 0.15))
""",
    # `tail -f` would need a file watch, and other programs of the user may have taken all of them.
    "follow.py": r"""
import sys, time
with open(sys.argv[1]) as log:
    while True:
        print(log.read(), end="", flush=True)
        time.sleep(0.05)
""",
    # Ends with 1 if a mode is on that the shell has not asked for. Whatever switched it on should have put it back.
    "modes.py": r"""
import os, re, sys, termios, tty
def ask(question, end):
    os.write(1, question)
    answer = b""
    while not answer.endswith(end): answer += os.read(0, 1)
    return int(re.search(rb"\?(?:\d+;)?(\d+)\$?.$", answer)[1])
old = termios.tcgetattr(0)
tty.setraw(0)
left = [mode for mode in (1, 5, 6, 1000, 1002, 1003, 1004, 1006, 1049, 2004, 2026) if ask(b"\x1b[?%d$p" % mode, b"y") == 1]
off = [mode for mode in (7, 25, 1007, 2027) if ask(b"\x1b[?%d$p" % mode, b"y") != 1]
flags = ask(b"\x1b[?u", b"u")
termios.tcsetattr(0, termios.TCSANOW, old)
if left or off or flags: sys.exit(f"left on: {left}, left off: {off}, flags of keys: {flags}")
""",
    # A picture with a gradient, written as a file.
    "draw.py": r"""
import random, struct, sys, zlib
rng = random.Random(int(sys.argv[1]))
width, height = rng.randrange(200, 1600), rng.randrange(150, 1000)
red, green = rng.randrange(256), rng.randrange(256)
rows = b"".join(b"\0" + bytes(v for x in range(width) for v in ((x * 255 // width + red) % 256, (y * 255 // height + green) % 256, (x ^ y) % 256)) for y in range(height))
chunk = lambda name, data: struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))
open(sys.argv[2], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows, 1)) + chunk(b"IEND", b""))
""",
}


class Owner:
    """A window, and the tabs in it."""

    def __init__(self, day, number, name, lines, tabs):
        self.day, self.name, self.lines = day, name, lines
        self.workspace = str(number)
        day.session.message(f"workspace {number}")
        day.announce(tabs[0])
        self.process = day.session.start([day.terminal, "--no-config", f"--set=scrollback.lines={lines}"], cwd=day.home, stderr=day.messages)
        self.tabs = [Tab(day, self, tabs[0], 1)]
        self.shown = self.tabs[0]
        # Counts changes of the size, after which lines may be broken in other places.
        self.layout = 0
        self.read = 0
        # The shells of panes that stay open all day.
        self.standing = {}

    def more_tabs(self, names):
        for name in names:
            self.day.announce(name)
            self.day.keyboard_keys("leftctrl", "leftshift", "t")
            self.tabs.append(Tab(self.day, self, name, len(self.tabs) + 1))
            self.shown = self.tabs[-1]

    def shells(self):
        """The programs directly below the terminal."""
        return [int(child) for child in Path(f"/proc/{self.process.pid}/task/{self.process.pid}/children").read_text().split()]


class Tab(Desk):
    """A shell that stays open all day."""

    keeps_history, clear = True, "true"

    def __init__(self, day, owner, name, position):
        self.day, self.owner, self.name, self.position = day, owner, name, position
        self.session, self.keep, self.rng, self.terminal, self.keyboard = day.session, day.keep, day.rng, day.terminal, day.keyboard
        self.workspace, self.history_lines, self.process, self.pid = owner.workspace, owner.lines, owner.process, owner.process.pid
        self.home = day.home / "tabs" / name
        self.job, self.left = None, None
        self.beats = 1
        self.wait(lambda: self.beat()[0] == 1, f"the shell of {name}")
        time.sleep(0.3)

    pointer = property(lambda self: self.day.pointer)
    tab_count = property(lambda self: len(self.owner.tabs))

    def renew_pointer(self):
        self.day.renew_pointer()

    def cell(self, column, row):
        return f"move {PADDING + column * everyday.CELL_WIDTH + 4} {TITLE_HEIGHT + PADDING + row * everyday.CELL_HEIGHT + 9}"

    def window(self, command):
        self.session.message(f"[pid={self.pid}] {command}")

    def shell(self):
        return int((self.home / ".shell").read_text())

    def rows(self):
        terminal = os.open(f"/proc/{self.shell()}/fd/0", os.O_RDWR | os.O_NOCTTY)
        try:
            return struct.unpack("4H", fcntl.ioctl(terminal, termios.TIOCGWINSZ, bytes(8)))[0]
        finally:
            os.close(terminal)

    def show(self, command, lines):
        """Below other lines, without clearing anything. The prompt takes two more."""
        self.run(f"seq 60; {command}")
        return self.rows() - 2 - lines

    def look(self):
        """The window without its title bar, whose titles come from the programs of all tabs."""
        self.mouse(self.cell(61, 35), self.cell(60, 35))
        time.sleep(0.05)
        picture = self.screenshot()
        header = f"P6\n{WIDTH} {HEIGHT}\n255\n".encode()
        if not picture.startswith(header):
            raise Failure(f"a picture that begins with {picture[:20]!r}")
        return picture[len(header) + TITLE_HEIGHT * WIDTH * 3:]

    def looks_like(self, picture, what):
        deadline = time.monotonic() + 3
        while (now := self.look()) != picture:
            if time.monotonic() > deadline:
                number = len(self.day.failures) + 1
                for name, pixels in (("expected", picture), ("actual", now)):
                    (self.keep / f"failure-{number}-{name}.ppm").write_bytes(f"P6\n{WIDTH} {HEIGHT - TITLE_HEIGHT}\n255\n".encode() + pixels)
                raise Failure(f"{what} does not look the same")
            time.sleep(0.1)

    def temporary(self, command):
        """Another tab at the end of the window, for something that is not kept."""
        # Their number can stay the same, if another one ends just then.
        before = set(self.owner.shells())
        self.press("leftctrl", "leftshift", "t")
        self.wait(lambda: set(self.owner.shells()) - before, "another tab")
        time.sleep(0.5)
        self.type(command + "\n")

    def back(self, count=None):
        """After temporary tabs."""
        self.wait(lambda: len(self.owner.shells()) == (count or len(self.owner.tabs)), "the end of the other tabs")
        self.press("leftalt", str(self.position))
        time.sleep(0.2)

    def recover(self):
        known = {tab.shell() for tab in self.owner.tabs} | set(self.owner.standing.values())
        for shell in self.owner.shells():
            if shell not in known:
                os.kill(shell, signal.SIGKILL)
        self.owner.layout += 1
        self.job = self.left = None
        self.session.message(f"workspace {self.workspace}")
        self.window("focus")
        time.sleep(0.3)
        self.press("leftalt", str(self.position))
        self.owner.shown = self
        if self.owner.standing:
            self.to_shell()
        super().recover()

    # Panes that stay

    def to_shell(self):
        """The shell is in the upper left corner."""
        for name in ("left", "left", "up", "up"):
            self.press("leftctrl", "leftshift", name)
        time.sleep(0.05)

    def stand(self, place, key):
        """Opens a pane next to the active one, for something that never ends."""
        before = set(self.owner.shells())
        self.press("leftctrl", "leftshift", key)
        self.wait(lambda: len(self.owner.shells()) == len(before) + 1, "another pane")
        self.owner.standing[self.name, place] = next(iter(set(self.owner.shells()) - before))
        time.sleep(0.5)
        self.type(STANDING[self.name][place] + "\n")


# ---- Jobs that go on while something else is done ----

class Job:
    def __init__(self, tab, name, command, stop=None, seconds=400):
        self.tab, self.name, self.stop, self.seconds = tab, name, stop, seconds
        self.begin = time.monotonic()
        self.result = None
        if not stop:
            # What it prints last, and not what is typed.
            a, b = tab.rng.randrange(10**4, 10**5), tab.rng.randrange(10**4, 10**5)
            command, self.result = f"{command}; echo =$(({a} * {b}))=", f"={a * b}="
        tab.type(command + "\n")

    def ended(self):
        return not self.stop and self.tab.beat()[0] > self.tab.beats

    def finish(self):
        """Ends it, or waits until it does."""
        d = self.tab
        if self.stop:
            self.stop(d)
            d.returned(self.name, None)
        else:
            d.returned(self.name, seconds=self.seconds)
            time.sleep(0.2)
            d.search(self.result)
        d.job = None


# What a program reads from the terminal, to know after a failure whether a key has reached it. Into a pipe strace writes every line at once.
TRACED = "strace -tt -o '|cat >keys.strace' -P $(tty) -e trace=read,ioctl,pselect6 " if shutil.which("strace") else ""


def interrupt(d):
    d.press("leftctrl", "c")


def quit_program(d):
    d.type("q")


def quit_tmux(d):
    d.press("leftctrl", "b")
    d.press("leftshift", "semicolon")
    time.sleep(0.3)
    d.type("kill-server\n")


def start_job(d):
    seed = d.rng.randrange(10**6)
    choices = [
        ("an agent", f"python3 -I agent.py {seed} {d.rng.randrange(600, 2500)} 0.05", None),
        ("a build", f"python3 -I work.py {seed} {d.rng.randrange(200, 1500)}", None),
        ("a build that is written down", f"python3 -I work.py {seed} {d.rng.randrange(200, 1500)} 2>&1 | tee build.log", None),
        ("a count", f"seq {d.rng.randrange(10**5, 3 * 10**6)}; sleep {d.rng.randrange(5, 60)}", None),
        ("a monitor in batches", f"top -b -d 0.5 -n {d.rng.randrange(20, 150)}", None),
        ("a loop", f"for i in {{1..{d.rng.randrange(100, 900)}}}; do date; sleep 0.1; done", None),
        ("a flood", f"timeout {d.rng.randrange(3, 15)} yes 'warning: the same line again and again'; true", None),
        ("a log", "(while sleep 0.05; do echo \"$(date) GET /index.html 200\"; done) >server.log & sleep 0.5; python3 -I follow.py server.log", lambda d: (interrupt(d), time.sleep(0.3), d.returned("the log", None), d.type("kill %1; wait\n"))),
        ("top", TRACED + "top -d 0.5", quit_program),
        ("watch", "watch -n 0.5 'date; ps aux | tail -20'", interrupt),
        ("less", "less /etc/services", quit_program),
        ("tmux", "tmux -L work -f /dev/null new-session 'while sleep 0.05; do date; done' ';' split-window -h 'top -d 0.5' ';' split-window 'bash --norc --noprofile'", quit_tmux),
    ]
    if shutil.which("htop"):
        choices.append(("htop", "htop --delay=5", quit_program))
    d.job = Job(d, *d.rng.choice(choices))


# ---- More activities ----

def standing(d):
    """In a tab where something runs in three other panes, all day."""
    keys = ("leftctrl", "leftshift")

    def go():
        for name in d.rng.choice((["right"], ["down"], ["right", "down"])):
            d.press(*keys, name)

    def lines():
        moves = [d.rng.choice(("left", "right", "up", "down")) for _ in range(6)]
        for name in moves + [{"left": "right", "right": "left", "up": "down", "down": "up"}[name] for name in reversed(moves)]:
            d.press("leftalt", "leftshift", name)

    def reading():
        go()
        for name in d.rng.choices(["pageup", "pageup", "pagedown", "home"], k=6):
            d.press("leftshift", name)
            d.pause()
        d.press("leftshift", "end")

    def looking_for():
        go()
        d.press(*keys, "f")
        d.type(d.rng.choice(("a", "main", "20", "size")))
        for _ in range(4):
            d.press("enter")
            d.pause()
        d.press("esc")
        d.press("leftshift", "end")

    def alone():
        go()
        d.press(*keys, "enter")
        d.pause(0.5, 3)
        d.press(*keys, "enter")

    def with_the_mouse():
        x, y = WIDTH - 200, d.rng.choice((200, HEIGHT - 200))
        d.mouse(f"move {x} {y}", "scroll -3", "scroll 2", "scroll 1", "press", f"move {x - 150} {y + 60}", "release")
        d.copy()
        # The pane was scrolled, and would show the same lines from now on.
        d.press("leftshift", "end")

    def another():
        before = len(d.owner.shells())
        d.press(*keys, d.rng.choice("oe"))
        d.wait(lambda: len(d.owner.shells()) == before + 1, "one more pane")
        time.sleep(0.5)
        d.type("seq 3000; exit\n")
        d.wait(lambda: len(d.owner.shells()) == before, "the end of a pane")

    def again():
        """The one below the shell is closed, and opened again."""
        before = len(d.owner.shells())
        d.press(*keys, "down")
        d.press(*keys, "w")
        time.sleep(0.5)
        if len(d.owner.shells()) != before:
            raise Failure("a pane was closed without a question")
        d.press(*keys, "w")
        d.wait(lambda: len(d.owner.shells()) == before - 1, "the end of a pane")
        time.sleep(0.2)
        d.to_shell()
        d.stand(2, "e")

    def command():
        d.run(d.rng.choice(everyday.COMMANDS + everyday.PIPELINES), None)

    for action in d.rng.choices([lines, reading, looking_for, alone, with_the_mouse, another, again, command, command, command], k=d.rng.randrange(4, 9)):
        action()
        d.to_shell()
        d.pause()
    # Something moves, at the latest when the agents have rested, who may do so at the same time.
    picture = d.look()
    d.wait(lambda: d.look() != picture, "something that moves", 90)
    if ended := set(d.owner.standing.values()) - set(d.owner.shells()):
        raise Failure(f"{len(ended)} panes have ended by themselves")


def juggling(d):
    """Many more tabs for a while, all of them busy, and quickly from one to the next."""
    count = d.rng.randrange(5, 13)
    for _ in range(count):
        seconds = d.rng.randrange(5, 10)
        d.temporary(d.rng.choice((f"timeout --foreground {seconds} top -d 0.2", f"timeout {seconds} yes 'the same line'", f"seq 2000000; sleep {seconds}", f"python3 -I agent.py {seconds} 300 0.02", "ls -R /usr/share | head -100000")) + "; exit")
    for _ in range(d.rng.randrange(20, 60)):
        d.press(*d.rng.choice([("leftctrl", "tab"), ("leftctrl", "leftshift", "tab"), ("leftctrl", "pagedown"), ("leftalt", str(d.rng.randrange(1, 10)))]))
        d.pause(0, 0.15)
    d.wait(lambda: len(d.owner.shells()) == len(d.owner.tabs), "the end of many tabs", 60)
    d.press("leftalt", str(d.position))
    time.sleep(0.2)


# How each is started, and the keys: names of keys, or text.
TOOLS = {
    "lazygit": ("lazygit --path tools", [["2"], ["enter"], ["esc"], ["4"], "jj", "q"]),
    "tig": ("(cd tools && tig)", ["jj", ["enter"], ["space"], "Q"]),
    "fzf": ("seq 20000 | fzf --multi --border --preview 'seq {}'", ["77", ["up"], ["up"], ["tab"], ["enter"]]),
    "mc": ("mc --nosubshell tools /usr/share", [["down"], ["tab"], ["end"], ["tab"], ["f9"], ["esc"], ["esc"], ["f10"]]),
    "ranger": ("ranger --clean tools", ["jj", ["pagedown"], "q"]),
    "btop": ("btop --force-utf", [["down"], ["down"], "q"]),
    "delta": ("git -C tools -c color.ui=always diff | delta --paging=never --side-by-side --line-numbers --width 120", []),
    "gdb": ("gdb -q -nx -tui -ex 'layout asm' /bin/true", ["info registers\n", "quit\n"]),
}


def tools(d):
    """Programs that fill the screen, as people have them for Git and for files."""
    d.run("rm -rf tools; git init -q tools && seq 300 >tools/numbers.c && git -C tools add . && git -C tools commit -qm One && sed -i 's/^1/one/' tools/numbers.c")
    for name in d.rng.sample(sorted(TOOLS), 3):
        command, keys = TOOLS[name]
        if not shutil.which(name):
            continue
        d.type(command + "\n")
        time.sleep(1.5 if keys else 0)
        for key in keys:
            d.type(key) if isinstance(key, str) else d.press(*key)
            d.pause(0.3, 0.8)
        d.returned(name, None)
        # Otherwise some keys were left for the shell.
        d.run("true")


def wreck(d):
    """Random bytes, in a tab that is thrown away afterwards."""
    d.temporary(f"python3 -I garbage.py {d.rng.randrange(10**6)}; echo survived >wreck.txt; exit")
    d.file("wreck.txt", "survived\n")
    d.back()


def arranging(d):
    """Tabs are moved and closed, also while something runs in them."""
    d.temporary("sleep 1000")
    time.sleep(0.3)
    for name in d.rng.choice((["pageup", "pageup", "pagedown"], ["pageup"], [])):
        d.press("leftctrl", "leftshift", name)
        time.sleep(0.05)
    before = len(d.owner.shells())
    d.press("leftctrl", "leftshift", "w")
    time.sleep(0.4)
    if len(d.owner.shells()) != before:
        raise Failure("a tab was closed without a question")
    d.press("leftctrl", "leftshift", "w")
    d.back()


def beside(d):
    """Two windows side by side, and work in both."""
    others = [owner for owner in d.day.owners if owner is not d.owner]
    if not others:
        return
    other = d.rng.choice(others).shown
    other.window(f"move to workspace {d.workspace}")
    try:
        for _ in range(d.rng.randrange(1, 4)):
            if not other.job and other.name != "notes":
                other.window("focus")
                time.sleep(0.2)
                other.run(d.rng.choice(everyday.COMMANDS + everyday.PIPELINES), None)
            d.window("focus")
            time.sleep(0.2)
            d.run(d.rng.choice(everyday.COMMANDS + everyday.PIPELINES), None)
            d.pause()
    finally:
        other.window(f"move to workspace {other.workspace}")
        d.session.message(f"workspace {d.workspace}")
        d.window("focus")
        other.owner.layout += 1
        time.sleep(0.3)


# What runs in panes: something that comes to rest, or something that never does.
QUIET = ["seq 300", "ls --color=always /usr/bin | head -200", "printf '\\e[44m%s\\e[m\\n' {1..400} | column", "cat /etc/services"]
RESTLESS = ["top -d 0.5", "while sleep 0.02; do date; done", "while :; do seq 1000; done", "while sleep 0.1; do printf '\\e[?2026h\\e[H\\e[2J'; seq 60; printf '\\e[?2026l'; done"]


def splitting(d):
    """Panes with something in them next to the shell, which goes on working."""
    before = len(d.owner.shells())
    quiet = d.rng.random() < 0.5
    count = d.rng.randrange(1, 4)
    keys = ("leftctrl", "leftshift")

    columns = itertools.cycle(range(1, 7))

    def first():
        # The shell stays in the upper left corner. Clicks into the same cell would select a word or a line.
        d.mouse(d.cell(next(columns), 1), "press", "release")

    def other_pane():
        d.press(*keys, "right")
        d.press(*keys, "down")

    def alone():
        d.press(*keys, "enter")
        d.run(d.rng.choice(everyday.COMMANDS), None)
        d.press(*keys, "enter")

    for i in range(count):
        d.press(*keys, d.rng.choice("oe"))
        d.wait(lambda: len(d.owner.shells()) == before + i + 1, "another pane")
        time.sleep(0.5)
        d.type(d.rng.choice(QUIET if quiet else RESTLESS) + "\n")
        d.pause()
    for _ in range(d.rng.randrange(3, 7)):
        first()
        d.rng.choice((
            lambda: d.run(d.rng.choice(everyday.COMMANDS + everyday.PIPELINES), None),
            lambda: [d.press("leftalt", "leftshift", d.rng.choice(("left", "right", "up", "down"))) for _ in range(5)],
            lambda: d.mouse(f"move {WIDTH - 100} {HEIGHT - 100}", "scroll -3", "scroll 2", "scroll 1"),
            lambda: (d.temporary("seq 50; exit"), d.back(before + count)),
            other_pane, alone,
        ))()
        d.pause()
    first()
    if quiet:
        time.sleep(0.5)
        picture = d.look()
        # Alone and together again, after which everything is drawn anew.
        d.press(*keys, "enter")
        d.press(*keys, "enter")
        d.looks_like(picture, "the panes")
    for left in reversed(range(count)):
        first()
        other_pane()
        d.press(*keys, "w")
        if not quiet:
            time.sleep(0.4)
            # Also between two commands of a loop, when the shell has the terminal itself.
            if len(d.owner.shells()) != before + left + 1:
                raise Failure("a pane was closed without a question")
            d.press(*keys, "w")
        d.wait(lambda: len(d.owner.shells()) == before + left, "the end of a pane")
        time.sleep(0.1)


def reach_servers(home):
    """Makes a configuration of ssh in which every server is an sshd for one connection, and a list with two more."""
    (home / ".ssh").mkdir(mode=0o700)
    (home / "bin").mkdir()
    (home / "far").mkdir()
    (home / "far" / "logins").touch()
    for name in ("host", "key"):
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(home / ".ssh" / name)], check=True, timeout=20)
    (home / ".ssh" / "known").write_text("server " + (home / ".ssh" / "host.pub").read_text())
    (home / ".ssh" / "sshd_config").write_text(f"HostKey {home}/.ssh/host\nAuthorizedKeysFile {home}/.ssh/key.pub\nSetEnv HOME={home}/far\nStrictModes no\nUsePAM no\n"
                                               "PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitUserRC no\nPidFile none\n"
                                               f"ForceCommand cd {home}/far; echo $PPID >>logins; exec bash --norc --noprofile\n")
    user = subprocess.run(["id", "-un"], capture_output=True, text=True, check=True).stdout.strip()
    (home / ".ssh" / "config").write_text(f"Host web\n  HostName 203.0.113.7\nHost db backup\n  Port 2222\nHost *\n  User {user}\n  HostKeyAlias server\n  IdentityFile {home}/.ssh/key\n  IdentityAgent none\n"
                                          f"  IdentitiesOnly yes\n  UserKnownHostsFile {home}/.ssh/known\n  GlobalKnownHostsFile /dev/null\n  StrictHostKeyChecking yes\n"
                                          f"  ProxyCommand /usr/sbin/sshd -i -f {home}/.ssh/sshd_config -E {home}/.ssh/sshd.log\n")
    # The home directory of ssh is that of the account, whatever the variable says.
    (home / "bin" / "ssh").write_text(f'#!/bin/sh\nexec {shutil.which("ssh")} -F {home}/.ssh/config "$@"\n')
    (home / "bin" / "ssh").chmod(0o755)


SERVERS = """# Servers of the day
[production]
address = "198.51.100.4"
color = "#c94f4f"

[staging]
address = "198.51.100.5"
port = 2200
color = "#5fb36b"

[web]
color = "#4fa3e0"
"""


def connecting(d):
    """A server from the list. Its connection breaks and comes back, and somebody needs it twice."""
    home, keys = d.day.home, ("leftctrl", "leftshift")
    far, file = home / "far", Path(d.session.environment["XDG_CONFIG_HOME"]) / "baremtty" / "servers.toml"
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(SERVERS)
    others = set(d.owner.shells())
    before = len(others)

    def logins():
        return (far / "logins").read_text().split()

    def connected(action, programs):
        count = len(logins())
        action()
        d.wait(lambda: len(logins()) == count + 1 and len(d.owner.shells()) == before + programs, "a login")
        time.sleep(0.5)
        work()

    def work():
        """What is typed arrives on the other side, whatever was printed before."""
        number = d.rng.randrange(10**6)
        d.type(d.rng.choice(("seq 3000", "ls -la --color=always /etc", "cat /etc/services", "true")) + "\n")
        d.type(f"echo {number} >here.txt\n")
        d.wait(lambda: (far / "here.txt").exists() and (far / "here.txt").read_text() == f"{number}\n", "the other side")
        d.pause()

    def adding():
        """One more in the list, which is removed again."""
        name = f"new {d.rng.randrange(1000)}"
        d.press(*keys, "s")
        d.type(f"someone@192.0.2.{d.rng.randrange(255)}")
        d.press("leftctrl", "n")
        d.type(name + "\n")
        d.wait(lambda: f'["{name}"]' in file.read_text(), "the new server in the file")
        d.pause()
        d.press("delete")
        d.press("delete")
        d.wait(lambda: file.read_text().strip() == SERVERS.strip(), "the file as it was")
        d.press("esc")

    way = d.rng.choice((("enter",), (*keys, "o"), (*keys, "e")))

    def choose():
        d.press(*keys, "s")
        d.type(d.rng.choice(("web", "db", "backup", "prod", "198 5", "203.0")))
        d.pause(0.05, 0.3)
        d.press(*way)

    try:
        if d.rng.random() < 0.4:
            adding()
        connected(choose, 1)
        for _ in range(d.rng.randrange(3)):
            os.kill(int(logins()[-1]), signal.SIGKILL)
            d.wait(lambda: len(d.owner.shells()) == before, "the end of the connection")
            time.sleep(0.3)
            d.type("nobody reads this")
            connected(lambda: d.press("enter"), 1)
        if d.rng.random() < 0.5:
            connected(lambda: d.press(*keys, "d"), 2)
            d.type("exit\n")
            d.wait(lambda: len(d.owner.shells()) == before + 1, "the end of the second connection")
            time.sleep(0.3)
            if way != ("enter",):
                # Now the last tab is shown, and not the one with the pane.
                d.press("leftalt", str(d.position))
                time.sleep(0.2)
            work()
        if d.rng.random() < 0.3:
            os.kill((set(d.owner.shells()) - others).pop(), signal.SIGKILL)
            d.wait(lambda: len(d.owner.shells()) == before, "the end of ssh")
            time.sleep(0.3)
            d.press("leftctrl", "d")
        else:
            d.type("exit\n")
        d.back(before)
    except Failure as problem:
        # A pane without a program stays, and nobody knows which one receives input.
        raise Lost(str(problem)) from problem


def building(d):
    """A small program in C, first with a mistake."""
    d.run("mkdir -p program")
    for i in range(8):
        (d.home / "program" / f"part{i}.c").write_text(f"#include <stdio.h>\nint part{i}(int größe) {{ int unused; return größe * {i}; }}\n")
    (d.home / "program" / "main.c").write_text("#include <stdio.h>\n" + "".join(f"int part{i}(int);\n" for i in range(8)) + "int main(void) { int sum = 0;\n" + "".join(f"sum += part{i}(2);\n" for i in range(8)) + 'printf("%d\\n", sum) }\n')
    (d.home / "program" / "Makefile").write_text("CFLAGS = -Wall -Wextra -fdiagnostics-color=always\nOBJECTS = main.o " + " ".join(f"part{i}.o" for i in range(8)) + "\nprogram: $(OBJECTS)\n\t$(CC) -o $@ $(OBJECTS)\nclean:\n\trm -f *.o program\n")
    d.run("make -C program clean; make -k -j2 -C program", 2)
    d.run("sed -i 's/sum) }/sum); }/' program/main.c")
    d.run("make -j2 -C program && program/program >sum.txt")
    d.file("sum.txt", "56\n")


def viewing(d):
    """Pictures from files, with programs that people use for that."""
    viewers = [command for command in ("kitten icat", "chafa -f kitty", "timg -pk") if shutil.which(command.split()[0])]
    d.run(f"python3 -I draw.py {d.rng.randrange(10**6)} picture.png")
    d.run(f"{d.rng.choice(viewers)} picture.png")


def oldest(d):
    """The history has exactly as many lines as it should."""
    count = d.history_lines + d.rng.randrange(1000, 9000)
    d.run(f"seq {count}")
    d.press("leftshift", "home")
    time.sleep(0.2)
    d.click(*map(int, d.cell(0, 0).split()[1:]), times=3)
    d.same("the oldest line", d.copy().rstrip("\n"), str(count + 2 - d.rows() - d.history_lines + 1))
    d.press("leftshift", "end")
    time.sleep(0.6)
    d.mouse(d.cell(60, 30))


def thinking(d):
    """Reading and thinking, while the jobs go on."""
    time.sleep(d.rng.uniform(5, 25))


INSTEAD = {everyday.garbage: wreck, everyday.idling: thinking}
ACTIVITIES = [INSTEAD.get(activity, activity) for activity in everyday.ACTIVITIES] + [arranging, beside, splitting, connecting, building, viewing, oldest]
HARD_ACTIVITIES = [juggling, tools, connecting, connecting] + [standing] * 5
NEEDS = everyday.NEEDS | {connecting: ["/usr/sbin/sshd", "ssh", "ssh-keygen"], building: ["make", "gcc"], viewing: ["kitten"], tools: ["git"]}
# After these the lines may be broken elsewhere: in this window, or in all of them.
CHANGE_WINDOW = [everyday.agent, everyday.multiplexer, everyday.ssh, everyday.resizing, everyday.zooming, everyday.fullscreen, everyday.dropping, everyday.windows, everyday.screens, beside, connecting]
CHANGE_ALL = [everyday.scales]


class Day:
    def __init__(self, session, terminal, keep, seed, hard=False):
        from virtual_keyboard import VirtualKeyboard

        self.session, self.terminal, self.keep, self.rng = session, terminal, keep, random.Random(seed)
        self.home = session.directory / "home"
        (self.home / "tabs").mkdir(parents=True)
        (self.home / ".bashrc").write_text(BASHRC)
        session.environment |= {"HOME": str(self.home), "SHELL": "/bin/bash", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8"}
        if all(shutil.which(program) for program in NEEDS[connecting]):
            reach_servers(self.home)
            session.environment["PATH"] = f"{self.home}/bin:{session.environment.get('PATH') or os.environ['PATH']}"
        self.keyboard, self.pointer = VirtualKeyboard("us", session.environment), None
        self.messages = open(keep / "terminal.log", "w")
        self.failures, self.rows, self.done = [], [], {}
        self.same, self.top, self.notes = None, None, []
        self.returns = self.jobs = self.switches = 0
        self.way = "at first"
        self.rounds = 0
        self.renew_pointer()
        self.owners = []
        for number, (name, lines, tabs) in enumerate(HARD_WINDOWS if hard else WINDOWS, 1):
            self.owners.append(Owner(self, number, name, lines, tabs))
            self.owners[-1].more_tabs(tabs[1:])
        self.most_jobs = HARD_JOBS if hard else MOST_JOBS
        # A window that has something to do all day.
        self.cockpit = None
        if hard:
            self.cockpit = Owner(self, len(self.owners) + 1, "standing", STANDING_LINES, list(STANDING))
            self.cockpit.more_tabs(list(STANDING)[1:])
        self.owner = self.cockpit or self.owners[-1]
        self.begin = time.monotonic()

    # Hands

    renew_pointer = Desk.renew_pointer

    def keyboard_keys(self, *names):
        Desk.press(self, *names)

    def announce(self, name):
        """Tells the next shell which tab it belongs to."""
        home = self.home / "tabs" / name
        home.mkdir()
        for file, text in (everyday.SCRIPTS | SCRIPTS).items():
            (home / file).write_text(text)
        (home / "rc").write_text(everyday.RC)
        (self.home / ".next").write_text(name + "\n")

    # Tabs

    def tabs(self):
        return [tab for owner in self.owners for tab in owner.tabs]

    def shown(self):
        return self.owner.shown

    def begin_standing(self):
        for tab in self.cockpit.tabs:
            self.go(tab)
            tab.stand(0, "o")
            tab.stand(1, "e")
            tab.press("leftctrl", "leftshift", "left")
            tab.stand(2, "e")
            tab.to_shell()
            tab.run("true")

    def leave(self):
        tab = self.shown()
        if not tab.job and tab.owner is not self.cockpit:
            time.sleep(0.1)
            tab.left = tab.look(), tab.owner.layout

    def go(self, tab):
        """To another tab, in one of the ways there are."""
        if tab is self.shown():
            return
        self.leave()
        self.switches += 1
        self.way = f"from {self.owner.name}/{self.shown().name}"
        owner = tab.owner
        if owner is not self.owner:
            self.session.message(f"workspace {owner.workspace}")
            self.owner = owner
            time.sleep(0.1)
        if tab is not owner.shown:
            steps, count = tab.position - owner.shown.position, len(owner.tabs)
            way = self.rng.randrange(4)
            self.way += ", " + ("Ctrl+Tab", "Ctrl+PageUp", "a click", "Alt and its number")[way]
            if way == 0:
                for _ in range(steps % count):
                    self.keyboard_keys("leftctrl", "tab")
            elif way == 1:
                for _ in range(-steps % count):
                    self.keyboard_keys("leftctrl", "pageup")
            elif way == 2:
                width = min((WIDTH - BUTTON_WIDTH) // count, TAB_WIDTH)
                tab.click((tab.position - 1) * width + width // 3, TITLE_HEIGHT // 2)
            else:
                self.keyboard_keys("leftalt", str(tab.position))
            owner.shown = tab
        time.sleep(0.1)
        if not tab.job and tab.left and tab.left[1] == owner.layout:
            tab.looks_like(tab.left[0], f"the tab {tab.name}")
            self.returns += 1

    def attend(self, tab, until_the_end=False):
        """Looks at a job, and ends what is done."""
        job = tab.job
        if until_the_end or job.ended() or (job.stop and self.rng.random() < 0.6):
            job.finish()
            tab.run("true")
            self.jobs += 1
            return
        for _ in range(self.rng.randrange(4)):
            tab.mouse(tab.cell(30, 20), f"scroll {self.rng.choice((-3, 3))}")
            tab.pause()
        tab.pause(0.5, 3)
        tab.alive()

    # What is done

    def attempt(self, name, tab, action):
        """Does something, and goes on whatever comes of it."""
        start = time.monotonic()
        times = self.done.setdefault(name, [0, 0])
        times[0] += 1
        try:
            action()
        except Lost as problem:
            times[1] += 1
            self.failed(name, tab, problem)
            self.lose(tab.owner)
        except Exception as problem:  # also mistakes of the test itself, which must not end a long run
            times[1] += 1
            if not isinstance(problem, Failure):
                print(traceback.format_exc(), file=self.log)
            self.failed(name, tab, problem if isinstance(problem, Failure) else repr(problem))
            try:
                tab.recover()
            except Exception as lost:
                self.failed("recovery", tab, lost)
                self.lose(tab.owner)
        print(f"  {time.monotonic() - self.begin:7.0f} s  {tab.owner.name}/{tab.name}: {name} took {time.monotonic() - start:.1f} s", file=self.log)

    def failed(self, name, tab, problem):
        self.failures.append({"round": self.rounds + 1, "activity": name, "tab": f"{tab.owner.name}/{tab.name}", "after": round(time.monotonic() - self.begin), "problem": str(problem)})
        self.say(f"FAIL {name} in {tab.owner.name}/{tab.name}, round {self.rounds + 1}, after {time.monotonic() - self.begin:.0f} s: {problem}")
        print(f"     the last change of the tab: {self.way}", file=self.log)
        if (trace := tab.home / "keys.strace").exists():
            shutil.copy(trace, self.keep / f"failure-{len(self.failures)}.strace")
        try:
            subprocess.run(["grim", str(self.keep / f"failure-{len(self.failures)}.png")], env=self.session.environment, timeout=20, check=False)
        except subprocess.TimeoutExpired:
            self.say("     no picture, the compositor does not answer")

    def lose(self, owner):
        """Goes on without a window that has ended or does not answer."""
        self.say(f"the window {owner.name} is lost, status {owner.process.poll()}")
        time.sleep(0.5)
        if (status := self.session.sway.poll()) is not None:
            self.say(f"the compositor has ended with status {status}, so this says nothing about the terminal")
        self.owners = [other for other in self.owners if other is not owner]
        if owner is self.cockpit:
            self.cockpit = None
        if self.owners:
            self.owner = self.owners[0]
            self.session.message(f"workspace {self.owner.workspace}")
            time.sleep(0.3)

    def do(self, activity):
        """One thing in some tab, often in the one that is shown."""
        busy = [tab for tab in self.tabs() if tab.job]
        if busy and self.rng.random() < 0.4:
            tab = self.rng.choice(busy)
            self.attempt("looking after a job", tab, lambda: (self.go(tab), self.attend(tab)))
        free = [tab for tab in self.tabs() if not tab.job and tab.name != "notes"]
        if not free:
            return
        tab = self.shown() if self.shown() in free and self.rng.random() < 0.35 else self.rng.choice(free)
        if activity is standing:
            if not self.cockpit:
                return
            tab = self.rng.choice(self.cockpit.tabs)

        def act():
            self.go(tab)
            for owner in self.owners if activity in CHANGE_ALL else [tab.owner] if activity in CHANGE_WINDOW else []:
                owner.layout += 1
            activity(tab)
            # Whatever was left behind would come before this.
            tab.run("python3 -I modes.py")

        self.attempt(activity.__name__, tab, act)
        if tab in self.tabs() and len(busy) < self.most_jobs and self.rng.random() < 0.35:
            self.attempt("starting a job", tab, lambda: (self.go(tab), start_job(tab), tab.pause(0.3, 2)))
        time.sleep(self.rng.uniform(0.2, 1.5))

    def finish_jobs(self):
        for tab in self.tabs():
            if tab.job and tab in self.tabs():
                self.attempt("waiting for a job", tab, lambda: (self.go(tab), self.attend(tab, until_the_end=True)))

    # What was noted

    def take_notes(self):
        """Something short in the tab for notes, and a look at old ones."""
        tab = next((tab for tab in self.tabs() if tab.name == "notes"), None)
        if tab:
            self.attempt("notes", tab, lambda: (self.go(tab), self.note(tab)))

    def note(self, d):
        if not self.notes:
            d.run("cat rc; python3 -I pictures.py 7 keep; ls --color=always /etc | head -40")
        a, b = d.rng.randrange(10**4, 10**5), d.rng.randrange(10**4, 10**5)
        d.run(f"date; echo =$(({a} * {b}))=; ls -la --color=always /etc | shuf -n 25 --random-source=rc")
        self.notes.append(f"={a * b}=")
        for text in dict.fromkeys([self.notes[0], d.rng.choice(self.notes)]):
            d.search(text)
        d.press("leftshift", "home")
        time.sleep(0.3)
        # Not the scroll bar, which becomes shorter with every note.
        line, bar = WIDTH * 3, 12 * 3
        pixels = d.look()
        now = b"".join(pixels[at:at + line - bar] + bytes(bar) for at in range(0, len(pixels), line))
        d.press("leftshift", "end")
        # In the beginning the lines did not fill the history.
        if len(self.notes) == 3:
            self.top = now
        elif self.top and now != self.top:
            for name, picture in (("expected", self.top), ("actual", now)):
                (self.keep / f"top-{len(self.notes)}-{name}.ppm").write_bytes(f"P6\n{WIDTH} {HEIGHT - TITLE_HEIGHT}\n255\n".encode() + picture)
            self.top = now
            raise Failure("the oldest notes do not look the same")

    # What it costs

    def measure(self, owner, answer=0.0):
        from session import cpu_seconds, memory_of

        memory = memory_of(owner.process.pid)
        for line in Path(f"/proc/{owner.process.pid}/io").read_text().splitlines():
            if line.startswith("rchar:"):
                owner.read = int(line.split()[1])
        return {"round": self.rounds + 1, "seconds": round(time.monotonic() - self.begin), "window": owner.name, "anonymous_mib": round(memory["anonymous"] / 1024, 2),
                "private_mib": round(memory["private"] / 1024, 2), "peak_rss_mib": round(memory["peak_rss"] / 1024, 1), "swap_mib": round(memory["swap"] / 1024, 2),
                "files": memory["descriptors"], "threads": memory["threads"], "children": len(owner.shells()), "cpu_seconds": round(cpu_seconds(owner.process.pid), 1),
                "read_mib": round(owner.read / 2**20), "answer_ms": answer, "failures": len(self.failures)}

    def answer(self, d, times=9):
        """From Enter to the next prompt, the shell included. In milliseconds."""
        answers = []
        for _ in range(times):
            d.type(":")
            time.sleep(0.05)
            start = time.perf_counter()
            d.keyboard.key("enter", 1)
            while d.beat()[0] == d.beats and time.perf_counter() < start + 5:
                pass
            answers.append((time.perf_counter() - start) * 1000)
            d.keyboard.key("enter", 0)
            d.returned("nothing")
        return round(statistics.median(answers), 2)

    def end_of_round(self):
        from session import cpu_seconds, wakeups

        def picture(tab):
            self.go(tab)
            answers[tab.owner.name] = self.answer(tab)
            tab.type("python3 -I same.py\n")
            time.sleep(1)
            try:
                self.same = self.same or tab.look()
                tab.looks_like(self.same, "the picture")
            finally:
                tab.type("\n")
            tab.returned("the picture")

        answers = {}
        # How it feels while the others work.
        busy = sum(bool(tab.job) for tab in self.tabs())
        shown = self.shown()
        if not shown.job:
            self.attempt("answer during jobs", shown, lambda: answers.setdefault("busy", self.answer(shown)))
        self.finish_jobs()
        self.take_notes()
        for owner in list(self.owners):
            tab = self.rng.choice([tab for tab in owner.tabs if tab.name != "notes"])
            self.attempt("picture", tab, lambda: picture(tab))
        time.sleep(2)
        seconds = BREAK if self.cockpit and self.rounds % BREAK_AFTER == BREAK_AFTER - 1 else 5
        before = [(owner, cpu_seconds(owner.process.pid), wakeups(owner.process.pid)) for owner in self.owners]
        time.sleep(seconds)
        for owner, cpu, woken in before:
            cpu, woken = (cpu_seconds(owner.process.pid) - cpu) * 1000, wakeups(owner.process.pid) - woken
            if cpu > 2 * seconds / 5 or woken > 4 * seconds / 5:
                self.failed("idling", owner.shown, f"{cpu:.1f} ms and {woken} wakeups in {seconds} s while idle")
        if self.cockpit:
            read = self.cockpit.read
            self.measure(self.cockpit)
            if self.cockpit.read <= read:
                self.failed("standing", self.cockpit.shown, "nothing was read from the panes")
        rows = [self.measure(owner, answers.get(owner.name, 0.0)) for owner in self.windows()]
        self.rows += rows
        self.table.writerows(row.values() for row in rows)
        self.say(f"round {self.rounds + 1} after {time.monotonic() - self.begin:.0f} s: " + ", ".join(f"{row['window']} {row['anonymous_mib']} MiB {row['answer_ms']} ms" for row in rows)
                 + f"; {answers.get('busy', '-')} ms with {busy} jobs; {sum(row['read_mib'] for row in rows)} MiB read, {len(self.failures)} failures")
        self.renew_pointer()
        self.rounds += 1

    def windows(self):
        return self.owners + [self.cockpit] * bool(self.cockpit)

    def clear_everything(self):
        """At last. What is left afterwards belongs to no line and no picture."""
        if self.cockpit:
            self.attempt("closing", self.cockpit.shown, self.end_standing)
        for tab in self.tabs() + (self.cockpit.tabs if self.cockpit else []):
            self.attempt("clearing", tab, lambda: (self.go(tab), tab.run("printf '\\e_Ga=d,d=A,q=2\\e\\\\\\e[H\\e[2J\\e[3J'")))
        time.sleep(1)
        return {owner.name: self.measure(owner) for owner in self.windows()}

    def end_standing(self):
        """Whatever ran all day ends, and its panes with it. The shells next to them stay."""
        owner = self.cockpit
        owner.shown.window("kill")
        time.sleep(1)
        if owner.process.poll() is not None:
            raise Lost("a window with 12 busy panes was closed without a question")
        for shell in owner.standing.values():
            os.kill(shell, signal.SIGKILL)
        subprocess.run(["tmux", "-L", "standing", "kill-server"], env=self.session.environment | {"TMUX_TMPDIR": str(self.home / "tabs" / "metrics")}, stderr=subprocess.DEVNULL, check=False)
        owner.shown.wait(lambda: len(owner.shells()) == len(owner.tabs), "the end of the panes")

    def close(self):
        """Every tab is closed by its shell, and the window with the last one."""
        self.owners, self.cockpit = self.windows(), None
        for owner in list(self.owners):
            for tab in reversed(list(owner.tabs)):
                tab.left = None
                self.go(tab)
                # The next one to be shown is the previous one, except for the last.
                tab.type("exit\n")
                owner.tabs.remove(tab)
                if owner.tabs:
                    tab.wait(lambda: len(owner.shells()) == len(owner.tabs), "the end of the tab")
                    owner.shown = owner.tabs[-1]
                    time.sleep(0.2)
            owner.process.wait(10)
            if owner.process.returncode != 0:
                self.failed("exit", tab, f"status {owner.process.returncode} instead of 0")
            self.owners.remove(owner)
            if self.owners:
                self.owner = self.owners[0]
                self.session.message(f"workspace {self.owner.workspace}")
                time.sleep(0.3)


def main():
    from session import Session, system

    options = dict(re.match(r"--(\w+)=(.*)", a).groups() for a in sys.argv[1:] if a.startswith("--"))
    terminal = os.path.abspath([a for a in sys.argv[1:] if not a.startswith("--")][0])
    minutes, seed = float(options.get("minutes", 5)), int(options.get("seed", 1))
    keep = Path(options.get("keep", ROOT / "build" / "workday"))
    keep.mkdir(parents=True, exist_ok=True)
    log = open(keep / "log.txt", "w", buffering=1)

    def say(text):
        print(text, flush=True)
        print(text, file=log)

    hard = bool(options.get("hard"))
    activities = ACTIVITIES + HARD_ACTIVITIES * hard
    if "only" in options:
        activities = [a for a in activities if a.__name__ in options["only"].split(",")]
    for activity in list(activities):
        if missing := [p for p in NEEDS.get(activity, []) if not shutil.which(p)]:
            say(f"without {activity.__name__}, for want of {', '.join(missing)}")
            activities = [a for a in activities if a != activity]

    with Session(WIDTH, HEIGHT, 60, software=True) as session, open(keep / "rounds.csv", "w", buffering=1) as table:
        day = Day(session, terminal, keep, seed, hard)
        day.log, day.say, day.table = log, say, csv.writer(table)
        machine = system()
        say(f"seed {seed}, {minutes:g} minutes, {len(activities)} activities, {len(day.windows())} windows with {sum(len(owner.tabs) for owner in day.windows())} tabs, {machine['compositor']}, started {machine['date']}")
        time.sleep(1)
        first = {owner.name: day.measure(owner) for owner in day.windows()}
        day.table.writerow(next(iter(first.values())))
        if hard:
            day.begin_standing()
        while day.owners and (not day.rounds or (time.monotonic() < day.begin + minutes * 60 and not (keep / "stop").exists())):
            order = list(activities)
            day.rng.shuffle(order)
            for activity in order:
                if day.owners and len(day.failures) < 40:
                    day.do(activity)
            if day.owners:
                day.end_of_round()
            if len(day.failures) >= 40:
                say("too many failures")
                break
        seconds = round(time.monotonic() - day.begin)
        last = {row["window"]: row for row in day.rows[-len(first):]}
        cleared = day.clear_everything()
        try:
            day.close()
        except Exception as problem:
            print(traceback.format_exc(), file=log)
            day.failed("closing", day.shown(), repr(problem))
        messages = [line for line in (keep / "terminal.log").read_text().splitlines() if line.strip()]

    def middle(rows, key):
        return round(statistics.median(row[key] for row in rows), 2) if rows else None

    summary = {"seed": seed, "seconds": seconds, "rounds": day.rounds, "activities": sum(count for count, _ in day.done.values()), "machine": machine, "windows": {},
               "switches": day.switches, "unchanged_on_return": day.returns, "jobs": day.jobs, "notes": len(day.notes),
               "done": {name: {"times": count, "failed": bad} for name, (count, bad) in sorted(day.done.items())}, "failures": day.failures, "messages": messages[-50:]}
    for name in first:
        rows = [row for row in day.rows if row["window"] == name]
        quarter = max(1, len(rows) // 4)
        keys = ("anonymous_mib", "files", "threads", "children", "answer_ms")
        summary["windows"][name] = {"empty_mib": first[name]["anonymous_mib"], "early": {key: middle(rows[1:1 + quarter] or rows, key) for key in keys}, "late": {key: middle(rows[-quarter:], key) for key in keys},
                                    "most_mib": max((row["anonymous_mib"] for row in rows), default=None), "last": last.get(name), "cleared_mib": cleared[name]["anonymous_mib"] if name in cleared else None}
    (keep / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
    say(f"{summary['activities']} things done in {day.rounds} rounds and {seconds} s, {day.switches} changes of the tab, {day.returns} of them compared, {day.jobs} jobs, {len(day.failures)} failures")
    for name, window in summary["windows"].items():
        say(f"{name}: {window['empty_mib']} MiB empty, {window['early']['anonymous_mib']} -> {window['late']['anonymous_mib']} MiB in use, at most {window['most_mib']}, {window['cleared_mib']} MiB after clearing; "
            f"files {window['early']['files']} -> {window['late']['files']}, answer {window['early']['answer_ms']} -> {window['late']['answer_ms']} ms")
    for line in messages[-10:]:
        say(f"the terminal said: {line}")
    say("FAIL" if day.failures else "PASS")
    sys.exit(bool(day.failures))


if __name__ == "__main__":
    main()
