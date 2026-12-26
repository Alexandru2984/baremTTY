# Architecture

baremTTY 0.1 is a single-threaded program. Dependencies point downwards only:

```
bt                      src/main.c3              command line, exit status
bt::app                 src/app/                 demonstration: state, scene, options, report
bt::platform::wayland   src/platform/wayland/    window, buffers, seat, clipboard
bt::platform            src/platform/platform.c3 interface between application and backend
bt::text                src/text/                Fontconfig lookup, FreeType, glyph cache
bt::input               src/input/               events, libxkbcommon keyboard state, key repeat
bt::gfx                 src/render/              framebuffer, canvas, kernels, dispatch
bt::diag, bt::stats     src/diagnostics/         counters and timing statistics
bt::cpu                 src/cpu/                 CPU feature detection
bt::wl                  generated + client.c3    libwayland bindings
                        asm/x86_64/              CPU probe and pixel kernels
```

`bt::gfx`, `bt::text` and `bt::input` know nothing about Wayland. The application implements
`WindowHandler` (`draw`, `key_event`, `pointer_event`, `focus_changed`, `text_pasted`) and never
sees a protocol object.

## Wayland bindings

libwayland's request functions are static inline C and cannot be linked from C3.
`tools/wayland_bindings.c3` generates equivalent C3 wrappers, enums and listener structs from the
protocol XML installed on the system. The interface tables for xdg-shell come from
`wayland-scanner private-code`. The layouts of hand-written foreign structs are checked against
the C headers by a test (`tests/native/abi_layout.c`).

## Window lifecycle

1. `wayland::open()` connects, binds `wl_compositor` (v4 to v6), `wl_shm`, `xdg_wm_base` (up to
   v5) and the first `wl_seat` (v5 to v7), and checks that XRGB8888 is supported.
2. It creates the surface and toplevel and commits **without a buffer**, as xdg-shell requires.
3. The first `xdg_surface.configure` is acknowledged; only then is a frame drawn and attached.
4. Later configure events change the size and always cause a new frame, because acknowledged
   state takes effect with the next commit. A size of zero keeps the current one.
5. `Window.run()` returns when the compositor or the application asks to close, or with a fault
   when the connection is lost. `Window.close()` releases everything, also after a partial open.

`run()` dispatches queued events, draws if needed, flushes, and blocks in `poll()` until the
compositor sends something, the clipboard delivers data, or a held key has to repeat. Without a
held key there is no timeout, so a window that does not change does not wake up. At most one
frame is in flight: after a commit nothing is drawn until the frame callback arrives, and redraw
requests in between are merged.

## Input

- **Key repeat** is the client's job on Wayland. `KeyRepeat` decides when a held key produces
  another event, using the rate and delay sent by the compositor. It is given the time instead of
  reading the clock. The keymap decides which keys repeat, and losing the focus stops it. After a
  stall, missed repetitions are skipped.
- **Pasting** is asynchronous. `request_paste()` hands the write end of a pipe to the owner of the
  clipboard, and the event loop reads the other end in pieces. An owner that never delivers cannot
  block the window. More than 16 MiB are refused. The text is untrusted: `TextArea.insert()` drops
  control characters and replaces malformed UTF-8.
- **Scrolling** is reported in whole wheel steps, or in logical pixels by touch pads.

`TextArea` in `src/app/` holds the text of the demonstration, the cursor, and the division into
rows. An edit keeps the rows that start before it and wraps the text from there on; a new width
wraps everything. Moving the cursor or editing scrolls to the cursor, scrolling leaves it alone.

## Shared memory buffers

`BufferPool` has three slots, created on demand. A slot owns a memfd, its mapping, a
`wl_shm_pool` covering all of it and one `wl_buffer`.

| State | Entered by | Allowed |
|---|---|---|
| empty | start, `release_memory` | allocate |
| free | `wl_buffer.release` | draw, change size, unmap |
| busy | commit | nothing until the release event |

- The pages are reserved with `posix_fallocate`, so running out of memory is an error during
  allocation and not a `SIGBUS` while drawing. The file is sealed against shrinking.
