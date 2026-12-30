# Configuration

baremTTY reads `$XDG_CONFIG_HOME/baremtty/config.toml`, or `~/.config/baremtty/config.toml` if the variable
is not set. The file is optional, and the terminal never creates or changes it. It is read once, when
a window opens.

[config.example.toml](config.example.toml) contains every setting with its default value:

```sh
mkdir -p ~/.config/baremtty
cp docs/config.example.toml ~/.config/baremtty/config.toml
baremtty --check-config
```

## On the command line

| Option | Effect |
|---|---|
| `--set=KEY=VALUE` | changes one setting, for example `--set=font.size=18`. Strings need no quotation marks |
| `--config=PATH` | uses another file, which has to exist |
| `--no-config` | uses the defaults |
| `--check-config` | lists the mistakes of the file and exits, with status 1 if there are any |

The command line wins over the file, and later options over earlier ones. `--font-size`, `--cpu-path`,
`--frame-log` and `--diagnostics` are short forms of `--set`.

## Settings

| Setting | Values | Default | |
|---|---|---|---|
| `font.family` | name of a family | `"monospace"` | looked up with Fontconfig; the default is the font chosen by the system |
| `font.size` | 6 to 72 | `15` | in logical pixels. Ctrl with `+` and `-` changes it, Ctrl+0 returns to this one |
| `font.fallback` | list of families | `[]` | tried in this order for characters that the font lacks, before Fontconfig chooses one |
| `font.ligatures` | true, false | `false` | joins operators such as `->` and `!=` if the font has ligatures |
| `font.color_emoji` | true, false | `true` | otherwise emoji are drawn in one color, if a font has them |
| `colors.foreground`, `colors.background`, `colors.cursor`, `colors.selection` | `"#rrggbb"` | | programs can change the first three until they reset them |
| `colors.palette` | list of 16 colors | | black, red, green, yellow, blue, magenta, cyan, white, then the bright ones |
| `cursor.style` | `"block"`, `"underline"`, `"bar"` | `"block"` | until a program asks for another one |
| `cursor.blink` | true, false | `false` | it blinks in the active window, for ten seconds after the last key or output |
| `scrollback.lines` | 0 to 1000000 | `10000` | for each tab and pane. A line takes 24 bytes, and 16 for each cell up to its last character: 100 000 lines with 60 characters need 94 MiB |
| `window.padding` | 0 to 100 | `8` | around the text, in logical pixels |
| `window.columns`, `window.rows` | 1 to 1000 | `100`, `30` | size of a new window, unless the compositor decides |
| `shell.program` | name or path | | the shell of the user if it is missing |
| `shell.arguments` | list of strings | `[]` | passed as they are, nothing is expanded |
| `shell.term` | name | `"xterm-256color"` | value of `TERM`, see [Terminfo](terminal.md#terminfo) |
| `keyboard.input_method` | true, false | `true` | accepts text from [input methods](terminal.md#characters-that-take-several-keys) |
| `unicode.ambiguous_width` | `"narrow"`, `"wide"` | `"narrow"` | see [Unicode](unicode.md); programs have to agree |
| `security.clipboard_write` | true, false | `false` | lets programs write to the clipboard (OSC 52), see [Clipboard](terminal.md#clipboard) |
| `security.image_files` | true, false | `false` | lets programs show any image file by its name, see [Images](terminal.md#images) |
| `security.open_links` | true, false | `true` | Ctrl and a click open a link |
| `renderer.backend` | `"software"` | `"software"` | there is no other |
| `renderer.cpu_path` | `"auto"`, `"c3"`, `"sse2"`, `"avx2"` | `"auto"` | the best kernels for the CPU, or certain ones |
| `renderer.frame_limit` | 0 to 1000 | `0` | frames per second. 0 follows the screen; a limit saves energy, but adds latency |
| `diagnostics.enabled` | true, false | `false` | logs debug messages and prints a summary at the end |
| `diagnostics.frame_log` | path | | times of every frame as CSV, written at the end, see [Benchmarks](benchmarks.md) |

Frames are always synchronized with the screen: one is drawn as soon as the compositor is ready for it
and something has changed.

## Mistakes

A mistake never keeps the terminal from starting. It is shown in the new window and written to the
standard error output with its line, and the setting keeps its default value. That applies to unknown
settings, wrong types, numbers out of range, colors with a typo and settings given twice, of which
the first one counts. A file that is larger than 64 KiB or not valid UTF-8 is ignored as a whole. On the
command line mistakes are errors.

## Servers

The list of [servers](servers.md#the-file) is in a file next to this one, `servers.toml`.

## The format

The file is a part of [TOML](https://toml.io): tables, strings in one line, whole numbers, booleans and
lists of strings. Every file that baremTTY accepts means the same to other TOML parsers. Dates,
decimal numbers, inline tables, dotted keys and quoted keys do not exist here, because no setting
needs them; they are reported as mistakes.

TOML is well known and has comments. The reader is about 200 lines of code, so a library is not worth it.
JSON has no comments, and a format of its own would have to be learned.

**Nothing in the file is executed**, except for the shell that it names, and no part of it is
passed to a shell for expansion. `~` and variables are not replaced.
