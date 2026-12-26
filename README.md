# baremTTY

Built close to the metal.

baremTTY is a terminal emulator for Linux, written in C3 and x86-64 assembly (NASM). It talks to
Wayland directly, without a GUI toolkit, and draws in software.

**Current milestone: 0.2.0, a real terminal.** It runs your shell and full-screen programs such as
editors, pagers and system monitors. It is young: expect gaps, see the limitations below. "Close to
the metal" describes the approach; baremTTY is an ordinary user space program and does not use the
GPU for rendering.

## What works

- **Terminal:** the control sequences of xterm that common programs use, 24-bit color, styles,
  alternate screen, scrolling regions, wide characters, mouse reporting, bracketed paste and
  synchronized output. 10 000 lines of history, and long lines are wrapped again when the window
  changes its size.
- **Selection and clipboard:** select by dragging, double click (word) or triple click (line),
  copy and paste. A click in the command line moves the cursor of the shell there.
- **Text:** any monospace font through Fontconfig, FreeType and HarfBuzz, bold and italic, combining
  marks, [grapheme clusters](docs/unicode.md), color emoji and other fonts for missing characters.
  Lines, blocks, Braille and Powerline separators are drawn to fit the cell.
- **Window:** native Wayland, title bar of its own where the compositor adds none (GNOME), integer
  output scales. Only rows that changed are drawn, and an idle window uses no CPU time.
- **Assembly kernels** for filling and blending rectangles in SSE2 and AVX2, selected at run time
  and tested against C3 reference implementations.

## Speed

Throughput in MB/s for 10 MB of output in a window of 1920x1200 pixels, on a Ryzen 9 9955HX:

| | plain text | colored | Unicode | screen updates | short lines |
|---|--:|--:|--:|--:|--:|
| **baremTTY** | 368 | **351** | **276** | **436** | **185** |
| Ghostty 1.4.0 | **662** | 120 | 248 | 148 | 44 |
| foot 1.25.0 | 240 | 275 | 106 | 338 | 31 |
| Alacritty 0.16.1 | 131 | 162 | 135 | 232 | 159 |
| kitty 0.45.0 | 102 | 51 | 101 | 91 | 8 |
| Ptyxis 50.1 (VTE) | 133 | 93 | 62 | 121 | 49 |

Ghostty is the fastest with plain text, and its lag with Unicode is small. These numbers say how fast output is taken in, not how smooth or quick to react a
terminal is. The method, the variation and more limits are in
[docs/benchmarks.md](docs/benchmarks.md).

## Limitations

- Wayland on x86-64 Linux only. No X11, no GPU renderer.
- Combining marks are not drawn, and there are no ligatures and no color emoji.
- No primary selection (middle-click paste), drag and drop, compose sequences or input methods.
  Only the first seat is used.
- No configuration file, tabs or search in the history.
- Hyperlinks (OSC 8), clipboard access by programs (OSC 52) and images are ignored. `TERM` is
  `xterm-256color`; there is no terminfo entry of its own.
- Fractional scales are rendered at an integer scale and resampled by the compositor.

## Build and run

Requires C3 0.8.7, NASM, a C compiler, GNU Make and a few development packages; see
[docs/building.md](docs/building.md).

```sh
make release
build/release/baremtty              # your shell
build/release/baremtty -e htop      # another program
```

`baremtty --help` lists the options.

| Input | Effect |
|---|---|
| Ctrl+Shift+C, Ctrl+Shift+V or Shift+Insert | copy, paste |
| Shift+Page Up, Shift+Page Down, Shift+Home, Shift+End, wheel, scroll bar | look at the history |
| Ctrl+Plus, Ctrl+Minus, Ctrl+0, Ctrl+wheel | size of the text |
| Drag, double click, triple click | select characters, words, lines |
| Click in the command line | move the cursor of the shell there |
| Shift with the mouse | select even if the program uses the mouse |

`baremtty --demo` shows the demonstration of the renderer from milestone 0.1.

## Test and benchmark

```sh
make -j2 test        # unit, differential and ABI tests, unoptimized and optimized
make test-wayland    # end-to-end tests inside private headless compositors
make test-tmux       # compares the screen with tmux after random control sequences
make bench           # pixel kernels
make bench-parser    # interpretation of output
```

## Documentation

- [Architecture](docs/architecture.md)
- [Building and testing](docs/building.md)
- [Benchmarks](docs/benchmarks.md)
- [Roadmap](docs/roadmap.md)

## License

No license has been selected yet.
