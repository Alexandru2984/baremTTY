# baremTTY

Built close to the metal.

baremTTY is the beginning of a terminal emulator for Linux, written in C3 and x86-64 assembly
(NASM). It talks to Wayland directly, without a GUI toolkit.

**Current milestone: 0.1.0, "From Assembly to Pixels".** This is the foundation only: a native
window, a software renderer and text. It is **not a usable terminal yet**: it starts no shell
and interprets no escape sequences. "Close to the metal" describes the approach; baremTTY is an
ordinary user space program and does not use the GPU for rendering.

## What works

- Native Wayland window (xdg-shell) presented through shared memory (`wl_shm`), with resizing,
  integer output scales, and redraws paced by the compositor.
- Keyboard input through libxkbcommon with the compositor's keymap and key repeat settings,
  pointer and wheel input, and pasting text from the clipboard.
- Clipped software renderer: rectangles, lines, constant-alpha blending, glyph masks.
- Rectangle fill and blend kernels in SSE2 and AVX2 assembly, selected at run time, with C3
  reference implementations they are tested against.
- Monospace text through Fontconfig and FreeType.
- A demonstration scene with a scrollable text panel that exercises all of the above, and
  diagnostics on exit.

## Limitations

- Wayland on x86-64 Linux only. No X11, no GPU renderer.
- One cell per code point: no shaping, combining marks, wide characters or font fallback.
- No text selection, so nothing can be copied out of the window. No middle-click paste, drag and
  drop, compose sequences or input methods. Only the first seat is used.
- No window decorations. Where the compositor adds none (GNOME), drag the header to move the
  window, drag its edges to resize it, and press Escape to close it.
- Fractional scales are rendered at an integer scale and resampled by the compositor.

## Build and run

Requires C3 0.8.7, NASM, a C compiler, GNU Make and a few development packages; see
[docs/building.md](docs/building.md).

```sh
make release
build/release/baremtty
```

In the demonstration, type or paste text with Ctrl+V, scroll it with the wheel, the scroll bar or
Page Up/Page Down, use Left/Right or click a swatch to change its color, and press Escape to
quit. `baremtty --help` lists the options.

## Test and benchmark

```sh
make -j2 test        # unit, differential and ABI tests, unoptimized and optimized
make test-wayland    # end-to-end tests inside private headless compositors
make bench           # kernel benchmarks
```

Measured on a Ryzen 9 9955HX at 1920x1080, the AVX2 blend is 5.5 times as fast as the C3
reference. The assembly fill is about as fast as what LLVM generates from the C3 loop. All
results and the methodology are in [docs/benchmarks.md](docs/benchmarks.md).

## Documentation

- [Architecture](docs/architecture.md)
- [Building and testing](docs/building.md)
- [Benchmarks](docs/benchmarks.md)
- [Roadmap](docs/roadmap.md)

## License

No license has been selected yet.
