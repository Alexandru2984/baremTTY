# Roadmap

Provisional. Version numbers order the work; they are not deadlines, and later entries will
change as earlier ones are finished.

| Version | Topic | Scope |
|---|---|---|
| 0.1 | From Assembly to Pixels | window, software renderer, text, input, SIMD kernels |
| 0.2 | Terminal foundation | PTY, shell, escape sequence parser, screen grid, key encoding, selection and copying, font fallback |
| 0.3 | Compatibility | combining marks, primary selection, configuration file, hyperlinks, terminfo, conformance tests |
| 0.4 | GPU rendering | OpenGL through EGL, next to the software renderer |
| later | | XCB backend, Vulkan, advanced UI, agent workspaces |
| 1.0 | Daily driver candidate | stable enough to replace another terminal |

0.1 and 0.2 are finished. Known weakness of 0.2: Ghostty takes in plain text faster
(see [benchmarks](benchmarks.md)). baremTTY reads and interprets on one thread, taking turns;
reading on a second one is the next thing to try.
