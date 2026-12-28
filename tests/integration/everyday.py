#!/usr/bin/env python3
"""Uses one window for a long time, as a person would, and checks what comes of it.

usage: everyday.py [--minutes=N] [--seed=N] [--only=NAME,...] [--history=keep] [--keep=DIRECTORY] PATH_TO_BAREMTTY

An interactive Bash runs in the terminal, in a private sway. A virtual keyboard and a virtual pointer do
everything in ACTIVITIES in random order, with pauses: commands, editors, pagers, tmux, SSH, floods, random
bytes, copying, pasting, searching, dragging, resizing, other scales and screens. Programs that are not
installed are left out. Nothing of the user is read or written, HOME is an empty directory.

After every command the shell has to be back at its prompt, once and with the right exit status, so any key too
many or too few is noticed. Files, copied text and exit statuses are compared with what they have to be.
At the end of every round the same picture is shown and compared, and the memory is written down.

Some activities clear the screen and the history, as `clear` does. With --history=keep none of them does, for
those who never clear anything: the history is full from the beginning, and old lines only leave it at the top.

DIRECTORY, by default build/everyday, gets a log, one line of measurements per round (rounds.csv), pictures of
failures and a summary. After a failure the test goes on, unless the terminal is gone or no longer answers.
A file called `stop` in DIRECTORY ends the test after the current round.
"""
import csv
import json
import os
import random
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time
import traceback
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "tests" / "integration"
sys.dont_write_bytecode = True
sys.path[:0] = [str(ROOT / "benchmarks"), str(HERE)]

WIDTH, HEIGHT = 1280, 800
# With the default settings: DejaVu Sans Mono or a similar font of 15 pixels, and the padding.
CELL_WIDTH, CELL_HEIGHT, PADDING = 9, 18, 8

KEYS = {c: (c, False) for c in "abcdefghijklmnopqrstuvwxyz0123456789"} | {c.upper(): (c, True) for c in "abcdefghijklmnopqrstuvwxyz"}
for characters, shift in (("-minus =equal [leftbrace ]rightbrace \\backslash ;semicolon 'apostrophe `grave ,comma .dot /slash", False),
                          ("!1 @2 #3 $4 %5 ^6 &7 *8 (9 )0 _minus +equal {leftbrace }rightbrace |backslash :semicolon \"apostrophe ~grave <comma >dot ?slash", True)):
    KEYS |= {entry[0]: (entry[1:], shift) for entry in characters.split()}
KEYS |= {" ": ("space", False), "\n": ("enter", False), "\t": ("tab", False), "\x1b": ("esc", False)}

RC = r"""
PS1='\[\e[36m\]\w\[\e[m\]\n$ '
PROMPT_COMMAND='status=$?; printf "%s %s\n" $((beats += 1)) $status >"$HOME/.beat.new"; mv "$HOME/.beat.new" "$HOME/.beat"; printf "\e]2;%s\a" "$PWD"'
unset HISTFILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=Test GIT_COMMITTER_NAME=Test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_EMAIL=test@example.com
export LESSHISTFILE=- PAGER=less LESS=-R EDITOR=true
"""

