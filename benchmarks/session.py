"""A compositor, a message bus and directories of their own for whatever is measured.

Nothing in a session can reach the desktop, the settings, the keyring or the agents of the user:
the runtime and configuration directories are empty and temporary, and the bus cannot start services.
"""
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

# A message bus without services to start: they would outlive the terminal and use the user's files.
BUS_CONFIG = """<busconfig><type>session</type><listen>unix:dir={directory}</listen>
<policy context="default"><allow send_destination="*" eavesdrop="true"/>
<allow eavesdrop="true"/><allow own="*"/></policy></busconfig>"""
# Ptyxis starts programs through the systemd of the user, which the private session does not have.
SYSTEMD_RUN = """#!/bin/sh
while [ "${1#-}" != "$1" ]; do shift; done
exec "$@"
"""
SWAY_CONFIG = """xwayland disable
output HEADLESS-1 resolution {width}x{height}@{refresh}Hz
default_border none
"""
FORGET = ("DISPLAY", "WAYLAND_DISPLAY", "SWAYSOCK", "DBUS_SESSION_BUS_ADDRESS", "SSH_AUTH_SOCK", "GPG_AGENT_INFO", "GNOME_KEYRING_CONTROL")


class Session:
    """sway without a screen. It composites on the GPU unless `software` is set."""

    def __init__(self, width=1920, height=1200, refresh=60, software=False):
        missing = [tool for tool in ("sway", "swaymsg", "dbus-daemon") if not shutil.which(tool)]
        if missing:
            print(f"SKIPPED: {', '.join(missing)} not installed")
            sys.exit(77)
        self.temporary = tempfile.TemporaryDirectory(prefix="session.", ignore_cleanup_errors=True)
        self.directory = Path(self.temporary.name)
        self.processes = []
        runtime = self.directory / "runtime"
        runtime.mkdir(mode=0o700)
        programs = self.directory / "bin"
        programs.mkdir()
        (programs / "systemd-run").write_text(SYSTEMD_RUN)
        (programs / "systemd-run").chmod(0o700)
        (self.directory / "sway").write_text(SWAY_CONFIG.format(width=width, height=height, refresh=refresh))
        (self.directory / "bus").write_text(BUS_CONFIG.format(directory=runtime))
        self.environment = {key: value for key, value in os.environ.items() if key not in FORGET}
        self.environment |= {
            "XDG_RUNTIME_DIR": str(runtime),
            # Default settings, whatever the user has configured.
            "XDG_CONFIG_HOME": str(self.directory / "empty"),
            "XDG_DATA_HOME": str(self.directory / "empty"),
            "XDG_STATE_HOME": str(self.directory / "state"),
            "GSETTINGS_BACKEND": "memory",
            "GIO_USE_VFS": "local",
            "GTK_A11Y": "none",
            "PATH": f"{programs}:{os.environ['PATH']}",
            "WLR_BACKENDS": "headless",
            "WLR_LIBINPUT_NO_DEVICES": "1",
        }
        if software:
            self.environment["WLR_RENDERER"] = "pixman"
        try:
            bus = self.start(["dbus-daemon", "--nofork", "--print-address", f"--config-file={self.directory / 'bus'}"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            self.environment["DBUS_SESSION_BUS_ADDRESS"] = bus.stdout.readline().strip()
            bus.stdout.close()
            self.sway = self.start(["sway", "-c", str(self.directory / "sway")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.environment["SWAYSOCK"] = str(runtime / f"sway-ipc.{os.getuid()}.{self.sway.pid}.sock")
            self.wait_until(lambda: (runtime / "wayland-1").exists(), "sway did not start")
            self.environment["WAYLAND_DISPLAY"] = "wayland-1"
        except BaseException:
            self.close()
            raise

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def start(self, command, **options):
        process = subprocess.Popen(command, env=self.environment, **options)
        self.processes.append(process)
        return process

    def message(self, *arguments):
        """Asks sway for something and returns the answer."""
        return subprocess.run(["swaymsg", *arguments], env=self.environment, capture_output=True, text=True, timeout=5).stdout

    @staticmethod
    def wait_until(condition, complaint, seconds=5):
        deadline = time.time() + seconds
        while not condition():
            if time.time() > deadline:
                raise RuntimeError(complaint)
            time.sleep(0.01)

    def show_crashes(self):
        """The reports of baremTTY would be gone with the directory."""
        for report in sorted((self.directory / "state" / "baremtty").glob("crash-*.txt")):
            print(report.read_text(errors="replace"), file=sys.stderr, flush=True)

    def close(self):
        """Ends what was started here, and nothing else."""
        for process in reversed(self.processes):
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
                try:
                    process.wait(3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
        self.processes = []
        self.show_crashes()
        self.temporary.cleanup()


def memory_of(pid):
    """What the kernel says about the memory of one process, in KiB."""
    names = {"Rss": "rss", "Pss": "pss", "Private_Clean": "private", "Private_Dirty": "private", "Anonymous": "anonymous", "Swap": "swap"}
    result = dict.fromkeys(names.values(), 0)
    for line in Path(f"/proc/{pid}/smaps_rollup").read_text().splitlines()[1:]:
        name, value = line.split(":")
        if name in names:
            result[names[name]] += int(value.split()[0])
    for line in Path(f"/proc/{pid}/status").read_text().splitlines():
        if line.startswith("VmHWM:"):
            result["peak_rss"] = int(line.split()[1])
        if line.startswith("Threads:"):
            result["threads"] = int(line.split()[1])
    result["descriptors"] = len(os.listdir(f"/proc/{pid}/fd"))
    return result


def children_of(pid):
    """All descendants of a process."""
    found = []
    pending = [pid]
    while pending:
        try:
            children = [int(child) for task in os.listdir(f"/proc/{pending[-1]}/task")
                        for child in Path(f"/proc/{pending[-1]}/task/{task}/children").read_text().split()]
        except OSError:
            children = []
        pending.pop()
        pending += children
        found += children
    return found


def cpu_seconds(pid):
    """Time on a CPU of all threads, to the nanosecond."""
    return sum(int(Path(f"/proc/{pid}/task/{task}/schedstat").read_text().split()[0]) for task in os.listdir(f"/proc/{pid}/task")) / 1e9


def wakeups(pid):
    """How often the process went to sleep and was woken up."""
    for line in Path(f"/proc/{pid}/status").read_text().splitlines():
        if line.startswith("voluntary_ctxt_switches:"):
            return int(line.split()[1])


def system():
    """The machine and the software, for the record. Nothing that identifies the user."""

    def output(*command):
        try:
            text = subprocess.run(command, capture_output=True, text=True, timeout=5)
            return (text.stdout or text.stderr).strip().splitlines()[0]
        except (OSError, IndexError, subprocess.TimeoutExpired):
            return "unknown"

    def content(path):
        try:
            return Path(path).read_text().strip()
        except OSError:
            return "unknown"

    model = [line.split(":")[1].strip() for line in content("/proc/cpuinfo").splitlines() if line.startswith("model name")]
    return {
        "date": time.strftime("%Y-%m-%d %H:%M:%S %z"),
        "cpu": model[0] if model else "unknown",
        "kernel": os.uname().release,
        "governor": content("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"),
        "load": os.getloadavg(),
        "compositor": output("sway", "--version"),
    }
