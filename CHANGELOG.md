# Changelog

## 0.7.0

### Added

- **Servers:** Ctrl+Shift+S opens a list of the servers in the configuration of `ssh` and of those that were added in the terminal. Enter
  connects in a new tab, Ctrl+Shift+O and Ctrl+Shift+E in a pane. After a connection was lost, its tab stays and Enter connects again.
  Ctrl+Shift+D opens another tab on the same server, and each server can have a color. Keys and passwords stay with `ssh`.
  [Details](docs/servers.md)
- Programs can save modes and put them back (`CSI ? s`, `CSI ? r`).
- **Tests:** servers in files with random content, in the window, and with a real connection that breaks, also in
  [four hours of work](docs/benchmarks.md#four-hours-with-servers).

### Fixed

- After `kitten icat`, reports about the focus stayed switched on, because the terminal did not know the sequences with which it saves all
  modes and puts them back. The next program in the tab got them without having asked, and could lose a key among them, as `top` did.
- `make bench-render` compiles again.

### Known limitations

See [README](README.md#limitations).

## 0.6.0

### Added

- **Panes:** Ctrl+Shift+O and Ctrl+Shift+E divide a tab, so that several programs are visible at once. The lines between them can be
  dragged, and one pane can be shown alone. What is dropped into the window goes to the pane below the pointer.
  [Details](docs/terminal.md#panes)
- **Tests:** panes, also in [24 hours of work](docs/benchmarks.md#twenty-four-hours-of-harder-work).

### Fixed

- A loop in the shell that starts programs is noticed before its tab or window is closed. Between two of them there was sometimes no question.
- When a line filled the row exactly after the size had changed, what the program wrote next replaced its last character.

### Known limitations

See [README](README.md#limitations).

## 0.5.0

### Added

- **Tabs** with Ctrl+Shift+T or the button in the title bar. Hidden ones are marked while they work, when they have become
  quiet, and when they have rung the bell. [Details](docs/terminal.md#tabs)
- **Images** through the graphics protocol of kitty, which `kitten icat`, chafa and timg use. They scroll with the text,
  move with it when the window changes its size, and work inside of tmux. [Details](docs/terminal.md#images)
- **After a crash** there is a report in `~/.local/state/baremtty` that says where it happened, without any text of the terminal.
  The next window names the file. [Details](docs/security.md#after-a-crash)
- **Tests:** shells and editors with plugins, fzf, Midnight Commander, ranger, lazygit, tig and delta
  ([Details](docs/compatibility.md#matrix)), and hours of work in eleven tabs that are never cleared
  (`make workday`, [Details](docs/benchmarks.md#hours-of-work-in-several-tabs)).

### Changed

- **Less memory for the history:** a line takes as much as its text and no longer the whole width. 100 000 lines of `seq` need 10 MiB
  instead of 216, and changing the size of the window or of the text no longer needs the history twice. It is also faster, and memory
  that becomes free is returned to the system. [Details](docs/benchmarks.md#the-memory-of-the-history)
- A new icon.

### Fixed

- With the cursor far above the last line of text, a narrower window could show the wrong lines or lose some of the history.
- A title that fits exactly no longer ends in an ellipsis.

### Known limitations

See [README](README.md#limitations).

## 0.4.0

### Added

- **Typing:** dead keys, the Compose key with the sequences of the locale or of `~/.XCompose`, and input methods
  with their unfinished text at the cursor. [Details](docs/terminal.md#characters-that-take-several-keys)
- **Search** in the screen and the history with Ctrl+Shift+F. [Details](docs/terminal.md#search)
- **Drag and drop:** files dragged into the window become paths on the command line, with everything escaped that a
  shell would misunderstand. Text works too. [Details](docs/terminal.md#clipboard)
- **Another window** with Ctrl+Shift+N, in the directory of the program that runs in the first one.
- **Tests:** Vim, Neovim, Zsh, Fish and SSH, a GNOME Shell without a screen (`make test-gnome`), and one window in constant use
  for hours (`make everyday`). [Details](docs/benchmarks.md#hours-of-ordinary-use)
- The comparison of terminals can also measure output with the line ends of ordinary programs.

### Changed

- **Smoother under load:** a program that writes without a pause no longer costs frames. At 165 Hz about 165 frames per
  second are shown instead of 110 to 125, and output is taken in as fast as before if frames are small.
- Pressing Ctrl+Shift+F11 again before the compositor has answered takes the first press back.

### Fixed

- Where the kernel edits the line, as in `cat` or a prompt for a password, Backspace removed a single byte of
  characters like `ț` and `世`. It removes the whole character now, also over SSH.
- Alt was lost in Alt+Shift+Tab.

### Known limitations

See [README](README.md#limitations).

## 0.3.0

### Added

- **Unicode 16:** a cell holds a whole grapheme cluster, so accents, flags, Hangul, Indic conjuncts and emoji
  sequences are stored, drawn, selected and copied as one character. Mode 2027. A setting for characters
  of ambiguous width. [Details](docs/unicode.md)
- **Text:** shaping with HarfBuzz, combining marks, color emoji (CBDT, COLR version 0), optional ligatures,
  fonts to try first for missing characters, and a bounded cache that prefers to keep what is used.
- **Protocols:** the keyboard protocol of kitty with all five enhancements, hyperlinks (OSC 8) opened by
  Ctrl and a click, writing to the clipboard (OSC 52) if the user allows it, styles of underlines,
  sizes in pixels, DECRQM for all modes, XTVERSION, XTGETTCAP and DECRQSS. [Details](docs/terminal.md)
- An optional terminfo entry, `xterm-baremtty`.
- **Settings** in `~/.config/baremtty/config.toml` and with `--set`. [Details](docs/configuration.md)
- **Window:** fractional scales without resampling, primary selection with the middle button, fullscreen with
  Ctrl+Shift+F11, a blinking cursor if wanted, a desktop entry and an icon, `make install`.
- `-e COMMAND` passes on the exit status of the command.
- **Measurements:** a log of every frame from the key to the screen, benchmarks of latency, frame pacing, idle
  windows and drawing, and a comparison of terminals in interleaved rounds.
- **Tests:** eight fuzz targets, pictures compared pixel by pixel, the official data for grapheme clusters,
  real programs compared with tmux, resource usage, properties of the executable, and a CI workflow.

### Changed

- Text is drawn by SSE2 and AVX2 kernels.
- The release build checks array bounds and contracts, has stack canaries and probes large stack frames.
- The second device attributes answer (DA2) contains the version of baremTTY and no longer that of xterm.
- Widths of characters come from tables of Unicode and no longer from the C library.

### Fixed

- Input that a program does not read is limited to 32 MiB instead of growing without end.
- Pasted text cannot contain control characters of 8 bits.
- Programs do not inherit ignored signals, not even those of the C library, and variables that belong to another
  terminal.
- The scroll bar stayed where it was when the width of the window changed and the history did not.
- Memory of Fontconfig is released at the end.

### Known limitations

See [README](README.md#limitations).

## 0.2.0

A real terminal: pseudoterminal, shell, control sequences of xterm, history with wrapping, selection,
clipboard, mouse reports, font styles and fallback, seamless box characters. Comparison with tmux and
benchmarks against other terminals.

## 0.1.0

Wayland window, software renderer with SSE2 and AVX2 kernels, FreeType text, keyboard and pointer input, tests in
headless compositors.
