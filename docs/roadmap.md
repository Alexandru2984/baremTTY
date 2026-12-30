# Roadmap

Provisional. Version numbers order the work; they are not deadlines, and later entries will
change as earlier ones are finished.

| Version | Topic | Scope |
|---|---|---|
| 0.1 | From Assembly to Pixels | window, software renderer, text, input, SIMD kernels |
| 0.2 | Terminal foundation | PTY, shell, escape sequence parser, screen grid, key encoding, selection and copying, font fallback |
| 0.3 | Correctness and compatibility | grapheme clusters, shaping, ligatures, color emoji, keyboard protocol, links, settings, fractional scales, fuzzing, latency and pacing measurements |
| 0.4 | Everyday use | dead keys, compose sequences, input methods, search in the history, dragging files, all frames under load, tests with editors, shells and SSH, long runs |
| 0.5 | Several programs | tabs, images through the protocol of kitty, a history that takes as much memory as its text, reports after a crash, tests with plugins, hours of work in several tabs |
| 0.6 | Several programs at a glance | panes that divide a tab, hours of work with them |
| 0.7 | Servers | a list of SSH servers, connections that come back in the same tab, colors; keys and passwords stay with `ssh` |
| later | | copying files over SSH, Sixel, the images of iTerm2, animations, OpenGL through EGL next to the software renderer, XCB backend, Vulkan, advanced UI, agent workspaces |
| 1.0 | Daily driver candidate | stable enough to replace another terminal |

0.1 to 0.6 are finished; the [changelog](../CHANGELOG.md) says what they contain.

Known weaknesses:

- Ghostty takes in plain text faster, if the kernel does not process it (see [benchmarks](benchmarks.md)). A second
  thread for reading [would not help ordinary programs](benchmarks.md#one-thread-or-two).
- Of plugins and themes only [a few](compatibility.md#matrix) were tested.