# Programs that run inside of the terminal, written to files because nobody types them.
SCRIPTS = {
    # Random bytes can do anything to a terminal, except for keeping it from starting over.
    "garbage.py": r"""
import os, random, sys, termios, tty
before = termios.tcgetattr(0)
tty.setraw(0)
rng = random.Random(int(sys.argv[1]))
def write(data):
    while data: data = data[os.write(1, data):]
for _ in range(20): write(rng.randbytes(100_000))
write(b"\x18\x1b\\\x1bc\x1b[5;7H\x1b[6n")
answer = b""
while not answer.endswith(b"\x1b[5;7R"): answer += os.read(0, 65536)
write(b"\x1b[H\x1b[2J")
termios.tcsetattr(0, termios.TCSADRAIN, before)
""",
    # Pictures between lines of text, some of them replaced or removed.
    "pictures.py": r"""
import base64, random, sys, zlib
rng = random.Random(int(sys.argv[1]))
for i in range(rng.randrange(1, 9)):
    width, height = rng.randrange(1, 900), rng.randrange(1, 500)
    data = base64.b64encode(zlib.compress(b"".join(bytes((x * 255 // width, y * 255 // height, i * 30, 255 - i * 9)) for y in range(height) for x in range(width)), 1)).decode()
    keys = f"a=T,q=2,f=32,o=z,s={width},v={height}" + rng.choice(["", ",c=20", ",r=5", ",c=30,r=9", ",z=-1", ",C=1", f",i={rng.randrange(1, 4)}"])
    parts = [data[at:at + 4096] for at in range(0, len(data), 4096)]
    for at, part in enumerate(parts):
        sys.stdout.write(f"\033_G{keys if at == 0 else 'q=2'},m={int(at < len(parts) - 1)};{part}\033\\")
    print(f"\nwidth {width}, height {height}")
if rng.random() < 0.3 and sys.argv[2:] != ["keep"]: sys.stdout.write("\033_Ga=d,q=2\033\\")
""",
    # An agent for programming, imitated: a box below growing text, drawn again and again.
    "agent.py": r"""
import random, sys, time
rng = random.Random(int(sys.argv[1]))
steps, pause = (int(sys.argv[2]), float(sys.argv[3])) if sys.argv[2:] else (rng.randrange(150, 400), 0.012)
w = sys.stdout.write
words = "Reading writing `src/main.c` größe 世界 the function returns ─ 👩‍💻 error: warning test passed".split()
w("\x1b[?2004h\x1b[?25l")
shown = 0
for i in range(steps):
    text = " ".join(rng.choice(words) for _ in range(6))
    lines = [f"\x1b[38;2;215;119;87m{'✻✽✶✳✢·'[i % 6]}\x1b[39m \x1b[2mThinking… ({i}s)\x1b[22m", "╭" + "─" * 60 + "╮", "│ > " + "fix the bug"[: i % 12].ljust(57) + "│", "╰" + "─" * 60 + "╯"]
    w("\x1b[?2026h" + ("\x1b[2K\x1b[1A" * (shown - 1) + "\x1b[2K\x1b[G" if shown else ""))
    if rng.random() < 0.4: w(rng.choice(["", "\x1b[1m", "\x1b[48;2;34;92;43m+ ", "\x1b[48;2;122;41;54m- ", "\x1b[4:3m"]) + text + "\x1b[m\r\n")
    w("\r\n".join(lines) + "\x1b[?2026l"); sys.stdout.flush()
    shown = len(lines)
    time.sleep(pause)
w("\r\n\x1b[?25h\x1b[?2004l")
""",
    "colors.py": r"""
import random, sys
rng = random.Random(int(sys.argv[1]))
for i in range(256): print(f"\x1b[48;5;{i}m {i:3} ", end="\x1b[m\n" if i % 16 == 15 else "")
for y in range(200):
    print("".join(f"\x1b[38;2;{(x * 3 + y) % 256};{(y * 5) % 256};{rng.randrange(256)};48;2;{x * 2};{y};90m▀" for x in range(100)) + "\x1b[m")
for style in ("1", "2", "3", "4", "4:2", "4:3", "4:4", "4:5", "5", "7", "8", "9", "1;3;4:3;58;2;255;0;0"): print(f"\x1b[{style}mstyle {style} größe 世界 fi -> !=\x1b[m")
for i in range(300): print(f"\x1b]8;;https://example.com/{rng.randrange(10**6)}\x1b\\link {i}\x1b]8;;\x1b\\", end=" ")
print()
""",
    "unicode.py": r"""
import random, sys
rng = random.Random(int(sys.argv[1]))
ranges = [(0xC0, 0x24F), (0x370, 0x3FF), (0x400, 0x52F), (0x5D0, 0x5EA), (0x620, 0x64A), (0x904, 0x939), (0xE01, 0xE3A), (0x1100, 0x11FF), (0x2190, 0x2BFF), (0x3041, 0x30FF), (0x4E00, 0x9FFF), (0xAC00, 0xD7A3), (0x1F300, 0x1F64F), (0x1F680, 0x1F6FF)]
pieces = ["👨‍👩‍👧‍👦", "🇷🇴🇯🇵", "👍🏽", "❤️", "e\u0301", "क्षि", "ที่", "한글", "\u200d", "\ufe0f", "a\u0308\u0323"]
for _ in range(600):
    print("".join(rng.choice(pieces) if rng.random() < 0.1 else chr(rng.randint(*rng.choice(ranges))) for _ in range(rng.randrange(5, 90))))
""",
    # The same every time, with a history of the same length, because it shows in the scroll bar.
    "picture.py": r"""
import sys
w = sys.stdout.write
w("\x1bc" + "\x1b[3J" * (sys.argv[1] == "clear") + "\x1b[?25l" + "\r\n" * 300 + "\x1b[2J")
for row in range(1, 30): w(f"\x1b[{row};{row}H\x1b[3{row % 8};4{(row + 3) % 8}mrow {row} é 世界 👍🏽 ─┼─ \x1b[4:3mcurly\x1b[m")
sys.stdout.flush()
input()
w("\x1b[?25h\x1b[H\x1b[2J")
""",
}

COMMANDS = [
    "ls -la --color=always /etc", "df -h", "ps aux --forest", "free -h", "cat /etc/services", "uname -a; date; id", "env | sort", "mount | column -t", "history | tail -20",
    "ls --color=always -R /usr/share/doc | head -3000", "head -200 /proc/cpuinfo", "printf '%s\\n' {1..400} | column", "cat /etc/passwd | cut -d: -f1,7 | sort | column -t -s:",
    "echo $((RANDOM * 3)) \"$HOME\" 'quoted $text' `date +%s`", "du -sh /usr/share/fonts", "stat /usr/bin/bash", "od -c /usr/bin/true | head -500", "type ls cd bash; alias; ulimit -a",
]
PIPELINES = [
    "find /usr/share -name '*.txt' 2>/dev/null | head -3000 | sort | uniq -c | tail -300",
    "grep -rn --color=always define /usr/include/linux 2>/dev/null | head -20000",
    "for i in $(seq 300); do printf '\\r%3d%% [%-30s]' $((i / 3)) \"$(printf '#%.0s' $(seq $((i / 10 + 1))))\"; sleep 0.004; done; echo",
    "awk 'BEGIN { for (i = 0; i < 20000; i++) printf \"%d %c %s\\n\", i, 65 + i % 26, i % 7 ? \"\" : \"\\033[31mred\\033[m\" }'",
    "seq 1 200000 | xargs -n 40 | tail -3000",
    "(seq 1 60000 & seq 60001 120000 & wait)",
    "python3 -c 'import json; print(json.dumps({str(i): list(range(i % 9)) for i in range(3000)}, indent=2))'",
    "while read -r a b; do echo \"$b <- $a\"; done < <(paste <(seq 3000) <(seq 3000 | tac))",
    "tar cf - /usr/include/linux 2>/dev/null | gzip -1 | sha256sum; ls -l /usr/include | sort -k5 -n | tail",
    "diff --color=always -u /etc/passwd /etc/group; sdiff -w 100 /etc/passwd /etc/group",
    "timeout 2 yes 'the quick brown fox jumps over the lazy dog'",
]
FLOODS = ["seq 1000000", "yes | head -c 20000000", "head -c 6000000 /dev/urandom | base64", "seq -f '%g of a line that is long enough to be wrapped at the right edge of the window, whatever its size may be, or so one would hope while it is printed %g' 60000"]
WORDS = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda omicron sigma upsilon omega".split()


class Failure(Exception):
    """Something was not as it has to be, and the terminal can still be used."""


class Lost(Exception):
    """The terminal has ended or does not answer any more."""


