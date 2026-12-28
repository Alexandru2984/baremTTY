#!/usr/bin/env python3
"""Runs baremTTY in a GNOME Shell without a screen.

usage: gnome.py BAREMTTY [SCENARIO...]

GNOME draws no title bars for others and answers in another order than sway, so that some mistakes
only show here. The shell runs in a sandbox of bubblewrap, without network, and with an empty home,
an own message bus instead of those of the session and the system, and no graphics card.
"""
import importlib.util
import os
import shutil
import subprocess
import sys
import time
import traceback
from pathlib import Path

WIDTH, HEIGHT = 1280, 800
RUNTIME = f"/run/user/{os.getuid()}"
BUS_CONFIG = f"""<busconfig><type>session</type><listen>unix:path={RUNTIME}/bus</listen><apparmor mode="disabled"/>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>"""
TITLE_BAR, BACKGROUND, RED, GREEN = "1a2029", "10141a", "ff0010", "00ff10"
# A prompt of two lines, as many use it.
PROMPT = r"\n\[\e[38;2;255;0;16m\]████\[\e[m\]\n\[\e[38;2;0;255;16m\]██\[\e[m\] "
# Key codes of Linux.
CTRL, SHIFT, F11, ENTER, PAGE_UP = 29, 42, 87, 28, 104
LETTERS = {letter: 16 + i for i, letter in enumerate("qwertyuiop")} | {letter: 30 + i for i, letter in enumerate("asdfghjkl")} | {letter: 44 + i for i, letter in enumerate("zxcvbnm")}


def sandbox(program, scenarios):
    """Starts this file again inside of the sandbox."""
    here = Path(__file__).resolve()
    return subprocess.run(
        ["bwrap", "--unshare-user", "--unshare-pid", "--unshare-net", "--unshare-ipc", "--die-with-parent", "--new-session",
         "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp", "--tmpfs", "/var/tmp", "--tmpfs", "/run", "--dir", RUNTIME, "--chmod", "0700", RUNTIME,
         "--tmpfs", "/home", "--dir", "/home/user", "--ro-bind", str(Path(program).resolve()), "/home/baremtty", "--ro-bind", str(here), "/home/gnome.py",
         "--clearenv", "--setenv", "HOME", "/home/user", "--setenv", "PATH", "/usr/bin:/bin", "--setenv", "LANG", "C.UTF-8", "--setenv", "XDG_RUNTIME_DIR", RUNTIME,
         "--setenv", "GSETTINGS_BACKEND", "memory", "--setenv", "LIBGL_ALWAYS_SOFTWARE", "1", "--setenv", "LP_NUM_THREADS", "4", "--setenv", "XDG_CURRENT_DESKTOP", "GNOME",
         "--setenv", "DBUS_SESSION_BUS_ADDRESS", f"unix:path={RUNTIME}/bus", "--setenv", "DBUS_SYSTEM_BUS_ADDRESS", f"unix:path={RUNTIME}/bus",
         "--chdir", "/home/user", sys.executable, "-I", "/home/gnome.py", "--inside", *scenarios], check=False).returncode


def wait_for(condition, what, seconds=5):
    end = time.time() + seconds
    while not condition():
        if time.time() > end:
            raise AssertionError("timed out waiting for: " + what)
        time.sleep(0.03)


class Gnome:
    """The shell, asked through the message bus. It obeys since it was started with --unsafe-mode."""

    def __init__(self):
        Path("bus.conf").write_text(BUS_CONFIG)
        self.log = open("gnome.log", "w")
        self.ready = False
        self.processes = [self.start("dbus-daemon", "--config-file=bus.conf", "--nofork", "--nopidfile")]
        wait_for(Path(RUNTIME, "bus").exists, "the message bus")
        self.processes.append(self.start("gnome-shell", "--headless", "--unsafe-mode", "--no-x11", f"--virtual-monitor={WIDTH}x{HEIGHT}@60", "--wayland-display=wayland-test"))
        wait_for(lambda: self.evaluate("Main.layoutManager._startingUp") == "false", "GNOME Shell", 20)
        self.ready = True
        self.evaluate("Main.overview.hide()")
        self.evaluate("""const {Clutter} = imports.gi;
            global.testKeyboard = Clutter.get_default_backend().get_default_seat().create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);
            global.testKey = (code, state) => global.testKeyboard.notify_key(GLib.get_monotonic_time(), code, state);""")
        wait_for(lambda: self.evaluate("Main.overview.visible") == "false", "the end of the overview")
        os.environ["WAYLAND_DISPLAY"] = "wayland-test"

    def start(self, *command):
        return subprocess.Popen(command, stdout=self.log, stderr=self.log)

    @staticmethod
    def call(name, path, method, *arguments):
        return subprocess.run(["gdbus", "call", "--session", "-d", name, "-o", path, "-m", method, *arguments], capture_output=True, text=True, check=False).stdout.strip()

    def evaluate(self, code):
        """The value of an expression as JSON, or an empty string."""
        answer = self.call("org.gnome.Shell", "/org/gnome/Shell", "org.gnome.Shell.Eval", code)
        assert not answer.startswith("(false") or not self.ready, f"GNOME Shell: {answer} from {code}"
        return answer.removeprefix("(true, '").removesuffix("')").strip('"') if answer.startswith("(true") else ""

    def press(self, *codes, times=1):
        """Presses keys together. All repetitions reach the terminal at once."""
        strokes = [(code, 1) for code in codes] + [(code, 0) for code in reversed(codes)]
        self.evaluate(f"for (const [code, state] of {[list(stroke) for stroke in strokes * times]}) global.testKey(code, state)")

    def type(self, text):
        for letter in text:
            self.press(LETTERS[letter])

    def picture(self):
        import gi

        gi.require_version("GdkPixbuf", "2.0")
        from gi.repository import GdkPixbuf

        self.call("org.gnome.Shell.Screenshot", "/org/gnome/Shell/Screenshot", "org.gnome.Shell.Screenshot.Screenshot", "false", "false", "/tmp/picture.png")
        buffer = GdkPixbuf.Pixbuf.new_from_file("/tmp/picture.png")
        return Picture(buffer.get_pixels(), buffer.get_rowstride(), buffer.get_n_channels())

    def window(self, expression):
        return self.evaluate(f"global.display.get_tab_list(0, null).filter(w => w.get_wm_class() == 'baremtty').map(w => {expression})[0] ?? ''")

    def close(self):
        for process in reversed(self.processes):
            process.terminate()
            process.wait(5)


