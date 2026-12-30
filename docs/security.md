# Security

Everything a program prints is untrusted: it can come from another machine or from a file that somebody
else has made. The same is true for the clipboard and for a configuration file that was copied from
somewhere. This page lists what baremTTY does about it, and what it does not.

## What output can do

| | |
|---|---|
| Write to the clipboard (OSC 52) | only if `security.clipboard_write` is on; off by default |
| Read the clipboard | never |
| Open something | never. Links open after Ctrl and a click, only `http`, `https` and `mailto`, without a shell |
| Make the terminal type | only fixed answers to questions, listed in [Terminal protocols](terminal.md#questions). The title cannot be asked for, and answers never contain text that the program has sent |
| Change the title | up to 255 bytes without control characters. It is also the name of the tab |
| Show images | yes, decoded by libpng and zlib; the sizes are checked before |
| Read files | only temporary ones that were made for images, see below; any image if `security.image_files` is on, off by default |
| Use memory | bounded, see below |

Pasted text loses its control characters, including the end marker of the bracketed paste mode and
the C1 control characters. Line breaks stay, so text pasted into a shell **without** bracketed paste
mode runs at each line break.

Names of files dragged into the window can be chosen by somebody else too, for example in an unpacked archive. Every
character with a meaning for a shell gets a backslash, and names with control characters are left out.

**Images as files.** The protocol lets a program name a file instead of sending its content. The program may run on another
machine, so by default this only works for regular files of the user in `/tmp`, `/dev/shm` or `$TMPDIR` whose path contains
`tty-graphics-protocol`, after all links are resolved. They are removed after that, as the protocol wants it. With
`security.image_files` any regular file outside of `/proc`, `/sys`, `/dev` and `/run` can be shown. Its content never goes back to
the program, and every failure gives the same answer, so nothing can be learned about files.

## Limits

| | |
|---|--:|
| Parameters of a sequence | 32, up to 65535 each |
| Title; link; other strings | 255; 2083; 4096 bytes |
| Text for the clipboard | 1 MiB decoded |
| Characters in one cluster | 32 |
| Different clusters, different links | 32768, 4096; unused ones make room |
| Lines of the history | `scrollback.lines`, at most a million |
| Side of an image; data of one; one sequence with a part of it | 10000 pixels; 64 MiB; 1 MiB |
| Images of a tab or pane; places where they are shown | 256 MiB of pixels and 4096; 4096. The oldest make room, first those that are not shown |
| Scaled rows of images of a window | 80 MiB |
| Fallback fonts, cached glyphs | 24; 4096 or 16 MiB |
| Pasted text | 16 MiB |
| Input waiting for a program that does not read it | 32 MiB, of which answers use up to 1 MiB |
| Configuration file; file with servers | 64 KiB each |
| Configuration of `ssh` | 1 MiB a file, 200 files, included up to 16 deep |
| Servers | 1000 |

Sequences that exceed a limit are ignored as a whole, except that parameters are clamped.

## After a crash

A failed bounds check, a signal like SIGSEGV or a damaged heap ends the window with all its tabs and panes. A report in
`$XDG_STATE_HOME/baremtty` (`~/.local/state/baremtty`) then says why and in which functions, readable by the user only. It contains the
version, the reason, addresses and names of functions, and nothing that was shown or typed. Nothing is sent anywhere. There is no core
dump, because it would contain the text of all tabs and panes. The names come from `/usr/bin/addr2line`, if there is one.

## Processes

The program runs in a session of its own with the pseudoterminal as its controlling terminal. It
inherits neither open files nor ignored signals, and no variables by which it could mistake the terminal for
another one. Everything else in the environment is passed on. Closing the window sends SIGHUP to
this one process, whose number cannot have been reused, because the terminal has not collected its
exit status yet; the kernel does the same for the foreground group of the pseudoterminal.

## Servers

The [list of servers](servers.md) starts the `ssh` from `$PATH`, and nothing else has to do with keys:

- **No secrets.** baremTTY has no place for passwords, passphrases or keys. It looks for names of files that end with `.pub` in
  `~/.ssh` to suggest their private keys, and opens neither of them. What `ssh` asks for is typed into `ssh`.
- **The configuration of `ssh` is only read,** to show names, addresses, users and ports. `ssh` reads it again itself and decides.
- **No shell** sees the command. Addresses, users and names from files or the keyboard can neither become an option of `ssh` nor a
  command: they contain only some characters, do not begin with a dash, and the address follows `--`.
- **Host keys** are checked by `ssh`, with its questions and its `known_hosts`. baremTTY passes no option about them.
- **Nothing connects by itself,** neither at the start nor after a connection was lost.
- **A command is never repeated.** Ctrl+Shift+D reads the arguments of the `ssh` in the pane from `/proc` and refuses those that do
  more than to log in.

The message about a lost connection is ordinary text, so the other side can print the same. Enter then goes to the other side.

## Testing

| | |
|---|---|
| `make test` | debug and optimized build, both with bounds checks and contracts |
| `make fuzz` | twelve targets under AddressSanitizer and LeakSanitizer, guided by coverage |
| `make test-memory` | the unit tests under Valgrind |
| `make test-hardening` | the properties of the executable listed below |
| `make test-crashes` | that the report about a crash is written, and without text of the terminal |
| `make test-resources` | memory, open files, threads and wake-ups after floods of output, zooming, pasting and resizing |
| `make test-wayland` | includes runs under Valgrind, if it is installed |

**Fuzzing.** c3c has no coverage instrumentation, and its LLVM is too new for the libFuzzer of
distributions. So `tests/fuzz/build.sh` adds the instrumentation to the generated assembly, as
AFL once did, and `tests/fuzz/engine.c3` generates, mutates, keeps and reduces inputs. The targets do not only wait
for crashes, they check results:

| Target | What has to hold |
|---|---|
| `terminal` | invariants of the screen after any output, mixed with resizing, scrolling, selections, keys and pastes |
| `split` | output cut into pieces has the same result as in one |
| `utf8` | malformed text is replaced as in a second decoder, written from table 3-7 of the Unicode Standard |
| `graphemes` | boundaries are those of a second implementation of UAX #29 |
| `config` | settings stay in their ranges |
| `servers` | what is read from the file with servers can be written and is then the same; a change leaves everything else alone; no text becomes an option of `ssh` |
| `ssh` | the same for names from any configuration of `ssh`, and that patterns end |
| `keys` | the encoding of any key in any state is short, and releases are only reported on request |
| `clipboard` | nothing but UTF-8 without NUL gets through, and nothing without permission |
| `uris` | names of dropped files contain no control characters, and nothing that a shell treats specially is left without a backslash |
| `canvas` | C3, SSE2 and AVX2 draw the same and nothing outside of the target |
| `pictures` | any data is refused or becomes valid pixels, and a row scaled on its own is the same as in the whole |

`make fuzz FUZZ_SECONDS=600 FUZZ_SEED=2` runs longer and with other inputs. A failure is reduced and written to
`build/fuzz/crash-TARGET-HASH`; `build/fuzz/baremtty-fuzz TARGET FILE` runs it again. Fixed ones
belong into `tests/fuzz/regressions/TARGET/`, which `make fuzz` checks first. MemorySanitizer,
UndefinedBehaviorSanitizer and ThreadSanitizer are not used: the first would need instrumented
libraries, C3 defines integer overflow, and there is only one thread.

**Valgrind** finds no errors, neither in the unit tests (`make test-memory`) nor in the whole terminal,
which also loses no memory. In the unit tests `--leak-check=full` shows one block of 256 bytes that
belongs to Fontconfig: they do not call `FcFini()`, which the terminal does at its end.

## The executable

| | |
|---|---|
| Position independent (ASLR) | yes |
| Stack not executable | yes, the NASM files say so too |
| Full RELRO, immediate binding | yes |
| Stack canaries | yes, `strong` |
| Probes for large stack frames | yes, inline |
| Bounds checks and contracts | yes, also in the release build: a mistake ends the terminal instead of corrupting its memory |
| `_FORTIFY_SOURCE` | no, it belongs to the headers of C |
| CET (IBT, shadow stack) | no, c3c cannot generate it |

The checks do not cover the assembly, which gets its rectangles already clipped. The differential
tests call it with buffers between inaccessible pages.

## Not covered

- PNG files from output are decoded by libpng and zlib of the system, in the same process. `make fuzz` calls them too, but
  does not see their inner coverage.
- Fonts are parsed by FreeType and HarfBuzz. They come from the system, never from output.
- The compositor is trusted, and so are all programs that run as the same user.
- Text that looks like something else, such as homoglyphs or bidirectional tricks, is shown as it is.

Please report problems privately through the security advisories of the repository on GitHub.