class Desk:
    """The window, and the hands and eyes of whoever uses it."""

    # The place of the window, of its tab counted from 1, how many tabs stay open, and what each remembers.
    workspace, position, tab_count, history_lines = "1", 1, 1, 10000

    def __init__(self, session, terminal, keep, rng, keeps_history):
        from virtual_keyboard import VirtualKeyboard

        self.session, self.keep, self.rng, self.terminal = session, keep, rng, terminal
        self.keeps_history = keeps_history
        # Only the screen, or all that the terminal remembers.
        self.clear = "printf '\\e[H\\e[2J'" if keeps_history else "clear"
        self.home = session.directory / "home"
        self.home.mkdir()
        for name, text in SCRIPTS.items():
            (self.home / name).write_text(text)
        (self.home / "rc").write_text(RC)
        # For the shells of other windows.
        (self.home / ".bashrc").write_text("PS1='second$ '\nunset HISTFILE\n")
        session.environment |= {"HOME": str(self.home), "SHELL": "/bin/bash", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8", "TMUX_TMPDIR": str(self.home)}
        self.keyboard = VirtualKeyboard("us", session.environment)
        self.pointer = None
        self.renew_pointer()
        self.messages = open(keep / "terminal.log", "w")
        self.process = session.start([terminal, "--no-config", "-e", "bash", "--noprofile", "--rcfile", str(self.home / "rc"), "-i"], cwd=self.home, stderr=self.messages)
        self.pid = self.process.pid
        self.beats = 1
        self.wait(lambda: self.beat()[0] == 1, "the first prompt")
        time.sleep(0.5)

    # Looking

    def alive(self):
        if self.process.poll() is not None:
            raise Lost(f"the terminal has ended with status {self.process.returncode}")

    def wait(self, condition, what, seconds=15):
        deadline = time.monotonic() + seconds
        while not condition():
            self.alive()
            if time.monotonic() > deadline:
                raise Failure(f"timed out waiting for {what}")
            time.sleep(0.002)

    def beat(self):
        try:
            count, status = (self.home / ".beat").read_text().split()
            return int(count), int(status)
        except (OSError, ValueError):
            return 0, 0

    def file(self, name, expected):
        """A file that a program in the terminal writes."""
        path = self.home / name
        self.wait(lambda: path.exists() and path.stat().st_size >= len(expected.encode()), name)
        time.sleep(0.05)
        content = path.read_bytes().decode(errors="replace")
        path.unlink()
        self.same(name, content, expected)

    def same(self, what, content, expected):
        if content != expected:
            at = next((i for i, (a, b) in enumerate(zip(content, expected)) if a != b), min(len(content), len(expected)))
            raise Failure(f"{what} differs at {at} of {len(expected)}: {content[max(0, at - 20):at + 40]!r} instead of {expected[max(0, at - 20):at + 40]!r}")

    def screenshot(self):
        return subprocess.run(["grim", "-t", "ppm", "-o", "HEADLESS-1", "-"], env=self.session.environment, capture_output=True, check=True, timeout=20).stdout

    def clipboard(self):
        return subprocess.run(["wl-paste", "--no-newline"], env=self.session.environment, capture_output=True, timeout=10).stdout.decode(errors="replace")

    # Doing

    def pause(self, low=0.1, high=0.6):
        time.sleep(self.rng.uniform(low, high))

    def press(self, *names):
        for name in names:
            self.keyboard.key(name, 1)
            time.sleep(0.003)
        for name in reversed(names):
            self.keyboard.key(name, 0)
        time.sleep(0.004)

    def type(self, text):
        for character in text:
            name, shift = KEYS[character]
            self.press(*(["leftshift", name] if shift else [name]))

    def run(self, command, status=0, seconds=60):
        """Types a command, and waits until the shell is back."""
        self.type(command + "\n")
        self.returned(command, status, seconds)

    def returned(self, command="the program", status=0, seconds=60, commands=1):
        self.beats += commands
        self.wait(lambda: self.beat()[0] >= self.beats, f"the end of {command}", seconds)
        count, actual = self.beat()
        if count != self.beats:
            wanted, self.beats = self.beats, count
            raise Failure(f"{count - wanted} commands too many after {command}")
        if status is not None and actual != status:
            raise Failure(f"status {actual} instead of {status} of {command}")

    def renew_pointer(self):
        if self.pointer:
            self.pointer.stdin.close()
            self.pointer.wait(5)
            self.session.processes.remove(self.pointer)
        self.pointer = self.session.start([sys.executable, str(HERE / "virtual_pointer.py"), str(WIDTH), str(HEIGHT)], stdin=subprocess.PIPE, text=True)
        time.sleep(0.3)

    def mouse(self, *lines):
        for line in lines:
            print(line, file=self.pointer.stdin, flush=True)
            time.sleep(0.03)

    def cell(self, column, row):
        return f"move {PADDING + column * CELL_WIDTH + 4} {PADDING + row * CELL_HEIGHT + 9}"

    def click(self, x, y, times=1):
        self.mouse(f"move {x} {y}", *["press", "release"] * times)

    def put_in_clipboard(self, text):
        subprocess.run(["wl-copy"], input=text.encode(), env=self.session.environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=10)
        time.sleep(0.15)

    def copy(self):
        self.put_in_clipboard("nothing was copied")
        self.press("leftctrl", "leftshift", "c")
        time.sleep(0.2)
        return self.clipboard()

    def window(self, command):
        self.session.message(f'[app_id="baremtty"] {command}')

    def windows(self):
        return self.session.message("-t", "get_tree").count('"app_id": "baremtty"')

    def show(self, command, lines):
        """Runs a command that prints this many lines, and returns the row of the first one."""
        self.run(f"{self.clear}; {command}")
        return 0

    def search(self, text):
        """Finds something that was printed before."""
        self.press("leftctrl", "leftshift", "f")
        self.type(text)
        time.sleep(0.2)
        self.same("the old line", self.copy(), text)
        self.press("esc")

    def shell(self):
        """The process of the shell, if there is one."""
        from session import children_of

        return next(iter(children_of(self.pid)), None)

    def words(self, count):
        return " ".join(self.rng.choice(WORDS) for _ in range(count))

    # After something went wrong

    def recover(self):
        """Ends whatever runs in the shell, and starts over with a clean screen."""
        from session import children_of

        for name in ("esc", "leftctrl", "leftshift", "leftalt"):
            self.keyboard.key(name, 0)
        self.session.message(f"workspace {self.workspace}")
        self.session.message("output HEADLESS-1 scale 1")
        self.window("floating disable")
        self.window("focus")
        shell = self.shell()
        for child in reversed(children_of(shell) if shell else []):
            try:
                os.kill(child, signal.SIGKILL)
            except ProcessLookupError:
                pass
        time.sleep(0.5)
        self.press("esc")
        self.press("leftctrl", "0")
        self.press("leftctrl", "c")
        time.sleep(0.5)
        self.type("stty sane; printf '\\033c'; cd; rm -f *.txt\n")
        time.sleep(1)
        self.beats = self.beat()[0]
        try:
            self.run("true")
        except Failure as failure:
            raise Lost(f"no recovery: {failure}") from failure


# ---- Activities ----

def commands(d):
    for command in d.rng.sample(COMMANDS, 6):
        d.run(command, None)
        d.pause()


def pipelines(d):
    for command in d.rng.sample(PIPELINES, 3):
        d.run(command, None)
        d.pause()


def floods(d):
    d.run(d.rng.choice(FLOODS), None)


def mistakes(d):
    """Editing the line, and commands that do not exist."""
    d.run("no-such-command --option", 127)
    d.type("echo wrong")
    d.press("leftctrl", "u")
    d.type("ecoh right >edited.txt")
    for _ in range(3):
        d.press("leftctrl", "left")
    d.press("leftctrl", "a")
    for _ in range(2):
        d.press("right")
    d.press("delete")
    d.press("delete")
    d.type("ho")
    d.run("")
    d.file("edited.txt", "right\n")
    d.run("(exit 42)", 42)
    d.run("true")
    d.press("up")
    d.press("up")
    d.run("", 42)


def garbage(d):
    d.run(f"python3 -I garbage.py {d.rng.randrange(10**6)}")


def agent(d):
    d.type(f"python3 -I agent.py {d.rng.randrange(10**6)}\n")
    for _ in range(d.rng.randrange(6)):
        d.pause()
        d.window("floating enable")
        d.window(f"resize set {d.rng.randint(300, 1200)} {d.rng.randint(200, 780)}")
    d.window("floating disable")
    d.returned("the agent")


def colors(d):
    d.run(f"python3 -I colors.py {d.rng.randrange(10**6)}")


def pictures(d):
    d.run(f"python3 -I pictures.py {d.rng.randrange(10**6)}{' keep' * d.keeps_history}")


def characters(d):
    d.run(f"python3 -I unicode.py {d.rng.randrange(10**6)}")


def vim(d):
    lines = [d.words(d.rng.randrange(3, 9)) for _ in range(d.rng.randrange(5, 15))]
    program = "vim.basic" if shutil.which("vim.basic") else "vim"
    d.type(f"{program} -u NONE -i NONE -N -c 'set mouse=a noswapfile' notes.txt\n")
    time.sleep(0.8)
    d.type("i" + "\n".join(lines) + "\x1b")
    time.sleep(0.2)
    d.type("ggddGp:split\n")
    d.press("leftctrl", "w")
    d.type("w:%s/alpha/ALPHA/ge\n")
    d.mouse(d.cell(10, 5), "scroll 2", "scroll -2")
    d.type(":wq\n:q\n")
    d.returned("vim")
    d.file("notes.txt", "\n".join(lines[1:] + lines[:1]).replace("alpha", "ALPHA") + "\n")


def neovim(d):
    d.run("cp /usr/include/stdlib.h code.h")
    d.type("nvim -u NONE -i NONE -c 'syntax on' -c 'set noswapfile number' code.h\n")
    time.sleep(1)
    for _ in range(d.rng.randrange(3, 10)):
        d.press("leftctrl", "d")
        time.sleep(0.05)
    d.type("/extern\nnnn:vsplit\n:split\n")
    d.press("leftctrl", "w")
    d.type("w")
    for _ in range(5):
        d.mouse(d.cell(d.rng.randrange(100), d.rng.randrange(30)), f"scroll {d.rng.choice((-3, 3))}")
    d.type(":only\n:%s/int/INT/g\nu:terminal ls -la /etc\n")
    time.sleep(0.5)
    d.type(":qa!\n")
    d.returned("nvim")
    d.run("cmp code.h /usr/include/stdlib.h")


def pagers(d):
    # A system may have the program without any pages, or not let it run in a sandbox.
    has_pages = subprocess.run(["man", "-w", "bash"], capture_output=True, check=False).returncode == 0
    d.type(d.rng.choice(["less /etc/services", "less -N /usr/include/stdlib.h"] + ["man bash"] * has_pages) + "\n")
    time.sleep(1)
    for key in d.rng.choices(["space", "space", "b", "j", "k", "n", "pagedown", "pageup", "down", "up"], k=25):
        d.press(key)
        time.sleep(0.02)
    d.type("/the\nnnnGg")
    d.mouse(d.cell(20, 10), "scroll 5", "scroll -5")
    time.sleep(0.2)
    d.type("q")
    d.returned("the pager", None)


def monitors(d):
    name = d.rng.choice([m for m in ("htop --delay=5", "top -d 0.5", "btop --force-utf") if shutil.which(m.split()[0])])
    d.type(name + "\n")
    time.sleep(1.5)
    for _ in range(d.rng.randrange(4, 12)):
        d.press(d.rng.choice(["down", "up", "pagedown", "down"]))
        d.pause(0.2, 0.8)
    d.type("q")
    d.returned(name, None)


def multiplexer(d):
    prefix = lambda *names: (d.press("leftctrl", "b"), d.press(*names), time.sleep(0.15))
    d.type("tmux -L everyday -f /dev/null new-session 'bash --norc --noprofile'\n")
    time.sleep(0.8)
    d.type("seq 5000\n")
    prefix("leftshift", "5")  # %
    time.sleep(0.3)
    d.type("ls -la --color=always /etc\n")
    prefix("leftshift", "apostrophe")  # "
    time.sleep(0.3)
    d.type("echo inner >inner.txt\n")
    d.file("inner.txt", "inner\n")
    for direction in d.rng.choices(["left", "right", "up", "down", "z", "o"], k=6):
        prefix(direction)
    prefix("leftbrace")
    d.press("pageup")
    d.type("q")
    d.window("floating enable")
    d.window(f"resize set {d.rng.randint(400, 1100)} {d.rng.randint(300, 700)}")
    time.sleep(0.3)
    d.window("floating disable")
    time.sleep(0.3)
    prefix("leftshift", "semicolon")
    d.type("kill-server\n")
    d.returned("tmux", None)


def versions(d):
    d.run("rm -rf repository && git init -q repository && cd repository")
    for i in range(3):
        d.run(f"seq {i * 7} 200 >numbers.c; git add . && git commit -q -m 'Change {i}'")
    d.type("git log --graph --stat -p --color=always\n")
    time.sleep(0.6)
    for _ in range(6):
        d.press("space")
        time.sleep(0.05)
    d.type("gq")
    d.returned("git log")
    d.run("sed -i 's/^1/one/' numbers.c; git --no-pager diff --color=always; git status")
    d.type("git add -p\n")
    time.sleep(0.4)
    d.type("y\n")
    time.sleep(0.2)
    d.type("q\n")
    d.returned("git add -p")
    d.run("git commit -qam 'Last'; cd")


def python(d):
    a, b = d.rng.randrange(1000), d.rng.randrange(1000)
    d.type("python3 -q -I\n")
    time.sleep(0.8)
    d.type(f"for i in range(300): print(i, i ** 9)\n\nopen('result.txt', 'w').write(str({a} * {b}))\n")
    d.file("result.txt", str(a * b))
    d.type("exit()\n")
    d.returned("python3")


def nano(d):
    lines = [d.words(6) for _ in range(5)]
    d.type("nano -I written.txt\n")
    time.sleep(0.6)
    d.type("\n".join(lines))
    time.sleep(0.2)
    d.press("leftctrl", "o")
    time.sleep(0.2)
    d.type("\n")
    time.sleep(0.2)
    d.press("leftctrl", "x")
    d.returned("nano")
    d.file("written.txt", "\n".join(lines) + "\n")


def ssh(d):
    """A server for this connection only, with keys of its own."""
    if not (d.home / "key").exists():
        for name in ("host", "key"):
            subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(d.home / name)], check=True, timeout=20)
        (d.home / "known").write_text("server " + (d.home / "host.pub").read_text())
        (d.home / "sshd_config").write_text(f"HostKey {d.home}/host\nAuthorizedKeysFile {d.home}/key.pub\nSetEnv HOME={d.home}\nStrictModes no\nUsePAM no\n"
                                            "PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitUserRC no\nPidFile none\n")
        user = subprocess.run(["id", "-un"], capture_output=True, text=True, check=True).stdout.strip()
        (d.home / "remote").write_text(f"exec ssh -t -F none -i {d.home}/key -o IdentityAgent=none -o IdentitiesOnly=yes -o UserKnownHostsFile={d.home}/known -o GlobalKnownHostsFile=/dev/null "
                                       f"-o StrictHostKeyChecking=yes -o ProxyCommand='/usr/sbin/sshd -i -f {d.home}/sshd_config -E {d.home}/sshd.log' {user}@server 'cd {d.home}; exec bash --norc --noprofile'\n")
    d.type("sh remote\n")
    time.sleep(1.5)
    d.type("seq 3000; ls -la --color=always /etc\n")
    d.window("floating enable")
    d.window(f"resize set {d.rng.randint(400, 1100)} {d.rng.randint(300, 700)}")
    time.sleep(0.3)
    d.window("floating disable")
    time.sleep(0.3)
    d.type("echo remote >remote.txt\n")
    d.file("remote.txt", "remote\n")
    d.type("exit 5\n")
    d.returned("ssh", 5)


