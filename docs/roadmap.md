# Roadmap

Provisional. Version numbers order the work; they are not deadlines, and later entries will
change as earlier ones are finished.

| Version | Topic | Scope |
|---|---|---|
| 0.1 | From Assembly to Pixels | window, software renderer, text, input, SIMD kernels |
| 0.2 | Terminal foundation | PTY, shell, escape sequence parser, screen grid, key encoding, selection and copying, font fallback |
| 0.3 | Correctness and compatibility | grapheme clusters, shaping, ligatures, color emoji, keyboard protocol, links, settings, fractional scales, fuzzing, latency and pacing measurements |
| 0.4 | Everyday use | dead keys, compose sequences, input methods, search in the history, all frames under load |
| 0.5 | GPU rendering | OpenGL through EGL, next to the software renderer |
| later | | XCB backend, Vulkan, advanced UI, agent workspaces |
| 1.0 | Daily driver candidate | stable enough to replace another terminal |

0.1 to 0.3 are finished, and what is done of 0.4 is in the [changelog](../CHANGELOG.md) too.

Known weaknesses:

- Ghostty takes in plain text faster (see [benchmarks](benchmarks.md)). baremTTY reads and interprets on
  one thread, taking turns; reading on a second one is the next thing to try.
- Vim, Neovim, Zsh, Fish and SSH were not tested (see [compatibility](compatibility.md)).
- Memory that became free after zooming with a full history is kept for later use.
