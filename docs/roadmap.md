# Roadmap

Provisional. Version numbers order the work; they are not deadlines, and later entries will
change as earlier ones are finished.

| Version | Topic | Scope |
|---|---|---|
| 0.1 | From Assembly to Pixels | window, software renderer, text, input, SIMD kernels |
| 0.2 | Terminal foundation | PTY, shell, escape sequence parser, screen grid, key encoding |
| 0.3 | Compatibility | Unicode widths and combining marks, font fallback, terminfo, conformance tests |
| 0.4 | GPU rendering | OpenGL through EGL, next to the software renderer |
| later | | XCB backend, Vulkan, advanced UI, agent workspaces |
| 1.0 | Daily driver candidate | stable enough to replace another terminal |

Known gaps of 0.1 that 0.2 needs closed first: the event loop has to wait for more than the
Wayland socket, and keys have to repeat.