def other_shells(d):
    for command in ("zsh -f", "fish --no-config", "dash"):
        if not shutil.which(command.split()[0]):
            continue
        d.type(command + "\n")
        time.sleep(1)
        d.type("ls -la /etc\necho shell >shell.tx")
        if command != "dash":  # which cannot edit the line
            d.press("left")
            d.press("right")
        d.type("t\n")
        d.file("shell.txt", "shell\n")
        d.type("exit\n")
        d.returned(command)


def jobs(d):
    d.run("sleep 300 &")
    d.run("jobs")
    d.run("kill %1; wait", None)
    d.type("sleep 100\n")
    time.sleep(0.4)
    d.press("leftctrl", "c")
    d.returned("sleep", 130)
    d.type("less /etc/services\n")
    time.sleep(0.4)
    d.press("leftctrl", "z")
    d.returned("less in the background", None)
    d.type("fg\n")
    time.sleep(0.3)
    d.type("q")
    d.returned("less")
    d.type("cat\n")
    time.sleep(0.2)
    d.type("some text\n")
    d.press("leftctrl", "d")
    d.returned("cat")


def resizing(d):
    d.type("seq 400000\n")
    d.window("floating enable")
    for _ in range(40):
        d.window(f"resize set {d.rng.randint(80, 1270)} {d.rng.randint(60, 790)}")
    d.window("floating disable")
    d.returned("seq")
    time.sleep(0.2)


