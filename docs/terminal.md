# Terminal protocols

What programs can expect from baremTTY, how it answers their questions and what it does not do. The
code is in `src/term`; `tests/unit/terminal_test.c3`, `protocol_test.c3` and `modern_keys_test.c3`
test it, and `tests/integration/compare_tmux.py` compares the screens after random sequences with
those of tmux.

This is a list of what was implemented and tested. It is no claim of complete conformance to
ECMA-48, xterm or any DEC terminal.

## Identity

| Question | Answer | Meaning |
|---|---|---|
| `CSI c` (DA1) | `CSI ? 62 ; 22 c` | a VT220 with colors; `; 52` is added if programs may write to the clipboard |
| `CSI > c` (DA2) | `CSI > 1 ; 600 ; 0 c` | a VT220, and the version: 600 is 0.6.0 |
| `CSI > q` (XTVERSION) | `DCS > \| baremTTY(0.6.0) ST` | name and version |
| `TERM_PROGRAM`, `TERM_PROGRAM_VERSION` | `baremTTY` | the same in the environment |

Until 0.2.0 the second answer was that of xterm 354, which was not true. Programs hardly use it.
Known to us is Vim, which turns on the modern mouse protocol if the version is at least 277, the
version of xterm that introduced it. The numbers since 0.3.0 happen to be larger.

