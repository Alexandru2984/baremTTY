# Building and testing

## Requirements

| Component | Verified version | Purpose |
|---|---|---|
| C3 compiler `c3c` | 0.8.7 (LLVM 23.1.6) | everything written in C3 |
| NASM | 3.01 | assembly |
| GCC | 15.2.0 | linking, one generated C file, layout tests |
| GNU Make, pkg-config, wayland-scanner | Ubuntu 26.04 | build steps |
| wayland-client, wayland-cursor | 1.24.0 | window |
| wayland-protocols | 1.47 | xdg-shell definition |
| libxkbcommon | 1.13.1 | keyboard |
| FreeType, Fontconfig | 26.5.20 (pkg-config), 2.17.1 | text |

These are the versions of the machine baremTTY was developed on, Ubuntu 26.04 on x86-64. Others
have not been tried. C3 still changes between releases; use 0.8.7.

```sh
sudo apt install nasm gcc make pkg-config libwayland-dev libwayland-bin wayland-protocols \
    libxkbcommon-dev libfreetype-dev libfontconfig-dev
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

## Run

`baremtty` needs a Wayland session (`WAYLAND_DISPLAY`).

| Option | Effect |
|---|---|
| `--cpu-path=auto\|c3\|sse2\|avx2` | select the pixel kernels |
| `--font=PATH` | use a font file instead of the system monospace font |
| `--diagnostics` | log debug messages, print `key=value` statistics on exit, including up to 256 bytes of the entered text |
| `--frame-test=N` | draw N animated frames paced by the compositor, then exit with statistics |
| `--renderer=software` | the only renderer |

## Test

```sh
make -j2 test       # both suites below side by side
make test-debug     # unoptimized
make test-optimized # -O3 with safety checks
make test-wayland   # end-to-end
```

`make test` needs no display. The font tests need an installed monospace font.

`make test-wayland` runs the release binary in headless instances of sway, each with its own
runtime directory, so it does not touch the desktop session. It checks pixels in screenshots,
resizing, keyboard, key repeat, pasting, editing, scrolling, pointer, interactive move and
resize, output scale, closing, a crashing compositor, frame pacing, and that an idle window uses
no CPU time. It needs `sway`, `grim`, `wtype`, `wl-clipboard` and `python3`. With `valgrind` it
also checks for memory errors and definite leaks, and with `qemu-user` it runs on an emulated CPU
without AVX. Single scenarios can be named:

```sh
tests/integration/wayland.sh build/release/baremtty resizes pointer
```

The unit tests also run under other tools:

```sh
valgrind build/test-optimized/testrun
qemu-x86_64 -cpu Nehalem build/test-optimized/testrun
```

Under QEMU `detection_matches_kernel` fails as expected: it compares CPUID with `/proc/cpuinfo`,
which still describes the host. Tests that need AVX2 are skipped there.

### Checks by hand

The automated tests use sway. In another compositor, check by hand:

```sh
build/release/baremtty --diagnostics
```

1. The window appears with sharp text, and typed text shows up in the panel. Holding a key repeats
   it at the speed set in the desktop settings.
2. Dragging an edge resizes it without flicker or stale areas; dragging the header moves it.
3. Moving the pointer highlights the swatches, clicking one changes the color of the text.
4. The arrow keys and clicks move the cursor, and typing and deleting happen there.
5. Text copied in another application is pasted by Ctrl+V. When it does not fit, the wheel and the
   scroll bar reach all of it.
6. Escape closes it, and the shell shows exit status 0.