def zooming(d):
    d.run("ls -la --color=always /etc")
    for _ in range(d.rng.randrange(5, 20)):
        d.press("leftctrl", d.rng.choice(["equal", "equal", "minus"]))
        time.sleep(0.03)
    d.keyboard.key("leftctrl", 1)
    d.mouse(d.cell(20, 10), "scroll 3", "scroll -4")
    d.keyboard.key("leftctrl", 0)
    d.run("seq 200")
    d.press("leftctrl", "0")
    time.sleep(0.2)


def fullscreen(d):
    for _ in range(d.rng.choice((2, 4))):
        d.press("leftctrl", "leftshift", "f11")
        d.pause(0, 0.3)
    time.sleep(0.3)
    d.run("echo full")


def history(d):
    d.type("seq 200000; sleep 0.5; seq 1000\n")
    for _ in range(10):
        d.mouse(d.cell(30, 20), f"scroll {d.rng.choice((-5, -3, 4))}")
        d.press("leftshift", d.rng.choice(["pageup", "pageup", "pagedown"]))
    d.press("leftshift", "home")
    d.returned("seq")
    x = WIDTH - 5
    d.mouse(f"move {x} {HEIGHT // 2}", "press", *[f"move {x} {d.rng.randrange(20, HEIGHT - 20)}" for _ in range(10)], "release")
    d.press("leftshift", "end")