`TERM` is `xterm-256color`, because this entry exists everywhere, also on machines reached by SSH. It
describes some things that baremTTY lacks, see [Terminfo](#terminfo), of which only blinking text is
noticeable.

## Control sequences

- **Movement and tabs:** CUU, CUD, CUF, CUB, CNL, CPL, CHA, CUP, HVP, HPA, HPR, VPA, VPR, CHT, CBT, HTS,
  TBC, IND, NEL, RI, DECSC, DECRC, SCOSC, SCORC
- **Editing:** ED, EL, ECH, ICH, DCH, IL, DL, REP, SU, SD, DECSTBM, DECALN
- **Modes:** IRM (4), LNM (20), and the private ones 1, 5, 6, 7, 12, 25, 47, 1000, 1002, 1003, 1004, 1006,
  1007, 1047, 1048, 1049, 2004 (bracketed paste), 2026 (synchronized output) and 2027 (clusters, see
  [Unicode](unicode.md)). `CSI ? n s` saves private modes and `CSI ? n r` puts them back (XTSAVE, XTRESTORE), all of them without
  a number, as `kitten icat` needs it; this leaves out the screens and 2026
- **Attributes (SGR):** bold, faint, italic, reverse, hidden, struck out; underlines in the styles
  single, double, curly, dotted and dashed (`4:1` to `4:5`); 16, 256 and 24-bit colors with
  semicolons or colons. The color of underlines (58) is read but not used.
- **Strings (OSC):** 0 and 2 (title), 4, 10, 11, 12, 104, 110, 111, 112 (colors, also as questions), 8
  (links), 52 (clipboard)
- **Images (APC G):** the [graphics protocol](#images) of kitty
- **Others:** DECSCUSR (shape of the cursor, blinking or steady), DECSTR, RIS, DEC Special Graphics

Everything else is recognized as a sequence and ignored. CAN and SUB cancel a sequence. Strings end
with ST or, for OSC, with BEL. The parts of a sequence are bounded: 32 parameters up to 65535, 4096
bytes in a string, or 1 MiB of decoded text for the clipboard and of data for images. The control characters of 8 bits
(C1) are not used, since they cannot be told apart from malformed UTF-8.

## Questions

| Question | Answer |
|---|---|
| `CSI 5 n`, `CSI 6 n`, `CSI ? 6 n` | status and position of the cursor |
| `CSI ? n $ p`, `CSI n $ p` (DECRQM) | 1 set, 2 reset, 0 unknown, for all modes above |
| `CSI 14 t` | size of the text area in pixels |
| `CSI 16 t` | size of a cell in pixels |
| `CSI 18 t` | size of the text area in cells |
| `CSI ? u` | flags of the keyboard protocol |
| `DCS $ q … ST` (DECRQSS) | for `m`, `r` and `SP q` |
| `DCS + q … ST` (XTGETTCAP) | for `TN`, `Co`, `colors`, `RGB`, `Smulx`, `Ss` and `Se` |

**Pixels are those of the framebuffer.** On an output with scale 2 a cell has twice as many as in the
logical coordinates of the compositor. The window size of the pseudoterminal (`TIOCGWINSZ`) uses the
same ones, so `rows × cell height` is always the height of the text area. The margins, the title bar
and the scroll bar do not belong to it. Wayland does not tell a window its position or the size of
the screen, so questions about them are not answered.

## Keyboard

By default keys are encoded like those of xterm. Programs can turn on the
[keyboard protocol of kitty](https://sw.kovidgoyal.net/kitty/keyboard-protocol/). All five
enhancements are implemented:

| Flag | Effect |
|--:|---|
| 1 | Esc, combinations with Ctrl and Alt, and the keypad become unambiguous |
| 2 | repetitions and releases are reported |
| 4 | the shifted key and the key at the same place of a US keyboard are added |
| 8 | keys that produce text are reported as keys too, and so are modifiers and locks |
| 16 | the text is added to these reports |

`CSI > flags u` saves the current flags and sets new ones, `CSI < n u` returns to saved ones, and
`CSI = flags ; mode u` changes them. Both screens have their own, of which 16 are saved at most; then the
oldest is forgotten. RIS and DECSTR reset them.

Shift, Ctrl, Alt and Super are reported, and CapsLock and NumLock as far as the protocol demands it.
Hyper and Meta are not. xterm's `modifyOtherKeys` is not supported.

### Characters that take several keys

Dead keys and the Compose key follow the sequences of the locale, or those in `~/.XCompose`. Without a locale
the English ones are used. A combination that does not exist is dropped, so Esc cancels. Shortcuts with Ctrl, Alt
or Super always work and end the sequence.

Input methods are supported through `text-input-unstable-v3`, which GNOME, KDE and sway offer for IBus and
Fcitx. Unfinished text is shown underlined at the cursor and does not reach the program. Requests to delete text
around the cursor are ignored, since a terminal cannot know what belongs to the input. With an input method the
compositor passes every key through it first; `keyboard.input_method = false` avoids that.

A program only sees the result: as plain text, or as `CSI 0 ; ; text u` if it asked for flags 8 and 16. The keys that
were used for it are not reported, nor are their releases.

`tests/integration/compare_keys.py` types about 3000 combinations into baremTTY and kitty and compares
the bytes. The intended differences are listed there; most are releases of Enter, Tab and Backspace
together with modifiers, which the text of the protocol excludes and kitty reports.

Keys that the terminal uses itself never reach the program, nor do their releases: Ctrl+Shift+C, V, F, N, T, W, O, E, S, D and F11,
Ctrl with +, - and 0, Shift+Insert, and Shift with Page Up, Page Down, Home and End while the normal
screen is shown. With more than one tab there are also Alt+1 to 9, and Ctrl with Tab, Page Up and Page Down.
With more than one pane there are also Ctrl+Shift and Alt+Shift with an arrow key, and Ctrl+Shift+Enter.

## Tabs

A window can have several tabs, each with a program and a history of its own, or with several of them in [panes](#panes). There
can be 32 tabs and panes in all.

| Key or mouse | Effect |
|---|---|
| Ctrl+Shift+T, the button with the plus | a new tab with the shell, in the current directory |
| Ctrl+Tab, Ctrl+Page Down; wheel over the tabs | the next tab |
| Ctrl+Shift+Tab, Ctrl+Page Up | the previous one |
| Alt+1 to 9 | the tab with this number. The keypad does not count |
| Ctrl+Shift+Page Up, Ctrl+Shift+Page Down; dragging | move the tab |
| the cross, middle button; Ctrl+Shift+W | close the tab, and the window with the last one |

The mark at the end of a hidden tab tells what has happened there since it was last seen:

| Mark | Meaning |
|---|---|
| gray ring | the program is printing something |
| blue dot | it has printed something, and then nothing for three seconds: it may be done, or wait for an answer |
| yellow dot and name | it has rung the bell (BEL), which many programs can be told to do when they need somebody |

A tab has the title that its program has set. Without one it shows the program and its directory, or the directory alone if
the shell waits for a command.

If something other than the shell runs in a tab, or a loop of the shell that starts programs, closing it takes a second time; the first one says what runs. The same is
true for a window with several tabs. The programs then receive SIGHUP. The window also closes when the program in the
last tab ends. With `-e COMMAND` the command runs in the first tab, the others have the shell, and the exit status is that of
the command if it has ended.

Where the compositor draws no title bar, the tabs are in that of baremTTY and take no room from the text. Elsewhere, and in
fullscreen, they get a line of their own as soon as there are two. A hidden terminal keeps its size, and its program learns
about a new one when it is shown again. In the history a line needs 16 bytes for each cell up to its last character: about 9 MiB
for each tab with 10 000 lines of 60 characters.

## Panes

A tab can be divided, so that several programs are visible at once.

| Key or mouse | Effect |
|---|---|
| Ctrl+Shift+O | a new pane with the shell at the right side of the present one, in its directory |
| Ctrl+Shift+E | the same below it |
| Ctrl+Shift with an arrow key; click | go to another pane |
| Alt+Shift with an arrow key; dragging the line | move the line between two panes |
| Double click on a line | give all panes of the tab the same size |
| Ctrl+Shift+Enter | show the pane alone, and all of them again |
| Ctrl+Shift+W | close the pane, and the tab with the last one |

The pane that receives the input has a blue line at its upper edge, and its cursor is not hollow. The title is that of its program.
A pane that is shown alone has the number of the hidden ones behind its title, as in `vim (+2)`. Going to another one shows all of them again.

Ctrl+Shift with a letter always belongs to the terminal, the other keys only if there are several panes. The arrows with Ctrl+Alt, which
other terminals use, change the workspace on GNOME.

The wheel, the scroll bar, links and what is dropped belong to the pane below the pointer, also without a click before. A search and a
selection stay in their pane. A pane has at least 10 columns and 2 rows; if there is no room for two of them, it cannot be divided.
When the window becomes smaller, all panes do in proportion. Panes that are hidden behind another one keep their size, like hidden tabs.

If something other than the shell runs in a pane, closing it takes a second time, as with tabs.

## Images

Programs show images with the [graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/) of kitty:

```sh
kitten icat picture.png
chafa -f kitty picture.png
timg -pk picture.png
```

Many programs only use it if they know the name of the terminal, so they may need an option such as these. Over SSH it works as well,
since the pixels are part of the output.

| | |
|---|---|
| Actions | send, show, both, ask, remove (every way except for that of frames, the places alone or also the data) |
| Formats | PNG, RGB, RGBA; compressed with zlib; in one piece or many |
| Ways | in the output; temporary files; other files only with [`security.image_files`](configuration.md) |
| Place | a part of the image, an offset in the cell, a size in cells, above or below the text (`z`), with or without moving the cursor |
| In text | the character U+10EEEE stands for a cell of an image, with marks or neighbors that tell which one |

Images scroll with the text, also into the history and out of it. They move along when lines are wrapped again, and keep their
size in cells when the font changes. `clear` removes them. Copied text does not contain them.

**tmux** needs `set -g allow-passthrough on`, and a program that knows how to use it, such as
`kitten icat --passthrough=tmux --unicode-placeholder`.

Not supported:

- animations: the first frame stays;
- shared memory, relative placements and indexed colors, which programs are told if they ask;
- the number of a placement in the color of the underline;
- Sixel and the images of iTerm2.

## Search

Ctrl+Shift+F opens a line at the bottom, or at the top if it would cover the match. The text is looked for while it
is typed, from the visible part towards older output:

| Key | Effect |
|---|---|
| Enter, Up | the next older match |
| Shift+Enter, Down | the next newer one |
| Backspace | removes a character |
| Ctrl+Shift+V | adds the first line of the clipboard |
| Ctrl+Shift+C | copies the match, which is selected |
| Esc | closes the line. The view and the selection stay |

After the last match the search goes on at the other end. Capital and small letters are the same until the text
contains a capital one; this covers the Latin, Greek and Cyrillic alphabets, without the Turkish `i`. Lines that were
wrapped count as one, and there are no regular expressions. While the line is open, the program gets no keys, but its
output goes on.

Every change of the text searches again. If nothing is found, a million lines of 75 characters take 0.1 to 0.6 s
(Ryzen 9 9955HX in power-saving mode, December 2026); the history has 10000 lines unless it is configured.

## Links

Text can belong to a link (OSC 8). Nothing shows this until Ctrl is held: then the link under the
pointer is underlined and its complete address is shown in the last row. Ctrl and a click open it with
`xdg-open`. The terminal **never** opens anything without such a click.

- Only `http`, `https` and `mailto` are opened. A `file` address could start a program.
- Addresses contain printable ASCII only, so no other characters can imitate a known name.
- The address is passed as an argument, without a shell.
- They have up to 2083 bytes, and up to 4096 different ones are kept. Those that no longer belong to any
  text make room for new ones.
- While a program uses the mouse, hold Shift as well.

## Clipboard

Programs can write to the clipboard with OSC 52, **if the user has allowed it** in the configuration.
It is off by default: output can come from another machine, or from a file that somebody else has made,
and what it puts into the clipboard may be pasted into a shell later. Programs can **never read** the
clipboard. Questions for its contents are not answered, whatever the configuration says.

Text has to be valid base64 and valid UTF-8 without NUL, and up to 1 MiB. Anything else changes
nothing.

Pasted text never contains control characters except for tabs and line breaks, so it cannot leave
the bracketed paste mode.

Text and files can be dragged into the window; both arrive like pasted text. Files become paths and links stay
addresses, each followed by a space. Every character with a meaning for shells gets a backslash, which Bash, Dash, Zsh
and Fish read alike. A file with control characters in its name, such as a line break, is left out and a warning is
logged.

## Terminfo

`terminfo/baremtty.terminfo` describes `xterm-baremtty`. It contains what baremTTY adds to
`xterm-256color`: 24-bit color, styles for underlines, links and synchronized output. It leaves out what
is missing: blinking, left and right margins, the title stack, printing and separate codes of the
keypad.

```sh
make install-terminfo                                    # into ~/.terminfo, for the current user
tic -x -o ~/.terminfo terminfo/baremtty.terminfo         # the same by hand
TERM=xterm-baremtty nvim                                 # try it for one program
```

The entry is not the default, because a program that does not find it often does not start at all.

**SSH** ([servers](servers.md) from a list) passes `TERM` on. With the default there is nothing to do. If you use `xterm-baremtty`, install the
entry on the other machine too, which needs no privileges there:

```sh
infocmp -x xterm-baremtty | ssh HOST 'tic -x -o ~/.terminfo /dev/stdin'
```

or connect with `TERM=xterm-256color ssh HOST`.

`make test-terminfo` compiles the entry and checks its strings.
