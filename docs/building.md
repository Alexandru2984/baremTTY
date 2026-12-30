# Building and testing

## Requirements

| Component | Verified version | Purpose |
|---|---|---|
| C3 compiler `c3c` | 0.8.7 (LLVM 23.1.6) | everything written in C3 |
| NASM | 3.01 | assembly |
| GCC | 15.2.0 | linking, one generated C file, layout tests |
| GNU Make, pkg-config, wayland-scanner | Ubuntu 26.04 | build steps |
| wayland-client, wayland-cursor | 1.24.0 | window |
| wayland-protocols | 1.47 | xdg-shell and xdg-decoration definitions |
| libxkbcommon | 1.13.1 | keyboard |
| FreeType, HarfBuzz, Fontconfig | 26.5.20 (pkg-config), 12.3.2, 2.17.1 | text |
| libpng, zlib | 1.6.57, 1.3.1 | images |

These are the versions of the machine baremTTY was developed on, Ubuntu 26.04 on x86-64. Others
have not been tried. C3 still changes between releases; use 0.8.7.

```sh
sudo apt install nasm gcc make pkg-config libwayland-dev libwayland-bin wayland-protocols \
    libxkbcommon-dev libfreetype-dev libharfbuzz-dev libfontconfig-dev libpng-dev zlib1g-dev
```

Ubuntu does not package this version of `c3c`. Take the official 0.8.7 release from
<https://github.com/c3lang/c3c/releases>, unpack it and put `c3c` on the `PATH`, or name it with
`make C3C=/path/to/c3c`.

## Build

```sh
make            # unoptimized, with run-time safety checks: build/dev/baremtty
make release    # -O3: build/release/baremtty
make clean      # removes build/
```

Always build through `make`. It creates what `c3c` cannot create by itself under `build/`, then
calls `c3c build` with a target from `project.json5`:

- `build/native/*.o`: assembled with `nasm -f elf64 -g -F dwarf -Wall -Werror`. `project.json5`
  lists each object by name, so a new `.asm` file has to be added there and to `ASM_OBJECTS` in
  the `Makefile`.
- `build/generated/`: Wayland bindings from the protocol XML files of the system.

Both builds target baseline x86-64. AVX2 code only exists in the assembly kernels, behind a
run-time check.

## Install

```sh
make install                      # into ~/.local, without privileges
make install PREFIX=/usr/local    # for everybody
make uninstall
```

This installs the executable, a desktop entry and an icon. A running baremTTY is not disturbed: the new file
takes the place of the old one, which stays in use until its last window closes. `make install-terminfo`
adds the optional [terminfo entry](terminal.md#terminfo).

## Run

`baremtty` needs a Wayland session (`WAYLAND_DISPLAY`). `baremtty --help` lists the options, and
[Configuration](configuration.md) explains the settings.

## Test

| Command | Checks | Needs, besides the build |
|---|---|---|
| `make -j2 test` | units, Unicode data, kernels against C3, ABI, drawn pictures; unoptimized and optimized | |
| `make test-wayland` | the release binary in headless compositors | sway, grim, wtype, wl-clipboard, python3; valgrind and qemu-user for two scenarios |
| `make test-tmux` | random control sequences against tmux | tmux |
| `make test-applications` | output of real programs against tmux | tmux and the programs |
| `make test-gnome` | the release binary in a GNOME Shell without a screen: title bar, sizes, quick key presses | gnome-shell, bubblewrap, gdbus, the module `gi` of Python |
| `make test-terminfo` | the terminfo entry | tic, infocmp |
| `make test-fallback` | the units on an emulated CPU without AVX | qemu-user |
| `make test-memory` | the units under Valgrind | valgrind |
| `make test-hardening` | position independence, stack, RELRO, canaries | readelf |
| `make test-crashes` | the report after seven ways to crash, by a program made for that | addr2line for the names of functions |
| `make test-resources` | memory, files, threads and wake-ups under load | as `test-wayland` |
| `make soak MINUTES=60` | the same, repeated for a given time | as `test-wayland` |
| `make everyday MINUTES=60` | one window in constant use: commands, editors, tmux, SSH, floods, copying, dragging, other screens; every result is checked. `--history=keep` for the script never clears the history | as `test-wayland`; what is not installed is left out |
| `make workday MINUTES=60` | three windows with eleven tabs that are never closed or cleared, jobs that go on in hidden tabs, and the same things as above in any of them, also next to other panes and on servers whose connection breaks. A tab has to look the same when one comes back. With `HARD=1` 29 tabs in five windows, more jobs, and twelve panes in which something runs all the time | as `everyday`; pictures also need kitten |
| `make fuzz FUZZ_SECONDS=60` | twelve targets with AddressSanitizer, see [Security](security.md#testing) | GCC with libasan, python3 |

Tests whose tools are missing say so and do not pass silently. The units need no display.

**Nothing touches the desktop session.** Every scenario of `test-wayland` runs in a sway of its own with
its own runtime directory and without the D-Bus of the user. Single scenarios can be named:

```sh
tests/integration/wayland.sh build/release/baremtty resizes pointer
```

**On the emulated CPU** `detection_matches_kernel` fails and is not counted: it compares CPUID with `/proc/cpuinfo`, which
still describes the host. Tests that need AVX2 are skipped there.

**Pictures** are drawn with the fonts in `tests/data/fonts`, made by `tools/test_fonts.py`, so that they
do not depend on installed ones.

**Benchmarks** are `make bench`, `bench-parser`, `bench-render`, `bench-latency`, `bench-pacing` and
`bench-idle`, see [Benchmarks](benchmarks.md). `make check-benchmarks` only finds out whether they compile.

**Continuous integration** is described in `.github/workflows/ci.yml`. It runs the tests above except for
`test-resources`, `test-gnome`, `soak`, `everyday` and `workday`, no benchmarks, and does not assume AVX2. All steps passed on
GitHub for the first time with `f79677b`. To run them in a local container of the same image, start it with
`--shm-size=1g`.

### Checks by hand

The automated tests use sway. In another compositor, check by hand:

```sh
build/release/baremtty
```

1. The prompt appears with sharp text. Holding a key repeats it at the speed of the desktop settings.
2. Under GNOME there is a title bar. Dragging it moves the window, double-clicking maximizes it, and
   its buttons work. Dragging an edge resizes the window without stale areas, and long lines wrap
   again.
3. Text selected by dragging is copied by Ctrl+Shift+C and arrives in another application; the
   other direction works with Ctrl+Shift+V. The middle button pastes what is selected elsewhere.
4. A click in the command line moves the cursor there.
5. After `seq 1000` the wheel and the scroll bar reach the older lines.
6. Programs such as `less`, `nano` and `htop` look right and restore the screen when they end.
7. With a scale of 125 % or 150 % in the desktop settings the text is sharp, also after moving the window
   to an output with another scale.
8. `exit` closes the window.

[Compatibility](compatibility.md#checking-by-hand) continues with single applications.