def searching(d):
    d.run(f"{d.clear}; seq 1 9000")
    number = str(d.rng.randrange(1000, 9000))
    d.press("leftctrl", "leftshift", "f")
    d.type(number)
    time.sleep(0.2)
    d.same("the match", d.copy(), number)
    d.type("x")
    time.sleep(0.1)
    d.press("backspace")
    d.press("backspace")
    for _ in range(d.rng.randrange(10)):
        d.press(d.rng.choice(["enter", "up", "down"]))
    time.sleep(0.1)
    d.same("another match", d.copy(), number[:3])
    d.press("esc")
    d.run("echo found")


def remembering(d):
    """What was printed long ago is still there, also after programs that use the whole screen."""
    a, b = d.rng.randrange(10**4, 10**5), d.rng.randrange(10**4, 10**5)
    d.run(f"echo =$(({a} * {b}))=")
    for _ in range(3):
        d.run(f"seq {d.rng.randrange(100, d.history_lines // 4)}")
    d.type("less /etc/services\n")
    time.sleep(0.3)
    d.type("q")
    d.returned("less")
    d.search(f"={a * b}=")


def copying(d):
    """What the mouse selects is what was printed."""
    pieces = ["größe", "世界", "ț", "👍🏽", "─┼─", "e\u0301", "a b", "|", "~/x", "日本"]
    lines = [" ".join(d.rng.choice(pieces + WORDS) for _ in range(d.rng.randrange(1, 11))) for _ in range(20)]
    (d.home / "known.txt").write_text("\n".join(lines) + "\n")
    top = d.show("cat known.txt", 20)
    time.sleep(0.2)
    first, last = sorted(d.rng.sample(range(20), 2))
    d.mouse(d.cell(0, top + first), "press", d.cell(40, top + (first + last) // 2), d.cell(130, top + last), "release")
    d.same("the selection", d.copy(), "\n".join(lines[first:last + 1]))
    time.sleep(0.6)
    d.click(*map(int, d.cell(0, top + last).split()[1:]), times=3)
    d.same("the line", d.copy().rstrip("\n"), lines[last])
    d.press("leftshift", "end")
    time.sleep(0.6)
    d.mouse(d.cell(60, 30))


def pasting(d):
    text = "".join(f"{i} {d.words(5)} größe 世界\n" for i in range(d.rng.randrange(10, 4000)))
    d.put_in_clipboard(text)
    d.type("cat >pasted.txt\n")
    time.sleep(0.3)
    d.press("leftctrl", "leftshift", "v")
    d.wait(lambda: (d.home / "pasted.txt").exists() and (d.home / "pasted.txt").stat().st_size >= len(text.encode()), "the pasted text", 30)
    d.press("leftctrl", "d")
    d.returned("cat")
    d.file("pasted.txt", text)
    # Several lines at the prompt wait for Enter, because Bash asks for brackets around them.
    d.put_in_clipboard("echo one >lines.txt\necho two >>lines.txt")
    d.press("leftctrl", "leftshift", "v")
    time.sleep(0.4)
    if (d.home / "lines.txt").exists():
        raise Failure("pasted lines have run by themselves")
    d.run("")
    d.file("lines.txt", "one\ntwo\n")


def dropping(d):
    (d.home / "a file (1).txt").write_text("dropped\n")
    uri = f"file://{d.home}/a%20file%20%281%29.txt"
    source = d.session.start([sys.executable, str(HERE / "drag_source.py"), "text/uri-list", uri + "\r\n"], stdout=subprocess.PIPE, text=True)
    try:
        if source.stdout.readline() != "ready\n":
            raise Failure("no source to drag from")
        time.sleep(0.3)
        d.window("focus")
        d.type("cp ")
        # Its window begins in the middle, but may be smaller than its place.
        d.mouse(f"move {WIDTH // 2 + 60} 60", "press", f"move {WIDTH // 4} {HEIGHT // 2}")
        time.sleep(0.2)
        d.mouse(f"move {WIDTH // 4 + 5} {HEIGHT // 2}", "release")
        source.wait(5)
    finally:
        source.kill()
        source.wait()
        source.stdout.close()
        d.session.processes.remove(source)
    time.sleep(0.3)
    d.window("focus")
    d.run("dropped.txt")
    d.file("dropped.txt", "dropped\n")


def windows(d):
    """Another window, and back."""
    d.run("mkdir -p 'some where'; cd 'some where'")
    before = d.windows()
    d.press("leftctrl", "leftshift", "n")
    d.wait(lambda: d.windows() == before + 1, "the second window")
    time.sleep(0.8)
    d.type("pwd >../where.txt; seq 3000\n")
    d.file("where.txt", f"{d.home}/some where\n")
    d.type("exit\n")
    d.wait(lambda: d.windows() == before, "the end of the second window")
    time.sleep(0.3)
    d.run("cd")


def tabs(d):
    """Work in several tabs at the same time, looked at in any order."""
    count = d.rng.randrange(1, 5)
    for i in range(count):
        d.press("leftctrl", "leftshift", "t")
        time.sleep(0.5)
        d.type(f"seq {d.rng.randrange(1000, 300000)}; echo {i} >tab{i}.txt; sleep 0.{d.rng.randrange(1, 9)}; seq 3; echo end >end{i}.txt\n")
    d.press("leftalt", str(d.position))
    d.run("ls -la --color=always /etc")
    for _ in range(d.rng.randrange(8)):
        d.press(*d.rng.choice([("leftctrl", "tab"), ("leftctrl", "leftshift", "tab"), ("leftctrl", "pageup"), ("leftalt", str(d.rng.randrange(1, 6)))]))
        d.pause(0, 0.2)
    for i in range(count):
        d.file(f"tab{i}.txt", f"{i}\n")
        d.file(f"end{i}.txt", "end\n")
    for i in range(count):
        d.press("leftalt", str(d.tab_count + 1))
        d.type(f"echo {i} >closed{i}.txt; exit\n")
        d.file(f"closed{i}.txt", f"{i}\n")
        time.sleep(0.2)
    d.press("leftalt", str(d.position))
    time.sleep(0.2)


def composing(d):
    subprocess.run(["wtype", "-s", "200", "printf %s ", "-k", "dead_acute", "-k", "e", "-k", "Multi_key", "-k", "minus", "-k", "greater", "日本ț", " >composed.txt", "-k", "Return", "-s", "100"],
                   env=d.session.environment, check=True, timeout=20)
    d.returned("printf")
    d.file("composed.txt", "é→日本ț")


def hidden(d):
    """Output while the window is on another workspace, where nothing is drawn."""
    d.type("seq 1500000; sleep 1\n")
    d.session.message("workspace elsewhere")
    d.pause(1, 4)
    d.session.message(f"workspace {d.workspace}")
    d.returned("seq")
    d.window("focus")
    time.sleep(0.3)


def scales(d):
    for scale in d.rng.sample(["1.25", "1.5", "1.75", "2"], 2):
        d.session.message(f"output HEADLESS-1 scale {scale}")
        d.run("ls -la --color=always /etc")
        d.pause()
    d.session.message("output HEADLESS-1 scale 1")
    time.sleep(0.4)


def screens(d):
    """A second screen is plugged in, used and pulled out again while the window is on it."""
    before = set(re.findall(r'"name": "(HEADLESS-\d+)"', d.session.message("-t", "get_outputs")))
    d.session.message("create_output")
    time.sleep(0.3)
    name = (set(re.findall(r'"name": "(HEADLESS-\d+)"', d.session.message("-t", "get_outputs"))) - before).pop()
    d.session.message(f"output {name} scale {d.rng.choice(('1', '1.5', '2'))}")
    d.window(f"move to output {name}")
    d.window("focus")
    time.sleep(0.4)
    d.run("ls -la --color=always /etc")
    d.type("seq 200000; sleep 0.5\n")
    d.session.message(f"output {name} unplug")
    d.returned("seq")
    time.sleep(0.3)
    d.window(f"move to workspace {d.workspace}")
    d.session.message(f"workspace {d.workspace}")
    d.window("focus")
    time.sleep(0.4)


def frozen(d):
    """The whole terminal stands still for a while, as after closing the lid."""
    d.type("seq 300000; sleep 0.3\n")
    os.kill(d.pid, signal.SIGSTOP)
    try:
        d.type("true\n")
        d.pause(1, 5)
    finally:
        os.kill(d.pid, signal.SIGCONT)
    d.returned("seq and true", commands=2)


def idling(d):
    """Nobody does anything. The terminal has nothing to do either."""
    from session import cpu_seconds, wakeups

    d.mouse(d.cell(60, 30))
    time.sleep(1.5)
    cpu, woken = cpu_seconds(d.pid), wakeups(d.pid)
    time.sleep(d.rng.uniform(10, 40))
    cpu, woken = (cpu_seconds(d.pid) - cpu) * 1000, wakeups(d.pid) - woken
    if cpu > 2 or woken > 4:
        raise Failure(f"{cpu:.1f} ms and {woken} wakeups while idle")


NEEDS = {vim: ["vim"], neovim: ["nvim"], pagers: ["less"], monitors: ["top"], multiplexer: ["tmux"], versions: ["git"], nano: ["nano"], ssh: ["/usr/sbin/sshd", "ssh"], composing: ["wtype"]}
ACTIVITIES = [commands, pipelines, floods, mistakes, garbage, agent, colors, pictures, characters, vim, neovim, pagers, monitors, multiplexer, versions, python, nano, ssh, other_shells, jobs, resizing, zooming,
              fullscreen, history, searching, remembering, copying, pasting, dropping, windows, tabs, composing, hidden, scales, screens, frozen, idling]


def without_scroll_bar(picture):
    """It tells how long the history is, which depends on what was printed."""
    header, line = f"P6\n{WIDTH} {HEIGHT}\n255\n".encode(), WIDTH * 3
    if not picture.startswith(header):
        raise Failure(f"a picture that begins with {picture[:20]!r}")
    pixels, bar = picture[len(header):], 12 * 3
    return header + b"".join(pixels[at:at + line - bar] + bytes(bar) for at in range(0, len(pixels), line))


def main():
    from session import Session, children_of, cpu_seconds, memory_of, system

    options = dict(re.match(r"--(\w+)=(.*)", a).groups() for a in sys.argv[1:] if a.startswith("--"))
    terminal = os.path.abspath([a for a in sys.argv[1:] if not a.startswith("--")][0])
    minutes, seed = float(options.get("minutes", 5)), int(options.get("seed", 1))
    keep = Path(options.get("keep", ROOT / "build" / "everyday"))
    keep.mkdir(parents=True, exist_ok=True)
    log = open(keep / "log.txt", "w", buffering=1)

    def say(text):
        print(text, flush=True)
        print(text, file=log)

    activities = [a for a in ACTIVITIES if a.__name__ in options["only"].split(",")] if "only" in options else ACTIVITIES
    for activity in list(activities):
        if missing := [p for p in NEEDS.get(activity, []) if not shutil.which(p)]:
            say(f"without {activity.__name__}, for want of {', '.join(missing)}")
            activities = [a for a in activities if a != activity]

    if options.get("history", "clear") not in ("keep", "clear"):
        sys.exit("--history is keep or clear")
    keeps_history = options.get("history") == "keep"
    rng = random.Random(seed)
    done = {a.__name__: [0, 0] for a in activities}
    failures, rounds, picture, lost = [], [], None, None
    with Session(WIDTH, HEIGHT, 60, software=True) as session, open(keep / "rounds.csv", "w", buffering=1) as table:
        desk = Desk(session, terminal, keep, rng, keeps_history)
        if keeps_history:
            desk.run("seq 20000")
        begin = time.monotonic()
        machine = system()
        say(f"seed {seed}, {minutes:g} minutes, {len(activities)} activities, history {'kept' if keeps_history else 'cleared at times'}, {machine['compositor']}, started {machine['date']}")

        def failed(name, problem):
            failures.append({"round": len(rounds) + 1, "activity": name, "after": round(time.monotonic() - begin), "problem": str(problem)})
            say(f"FAIL {name} in round {len(rounds) + 1} after {time.monotonic() - begin:.0f} s: {problem}")
            try:
                subprocess.run(["grim", str(keep / f"failure-{len(failures)}.png")], env=session.environment, timeout=20, check=False)
            except subprocess.TimeoutExpired:
                say("     no picture, the compositor does not answer")

        def end_of_round():
            """The same screen, and what the terminal needs for it."""
            nonlocal picture
            answers = []
            for _ in range(15):
                desk.type(":")
                time.sleep(0.05)
                start = time.perf_counter()
                desk.keyboard.key("enter", 1)
                while desk.beat()[0] == desk.beats and time.perf_counter() < start + 5:
                    pass
                answers.append((time.perf_counter() - start) * 1000)
                desk.keyboard.key("enter", 0)
                desk.returned("nothing")
            desk.mouse(desk.cell(60, 35))
            desk.type(f"python3 -I picture.py {'keep' if keeps_history else 'clear'}\n")
            time.sleep(1.2)
            now = desk.screenshot()
            if keeps_history:
                now = without_scroll_bar(now)
            memory = memory_of(desk.pid)
            desk.type("\n")
            desk.returned("the picture")
            if picture is None:
                picture = now
            elif now != picture:
                (keep / f"picture-{len(rounds) + 1}.ppm").write_bytes(now)
                (keep / "picture-1.ppm").write_bytes(picture)
                raise Failure("the picture is not the same as in the first round")
            row = {"round": len(rounds) + 1, "seconds": round(time.monotonic() - begin), "anonymous_mib": round(memory["anonymous"] / 1024, 2), "private_mib": round(memory["private"] / 1024, 2),
                   "peak_rss_mib": round(memory["peak_rss"] / 1024, 1), "swap_mib": round(memory["swap"] / 1024, 2), "files": memory["descriptors"], "threads": memory["threads"],
                   "children": len(children_of(desk.pid)), "cpu_seconds": round(cpu_seconds(desk.pid), 1), "answer_ms": round(statistics.median(answers), 2), "failures": len(failures)}
            rounds.append(row)
            if len(rounds) == 1:
                writer.writerow(row)
            csv.writer(table).writerow(row.values())
            say(f"round {row['round']} after {row['seconds']} s: {row['anonymous_mib']} MiB, {row['files']} files, {row['threads']} thread, answer {row['answer_ms']} ms, {len(failures)} failures")

        writer = csv.writer(table)
        try:
            while not rounds or (time.monotonic() < begin + minutes * 60 and not (keep / "stop").exists()):
                order = list(activities)
                rng.shuffle(order)
                for activity in [*order, end_of_round]:
                    name = activity.__name__
                    start = time.monotonic()
                    try:
                        activity(desk) if activity is not end_of_round else activity()
                        # Whatever was left behind would come before this.
                        if activity is not end_of_round:
                            desk.run("true")
                    except Lost:
                        raise
                    except Exception as problem:  # also mistakes of the test itself, which must not end a long run
                        desk.alive()
                        if not isinstance(problem, Failure):
                            print(traceback.format_exc(), file=log)
                        failed(name, repr(problem) if not isinstance(problem, Failure) else problem)
                        if len(failures) >= 30:
                            raise Lost("too many failures") from problem
                        desk.recover()
                        done.setdefault(name, [0, 0])[1] += 1
                    done.setdefault(name, [0, 0])[0] += 1
                    print(f"  {time.monotonic() - begin:7.0f} s  {name} took {time.monotonic() - start:.1f} s", file=log)
                    if name != "end_of_round":
                        desk.pause(0.2, 1.5)
                desk.renew_pointer()
            desk.type("exit 7\n")
            desk.process.wait(10)
            if desk.process.returncode != 7:
                failed("exit", f"status {desk.process.returncode} instead of 7")
        except Lost as problem:
            lost = str(problem)
            failed("terminal", problem)
        messages = [line for line in (keep / "terminal.log").read_text().splitlines() if line.strip()]

    quarter = max(1, len(rounds) // 4)
    early, late = rounds[1:1 + quarter] or rounds, rounds[-quarter:]
    middle = lambda part, key: statistics.median(row[key] for row in part) if part else None
    summary = {
        "seed": seed, "seconds": round(time.monotonic() - begin), "rounds": len(rounds), "activities": sum(count for count, _ in done.values()), "machine": machine, "lost": lost,
        "early": {key: middle(early, key) for key in ("anonymous_mib", "private_mib", "files", "threads", "answer_ms")},
        "late": {key: middle(late, key) for key in ("anonymous_mib", "private_mib", "files", "threads", "answer_ms")},
        "peak_rss_mib": rounds[-1]["peak_rss_mib"] if rounds else None, "cpu_seconds": rounds[-1]["cpu_seconds"] if rounds else None,
        "done": {name: {"times": count, "failed": bad} for name, (count, bad) in done.items()}, "failures": failures, "messages": messages[-50:],
    }
    (keep / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
    say(f"{summary['activities']} activities in {len(rounds)} rounds and {summary['seconds']} s, {len(failures)} failures")
    if rounds:
        growth = summary["late"]["anonymous_mib"] - summary["early"]["anonymous_mib"]
        say(f"memory {summary['early']['anonymous_mib']} -> {summary['late']['anonymous_mib']} MiB, files {summary['early']['files']} -> {summary['late']['files']}, "
            f"answer {summary['early']['answer_ms']} -> {summary['late']['answer_ms']} ms, highest resident memory {summary['peak_rss_mib']} MiB")
        if len(rounds) > 4 and growth > 4:
            failures.append("memory")
            say(f"FAIL: {growth:.1f} MiB more than in the beginning")
    for line in messages[-10:]:
        say(f"the terminal said: {line}")
    say("FAIL" if failures else "PASS")
    sys.exit(bool(failures))


if __name__ == "__main__":
    main()
