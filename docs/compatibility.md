# Compatibility with applications

What was checked with which program, and how. "Compatible" would be too strong a word for any of
them: each was used through a few of its functions, not all.

## How

- **Compared.** `make test-applications` runs the program in tmux with an empty home directory, types
  keys, and lets the terminal core interpret the same output. The text of both screens has to be the
  same after every step. This covers what the output *does*, not its colors, and not the keyboard,
  because tmux passes the keys on.
- **In a window.** `make test-wayland` starts the program in the real terminal inside a headless
  compositor, looks whether something is drawn, presses a key and expects the program to end with
  status 0.
- **By hand.** Somebody used it in a window on a desktop. The version is given, since later changes were
  not necessarily tried again.
- **Not checked** means exactly that. It is no hint that something is broken.

## Matrix

Measured on Ubuntu 26.04 with 0.3.0; Vim, Neovim, Zsh, Fish and SSH later, and plugins and the rows below them with
0.5.0-dev, see the [changelog](../CHANGELOG.md).

| Program | Compared with tmux | In a window | By hand |
|---|---|---|---|
| Bash | editing a line, history search, long output | yes, in most scenarios | 0.2.0, by the owner |
| Readline (Python prompt) | long lines, several lines, history | no | no |
| less | paging, searching, jumping | opens, quits | no |
| man | paging, searching | opens, quits | no |
| nano | editing wide characters, searching, cutting, help | no | no |
| tmux | dividing the window, scrolling, moving between the parts | no | no |
| htop | setup, help | opens, quits | no |
| top | help | opens, quits | no |
| btop | processes, menu | opens, quits | no |
| git | `log --graph -p` in a pager, `add -p` | no | no |
| gdb (ncurses, `-tui`) | disassembly, redrawing | no | no |
| whiptail (newt) | menu | no | no |
| Claude Code | imitated output only, see below | no | 0.2.0, by the owner: first functions |
| OpenCode | imitated output only | no | 0.2.0, by the owner: first functions |
| Codex CLI | imitated output only | no | 0.5.0-dev, by the owner: ordinary use |
| Vim 9.1, Neovim 0.11 | inserting, splitting, searching, indenting, syntax colors, `世界` and emoji | typing, mouse, wheel, pasting, Ctrl and Shift with special keys; Neovim tells Ctrl+I from Tab | no |
| Zsh 5.9, Fish 4.2 | history search, menu of completions | editing a command with `ß` and `世`, history, Ctrl+C | no |
| Zsh with powerlevel9k, autosuggestions and syntax highlighting | prompt of two lines with Git, menu of completions, suggestions | looked at | no |
| Bash and Fish with Starship 1.22 | prompt with Git, completion, an open quote | Bash looked at | no |
| Vim with airline, gitgutter, ctrlp, fugitive | changes, splitting, searching for files, `:Git`, tabs, 24 bit colors | looked at | no |
| Neovim with lualine, diagnostics, signs | changes, splitting, buffers, help | looked at | no |
| fzf, Midnight Commander, ranger, lazygit, tig, delta | searching with a preview, menus, viewing, panels, history, two columns | looked at, except for ranger and tig | no |
| SSH (OpenSSH 10.2) | no | size and resizing, `TERM`, Backspace after `世`, exit status; both ends on one machine | no |

Vim, Neovim, Zsh and Fish without plugins ran without any settings. The plugins are those of Ubuntu 26.04, with the settings in
`tests/integration/applications.py`; collections like Oh My Zsh or LazyVim were not tried. Their icons need a font that has them.
The tests are skipped if a program is not installed.

**Images** were looked at in a window of a headless compositor: `kitten icat` 0.45.0 with PNG files and an animated GIF, of
which the first frame stays, chafa 1.18.1 with `-f kitty`, timg 1.6.3 with `-pk`, and `kitten icat` inside of tmux 3.6 next to
another part of the window. The pictures of the automatic tests are written by hand.

**Agents for programming** are never started by the tests: that would need an account, could cost money
and would touch their configuration. Instead the test prints what such programs typically print, written
by hand: a prompt in a box that is drawn again below growing text, a spinner, diffs, tables, links,
synchronized output and the keyboard protocol. It says nothing about what a certain version really does.

## Known differences

- `TERM` is `xterm-256color`. Programs that look for the name of the terminal to turn on features do not
  know baremTTY, and stay with what the entry describes.
- Blinking text is steady. Sixel and the images of iTerm2 are not shown.
- `modifyOtherKeys` of xterm does not exist. Programs that ask for the keyboard protocol of kitty get
  combinations such as Shift+Enter; with others Shift+Enter is Enter.
- Drag and drop was tried by the owner with the file manager of GNOME, and in the tests with a source of their own.
- Input methods cannot change text that a program already has. They were tested with that of GNOME only, not
  with a real IBus or Fcitx.
- Programs cannot write to the clipboard until [OSC 52 is allowed](terminal.md#clipboard). Inside
  tmux or over SSH, "copied to clipboard" may therefore be wrong.
- Right-to-left text is shown in the order in which it arrives, see [Unicode](unicode.md#limits).

## Checking by hand

These need a person, and an account for the agents. Use a build that is not the terminal you work in, and
a directory without anything important.

### An agent (Claude Code, Codex CLI, OpenCode)

Start it with `build/release/baremtty -e claude` (or `codex`, `opencode`).

| What | How | Expected |
|---|---|---|
| Streaming | ask for a text of about 100 lines | grows without flicker; no old lines of the prompt are left above |
| Large code block | ask for a file of 300 lines | complete in the history (wheel, Shift+Page Up) |
| Markdown | ask for headings, a list and a table | bold and italic are visible, table lines meet |
| Syntax highlighting | ask for a diff | colors are distinct, backgrounds have no gaps |
| Menus | open `/` commands, use the arrow keys | the selected row follows, the rest stays |
| Permission dialog | ask for a harmless command such as `ls` | the box is complete, keys choose, afterwards it is gone |
| Prompt of several lines | Shift+Enter or what the program names | a new line, no message is sent |
| Pasting | copy 20 lines with `ț`, `世` and an emoji, Ctrl+Shift+V | one block of text, nothing is sent |
| Mouse | drag over text; with Shift if the program uses the mouse | the text is selected and Ctrl+Shift+C copies it |
| Resizing | drag the edge during streaming | the prompt box is redrawn in the new width |
| Alternate screen | open an external editor from the program and leave it | the former screen is back |
| Long session | an hour of work | typing feels as at the beginning; `ps -o rss,nlwp -C baremtty` stays level |

### Editors and shells

1. `vim` or `nvim` with a source file: scroll with Ctrl+D, split, search, and enter `世界` and `é`. The
   cursor stays on its character.
2. `:set mouse=a`: a click moves the cursor, dragging selects.
3. Zsh or Fish: completion menus disappear completely, suggestions are gray.

### SSH

1. `ssh HOST`, then `htop`, `less` and `tmux` there.
2. Resize the window. `stty size` gives the new size.
3. Cut the connection with `~.`. The shell is usable again; `reset` helps if a mode was left on.
