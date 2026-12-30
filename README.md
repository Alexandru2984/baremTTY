# baremTTY

Built close to the metal.

baremTTY is a terminal emulator for Linux, written in C3 and x86-64 assembly (NASM). It talks to
Wayland directly, without a GUI toolkit, and draws in software.

It runs your shell and full-screen programs such as editors, pagers and system monitors. It is young:
expect gaps, see the [limitations](#limitations) and [what was checked](docs/compatibility.md). "Close to
the metal" describes the approach; baremTTY is an ordinary user space program and does not use the GPU for
rendering.

## What works

- **Terminal:** the control sequences of xterm that common programs use, 24-bit color, styles, alternate
  screen, scrolling regions, mouse reporting, bracketed paste, synchronized output, the
  [keyboard protocol](docs/terminal.md#keyboard) of kitty and hyperlinks. 10 000 lines of history, and long
  lines are wrapped again when the window changes its size.
- **Unicode 16:** a cell holds what a reader takes for one character: letters with accents, Hangul, flags,
  families of emoji. [Details](docs/unicode.md)
- **Text:** any monospace font through Fontconfig, FreeType and HarfBuzz, bold and italic, color emoji,
  optional ligatures, and other fonts for missing characters. Lines, blocks, Braille and Powerline separators
  are drawn to fit the cell.
- **Typing:** dead keys, the Compose key and [input methods](docs/terminal.md#characters-that-take-several-keys).
- **Search** in everything the window still remembers, while you type.
- **Tabs** for several shells or agents in one window. A mark shows which of the hidden ones are working, have become
  quiet or have rung the bell. [Details](docs/terminal.md#tabs)
- **Panes** divide a tab, so that several programs are visible at once. [Details](docs/terminal.md#panes)
- **Servers:** a list of those in your configuration of `ssh` and of others that you add, each one a key away. A lost connection
  comes back with Enter in the same tab. Keys and passwords stay with `ssh`. [Details](docs/servers.md)
- **Images** through the graphics protocol of kitty, as used by `kitten icat`, chafa and timg, also inside of tmux.
  [Details](docs/terminal.md#images)
- **Selection and clipboard:** select by dragging, double click (word) or triple click (line), copy and
  paste, also with the middle button. Files dragged into the window become paths. A click in the command line moves the cursor of the shell there.
- **Window:** native Wayland, whole and fractional scales, fullscreen, a title bar of its own where the
  compositor adds none (GNOME), another window in the same directory. Only rows that changed are drawn, and an idle window uses no CPU time.
- **[Settings](docs/configuration.md)** in one small file.
- **Safety:** output is treated as [untrusted](docs/security.md). Programs cannot read the clipboard, writing to
  it has to be allowed, and nothing is opened without a click. The parser is fuzzed.
- **Assembly kernels** for rectangles and text in SSE2 and AVX2, selected at run time and tested against C3
  reference implementations.

## Speed

Throughput in MB/s for 10 MB of output in a window of 1920x1200 pixels, on a Ryzen 9 9955HX, median of 15 runs:

| | plain text | colored | Unicode | screen updates | short lines | start | memory |
|---|--:|--:|--:|--:|--:|--:|--:|
| **baremTTY 0.3.0** | 501 | **346** | **288** | **441** | **190** | **15 ms** | **42 MiB** |
| Ghostty 1.4.0 | **634** | 118 | 237 | 115 | 44 | 231 ms | 167 MiB |
| foot 1.25.0 | 277 | 275 | 108 | 345 | 33 | 18 ms | 55 MiB |
| Alacritty 0.16.1 | 139 | 166 | 139 | 233 | 157 | 94 ms | 118 MiB |
| kitty 0.45.0 | 102 | 52 | 103 | 96 | 8 | 322 ms | 156 MiB |
| Ptyxis 50.1 (VTE) | 166 | 94 | 61 | 122 | 47 | 336 ms | 141 MiB |

These numbers say how fast output is taken in, and not how smooth a terminal is. The output of ordinary programs is
much slower, since the kernel then handles [every line by itself](docs/benchmarks.md#with-the-line-ends-of-ordinary-programs):
about 76 MB/s of plain text in the first four alike. They come from one machine and a compositor without a
screen. Ghostty is the fastest with plain text. [Benchmarks](docs/benchmarks.md) has the method, the variation, the
limits, and measurements of input latency and frame pacing.

## Limitations

- Wayland on x86-64 Linux only. No X11, no GPU renderer.
- Only the first seat is used. Input methods were tested with that of GNOME only.
- No bidirectional layout: Arabic and Hebrew appear from left to right and unjoined.
- Blinking text is steady.
- Images only through the protocol of kitty, not Sixel or iTerm2, and [no animations](docs/terminal.md#images).
- Ligatures are off by default. Emoji fonts in the formats SVG and COLR version 1 are not supported.
- `TERM` is `xterm-256color`; the terminfo entry of baremTTY is [optional](docs/terminal.md#terminfo).
- Agents for programming are [only tried by hand](docs/compatibility.md#matrix), of the current ones Codex CLI.

## Build and run

Requires C3 0.8.7, NASM, a C compiler, GNU Make and a few development packages; see
[docs/building.md](docs/building.md).

```sh
make release
build/release/baremtty              # your shell
build/release/baremtty -e htop      # another program
make install                        # into ~/.local, with a desktop entry
```

`baremtty --help` lists the options.

| Input | Effect |
|---|---|
| Ctrl+Shift+C, Ctrl+Shift+V or Shift+Insert | copy, paste |
| Middle button | paste the primary selection |
| Shift+Page Up, Shift+Page Down, Shift+Home, Shift+End, wheel, scroll bar | look at the history |
| Ctrl+Shift+F | [search](docs/terminal.md#search) the screen and the history |
| Ctrl+Plus, Ctrl+Minus, Ctrl+0, Ctrl+wheel | size of the text |
| Drag, double click, triple click | select characters, words, lines |
| Click in the command line | move the cursor of the shell there |
| Ctrl+click | open the link under the pointer |
| Ctrl+Shift+T, Ctrl+Shift+W | open a [tab](docs/terminal.md#tabs), close a tab or pane |
| Ctrl+Tab, Ctrl+Shift+Tab, Alt+1 to 9 | go to another tab |
| Ctrl+Shift+O, Ctrl+Shift+E | divide the [pane](docs/terminal.md#panes), side by side or one below the other |
| Ctrl+Shift+arrows, Alt+Shift+arrows, Ctrl+Shift+Enter | go to another pane, move the line, show one alone |
| Ctrl+Shift+S, Ctrl+Shift+D | list of [servers](docs/servers.md), another tab on the same server |
| Ctrl+Shift+N | another window with the same options, in the current directory |
| Ctrl+Shift+F11 | fullscreen |
| Shift with the mouse | select even if the program uses the mouse |

`baremtty --demo` shows the demonstration of the renderer from milestone 0.1.

## Test and benchmark

```sh
make -j2 test        # unit, differential, ABI and picture tests, unoptimized and optimized
make test-wayland    # end-to-end tests inside private headless compositors
make test-tmux       # compares the screen with tmux after random control sequences
make fuzz            # twelve fuzz targets with AddressSanitizer
make bench-parser    # interpretation of output
```

[Building and testing](docs/building.md#test) lists all of them.

## Documentation

- [Building, installing and testing](docs/building.md)
- [Configuration](docs/configuration.md)
- [Terminal protocols](docs/terminal.md), clipboard, links, terminfo and SSH
- [Servers](docs/servers.md)
- [Unicode](docs/unicode.md)
- [Compatibility with applications](docs/compatibility.md)
- [Security](docs/security.md)
- [Architecture](docs/architecture.md): renderer, fonts, SIMD dispatch, Wayland
- [Benchmarks](docs/benchmarks.md)
- [Troubleshooting](docs/troubleshooting.md)
- [Roadmap](docs/roadmap.md) and [changelog](CHANGELOG.md)

## License

No license has been selected yet. The Unicode data in `src/unicode/tables.c3` and `tests/data` are under the
[license of Unicode](docs/licenses/unicode.txt).
