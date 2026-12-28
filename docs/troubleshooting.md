# Troubleshooting

Start with `baremtty --check-config`, which lists mistakes in the settings, and with
`baremtty --no-config`, which ignores them. `baremtty --diagnostics` logs what happens and prints a
summary at the end; the summary can contain up to 256 bytes of entered text, so read it before you
share it.

| Problem | Reason and remedy |
|---|---|
| `cannot connect to a Wayland compositor` or no window | `WAYLAND_DISPLAY` is not set or belongs to another session. There is no support for X11 |
| Boxes instead of characters | no installed font has them. `fc-list ':charset=1F600'` shows which fonts have a certain character. Name a font in `font.fallback`, or install one |
| Emoji without color | `font.color_emoji` is off, or the font has a format that is not supported. CBDT and COLR version 0 are; SVG and COLR version 1 are not |
| No ligatures | they are off by default: `font.ligatures = true`. The font needs them too |
| Text overlaps or the cursor is beside its character | program and terminal disagree about the width of a character. See [Width](unicode.md#width), `unicode.ambiguous_width` and mode 2027 |
| `unknown terminal type` | `shell.term` or `TERM` names an entry that does not exist on this machine. Use `xterm-256color`, or [install the entry](terminal.md#terminfo) |
| A program cannot copy to the clipboard | OSC 52 is off by default, see [Clipboard](terminal.md#clipboard) |
| The middle mouse button pastes nothing | the compositor offers no primary selection, or the program uses the mouse: hold Shift |
| A click on a link does nothing | hold Ctrl, and Shift as well if the program uses the mouse. Only `http`, `https` and `mailto` are opened, with `xdg-open` |
| Strange characters after a program crashed | it left modes turned on. Enter `reset` |
| The cursor stops blinking | after ten seconds without a key or output, so that an idle window does not wake up |
| The window vanishes, and the next one says that a window has crashed | that is a mistake in baremTTY. Please [report it](#reporting-a-problem) with the file that is named there |
| Frames are missed | see below |

## Slow drawing

`baremtty --frame-log=/tmp/frames.csv` writes the times of every frame when the window closes;
[Benchmarks](benchmarks.md) explains the columns. The largest influence is the number of pixels. The
log of `--diagnostics` names the kernels in use: they should be `avx2` on a CPU from the last ten years.

## Reporting a problem

Useful are the version (`baremtty --version`), the compositor, the output of the program that looks
wrong (`script -c PROGRAM output.txt` records it) and a screenshot. Remove secrets from recordings.
After a crash there is a report in `~/.local/state/baremtty`, [without text of the terminal](security.md#after-a-crash).
Problems of security are better reported privately, see [Security](security.md).