class Picture:
    def __init__(self, data, stride, channels):
        self.data, self.stride, self.channels = data, stride, channels

    def at(self, x, y):
        start = y * self.stride + x * self.channels
        return self.data[start:start + 3].hex()

    def find(self, color):
        """The first position of a color, row by row."""
        for y in range(HEIGHT):
            row = self.data[y * self.stride:y * self.stride + WIDTH * self.channels]
            position = row.find(bytes.fromhex(color))
            while position > 0 and position % self.channels:
                position = row.find(bytes.fromhex(color), position + 1)
            if position >= 0:
                return position // self.channels, y
        return None


class Terminal:
    """One window with a shell that has a prompt of two lines."""

    def __init__(self, gnome, *command):
        self.gnome = gnome
        Terminal.last = self
        Path("rc").write_text(f"PS1='{PROMPT}'\n")
        self.log = open("terminal.log", "w")
        command = command or ("bash", "--noprofile", "--rcfile", "rc", "-i")
        self.process = subprocess.Popen(["/home/baremtty", "--no-config", "--diagnostics", "-e", *command], stdout=self.log, stderr=self.log)
        wait_for(lambda: gnome.window("w.has_focus()") == "true", "a window with the focus")

    def close(self):
        self.gnome.evaluate("global.display.get_tab_list(0, null).forEach(w => w.delete(global.get_current_time()))")
        assert self.process.wait(5) == 0, "a bad exit status"
        assert "ERROR" not in Path("terminal.log").read_text(), "an error was reported"
        wait_for(lambda: self.gnome.window("true") == "", "the end of the window")


def shows_prompt(gnome):
    """Both lines are there, the second one directly below the first."""
    picture = gnome.picture()
    first, second = picture.find(RED), picture.find(GREEN)
    return first and second and first[0] == second[0] and 10 < second[1] - first[1] < 40


def draws_its_title_bar(gnome):
    terminal = Terminal(gnome)
    wait_for(lambda: shows_prompt(gnome), "the prompt")
    left, top = (int(gnome.window(f"w.get_frame_rect().{name}")) for name in "xy")
    picture = gnome.picture()
    assert (picture.at(left + 3, top + 3), picture.at(left + 3, top + 60)) == (TITLE_BAR, BACKGROUND), "no title bar"
    terminal.close()


def keeps_the_prompt(gnome):
    """Nothing gets lost when the first thing that happens is another size of the window."""
    for wait in 0, 0.3:
        terminal = Terminal(gnome)
        time.sleep(wait)
        gnome.press(CTRL, SHIFT, F11)
        wait_for(lambda: gnome.window("w.is_fullscreen()") == "true", "fullscreen")
        wait_for(lambda: shows_prompt(gnome) and gnome.picture().at(3, 3) == BACKGROUND, "the prompt without a title bar")
        gnome.press(CTRL, SHIFT, F11)
        wait_for(lambda: gnome.window("w.is_fullscreen()") == "false", "a normal window")
        wait_for(lambda: shows_prompt(gnome), "the prompt in the normal window")
        gnome.window("w.maximize()")
        wait_for(lambda: gnome.window("w.is_maximized()") == "true" and shows_prompt(gnome), "the prompt in the maximized window")
        terminal.close()


def counts_quick_presses(gnome):
    """The second press takes back the first, even if the compositor has not answered yet."""
    terminal = Terminal(gnome)
    for times, expected in (2, "false"), (3, "true"), (2, "true"), (1, "false"):
        gnome.press(CTRL, SHIFT, F11, times=times)
        time.sleep(0.6)
        state = gnome.window("w.is_fullscreen()")
        assert state == expected, f"fullscreen is {state} after {times} presses"
    terminal.close()