- Capacities are rounded up to 1 MiB so that an interactive resize mostly reuses its mapping.
  Free slots of a size that is no longer shown are released.
- If all slots are busy the frame is postponed; the release event wakes the loop.

## Rendering

A `Framebuffer` is a view of memory owned by someone else: pixels, width, height and stride.
`wrap()` checks dimensions, alignment and length once. The format is XRGB8888, a little-endian
`0xXXRRGGBB` word per pixel. Rows are padded to 64 bytes and an axis is limited to 16384 pixels,
so every size fits the `int32` used by `wl_shm`.

`Canvas` combines a framebuffer with a `KernelSet`. It clips each operation in 64-bit arithmetic
and calls kernels only with rectangles that lie inside the framebuffer. Every frame is drawn
completely and the whole buffer is marked as damaged; there is no damage tracking yet.

Text is one code point per cell. FreeType renders 8-bit coverage masks, which are cached (at most
1024 glyphs per font) and blended by `Canvas.draw_mask()` in C3.

## Assembly interface

All routines follow the System V AMD64 ABI, are leaf functions, use no stack and are position
independent. The headers of the `.asm` files list the registers they clobber.

```c
uint32_t bt_cpu_features(void);
void bt_fill_rect_sse2 (uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t color);
void bt_fill_rect_avx2 (uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t color);
void bt_blend_rect_sse2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t argb);
void bt_blend_rect_avx2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t argb);
```

| Topic | Contract of the kernels |
|---|---|
| Units | width in pixels, height in rows, stride in bytes |
| Alignment | `pixels` and `stride` are multiples of 4; nothing more is required |
| Ownership | the caller owns the memory; nothing is retained |
| Bounds | exactly `width` x `height` pixels are written; row padding is not touched, not even with its old value |
| Empty | a zero width or height is a no-op that does not dereference `pixels` |
| Errors | none are reported; invalid arguments are the caller's bug, which `Canvas` prevents |
| CPU | SSE2 is part of x86-64; the AVX2 versions need AVX, AVX2 and saved YMM state |
| State | the AVX2 versions end with `vzeroupper` |

Fill stores the color unmodified. Blend composites a color that is not premultiplied over opaque
pixels, `round((source * alpha + destination * (255 - alpha)) / 255)` per channel, and sets the
unused byte to 0xFF. The assembly result is identical to the C3 reference bit for bit.

The entry points are private to `bt::gfx`. `kernels_for(path, features)` is the only way to get
them and returns a fault for a path the CPU cannot execute. AVX2 is used when CPUID reports AVX
and AVX2 **and** XCR0 shows that the operating system saves the YMM registers; otherwise SSE2.
`--cpu-path` forces a path. The C3 kernels are the reference and are never chosen automatically.

### How the kernels are tested

- Differential tests compare each kernel with the reference for all small widths, alignments and
  strides, for random shapes and for whole framebuffers. The buffers end or start at an
  inaccessible page, so an access outside of them crashes the test.
- The blend arithmetic is compared for every combination of alpha, source and destination value.
- `tests/native/abi_probe.asm` calls each routine with known register contents and reports
  changed callee-saved registers, a wrong stack pointer, a set direction flag and, where the CPU
  can tell, dirty upper YMM halves.

## Errors

Functions that can fail return C3 optionals with a named fault. The place that knows the details
logs them, callers pass the fault on, and `main` exits with status 1 (2 for a wrong command
line). Protocol errors are logged with the interface and object they refer to.

## Extension points

These are places where later milestones are expected to connect, not finished abstractions:

- another windowing backend provides the methods of `wayland::Window` and calls `WindowHandler`;
- another kernel is a function with the `RectKernel` signature, a `CpuPath` value and a case in
  `kernels_for()`; the differential tests take a new entry in their table;
- a terminal grid replaces the demonstration as the implementation of `WindowHandler`. The event
  loop then has to poll the PTY too, next to the clipboard pipe in `wait_for_events()`.