def opens_tabs(gnome):
    """They share the title bar, so that the window and the text stay where they are."""
    Path(".bashrc").write_text(f"PS1='{PROMPT}'\n")
    terminal = Terminal(gnome)
    wait_for(lambda: shows_prompt(gnome), "the prompt")
    left, top = (int(gnome.window(f"w.get_frame_rect().{name}")) for name in "xy")
    look = lambda: [gnome.picture().at(left + x, top + 25) for x in (110, 330)]
    before = gnome.picture().find(RED)
    gnome.press(CTRL, SHIFT, LETTERS["t"])
    wait_for(lambda: look() == [TITLE_BAR, BACKGROUND], "the second tab")
    wait_for(lambda: gnome.picture().find(RED) == before, "its prompt")
    gnome.press(CTRL, PAGE_UP)
    wait_for(lambda: look() == [BACKGROUND, TITLE_BAR], "the first tab")
    gnome.press(CTRL, PAGE_UP)
    gnome.press(CTRL, LETTERS["d"])
    wait_for(lambda: look() == [TITLE_BAR, TITLE_BAR], "a single tab")
    assert shows_prompt(gnome), "no prompt in the first tab"
    terminal.close()


def types(gnome):
    terminal = Terminal(gnome, "sh", "-c", "read -r line; echo \"$line\" >typed; read -r _")
    gnome.type("hello")
    gnome.press(ENTER)
    wait_for(lambda: Path("typed").exists() and Path("typed").read_text() == "hello\n", "the typed word")
    terminal.close()


def takes_text_from_input_methods(gnome):
    """The one of GNOME serves IBus, emoji and dead keys. Here it is told what to do directly."""
    terminal = Terminal(gnome, "bash", "-c", r"""printf '\n\n   \e[38;2;255;0;16m██\e[m'; read -r line; echo "$line" >entered; read -r _""")
    wait_for(lambda: gnome.evaluate("Main.inputMethod.currentFocus !== null") == "true", "an active input method")
    wait_for(lambda: gnome.picture().find(RED), "the text of the program")
    before = gnome.picture()
    # What the terminal says about its cursor. The input method itself only remembers it if IBus runs.
    gnome.evaluate("Main.inputMethod.connect('cursor-location-changed', (_, r) => { global.testCursor = [r.get_x(), r.get_y(), r.get_height()].join(' '); }); 0")
    gnome.evaluate("Main.inputMethod.set_preedit_text('にほん', 3, 3, imports.gi.Clutter.PreeditResetMode.CLEAR)")

    def differences():
        after = gnome.picture()
        left, top = before.find(RED)
        return [x - left for x in range(left, left + 100) if any(before.at(x, y) != after.at(x, y) for y in range(top, top + 18))]

    # Three wide characters behind the two cells of the program, and the caret after them.
    wait_for(lambda: differences() and 18 <= min(differences()) < 22 and 70 <= max(differences()) < 76, "the unfinished text")
    left, top = before.find(RED)

    def cursor_is_told():
        # It can come later than the text.
        told = gnome.evaluate("global.testCursor ?? ''").split()
        if len(told) != 3:
            return False
        x, y, height = map(float, told)
        return abs(x - left - 72) < 3 and abs(y - top) < 6 and height == 18

    wait_for(cursor_is_told, "the place of the cursor")
    assert not Path("entered").exists()
    gnome.evaluate("Main.inputMethod.set_preedit_text(null, 0, 0, imports.gi.Clutter.PreeditResetMode.CLEAR)")
    gnome.evaluate("Main.inputMethod.commit('日本😀')")
    gnome.press(ENTER)
    wait_for(lambda: Path("entered").exists() and Path("entered").read_text() == "日本😀\n", "the finished text")
    terminal.close()


SCENARIOS = [draws_its_title_bar, opens_tabs, keeps_the_prompt, counts_quick_presses, types, takes_text_from_input_methods]


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    program, names = sys.argv[1], sys.argv[2:]
    if program != "--inside":
        missing = [tool for tool in ("bwrap", "gnome-shell", "gdbus", "dbus-daemon") if not shutil.which(tool)]
        if not importlib.util.find_spec("gi"):
            missing.append("the module gi of Python")
        if missing:
            print(f"SKIPPED: {', '.join(missing)} not installed")
            return 77
        return sandbox(program, names)
    os.chdir("/home/user")
    gnome, failed = Gnome(), False
    for scenario in SCENARIOS:
        if names and scenario.__name__ not in names:
            continue
        try:
            scenario(gnome)
            print(f"PASS {scenario.__name__}", flush=True)
        except (AssertionError, subprocess.TimeoutExpired) as error:
            failed = True
            traceback.print_exc(limit=-1)
            print(f"FAIL {scenario.__name__}: {error}\n" + Path("terminal.log").read_text()[-1500:], flush=True)
            Terminal.last.process.kill()
            Terminal.last.process.wait()
    gnome.close()
    return failed


sys.exit(main())
