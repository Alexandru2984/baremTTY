# Architecture

baremTTY is a single-threaded program. Dependencies point downwards only:

```
bt                      src/main.c3              command line, exit status
bt::app                 src/app/                 terminal window: tabs, panes, drawing, input, options
bt::demo                src/demo/                demonstration of the renderer (--demo, --frame-test)
bt::platform::wayland   src/platform/wayland/    window, buffers, seat, input methods, outputs, clipboard, dragging
bt::platform            src/platform/platform.c3 interface between application and backend
bt::term                src/term/                screen, history, control sequences, key encoding
bt::config              src/config/              settings file
bt::pty                 src/pty/                 pseudoterminal and the program in it
bt::ssh                 src/ssh/                 servers in files, the arguments of ssh
bt::text                src/text/                fonts, shaping, fallback, glyph cache, box characters
bt::unicode             src/unicode/             widths and grapheme clusters, generated tables
bt::input               src/input/               events, libxkbcommon keyboard state, key repeat
bt::gfx                 src/render/              framebuffer, canvas, kernels, dispatch, scaling
bt::image               src/image/               pixels from PNG files and other data of programs
bt::diag, bt::stats     src/diagnostics/         counters, log of the frames, timing statistics
bt::crash               src/crash/               report about a crash
bt::cpu                 src/cpu/                 CPU feature detection
bt::wl                  generated + client.c3    libwayland bindings
                        asm/x86_64/              CPU probe and pixel kernels
```

`bt::gfx`, `bt::text`, `bt::term`, `bt::pty` and `bt::input` know nothing about Wayland, and
`bt::term` neither reads files nor draws. The application implements `WindowHandler` (`draw`,
`key_event`, `text_entered`, `preedit_changed`, `pointer_event`, `focus_changed`, `close_requested`, `text_pasted`,
`uris_dropped`, `descriptor_ready`, `timer_expired`) and never sees a protocol object.

## Terminal

`Terminal.feed()` takes the output of the program in pieces of any size and changes the screen.
Answers to queries collect in `reply`, which the application sends back.

- **Parser.** A state machine after the DEC ANSI parser of Paul Williams, extended by UTF-8. Plain
  text, complete CSI sequences and line ends have shortcuts in front of it. They only exist for
  speed: a test feeds random input at once and byte by byte, and every cell has to be the same.
- **Grid.** Screen and history share a ring of lines, so scrolling moves no rows. A
  line knows how many of its cells are in use. The cells after them count as blank whatever is in
  the memory, therefore `Line.at()` reads and `Line.reserve()` precedes writing.
- **History** (`src/term/line_store.c3`). A row of the screen has cells for the whole width. When it leaves the screen, those in use are
  copied behind the line before it, into blocks of 64 KiB, and the new row at the bottom takes over its room. Lines are only
  added and removed at the ends, so a block becomes free as a whole and is used again. In a flood nothing is allocated.
- **Cells** have 16 bytes: code point, foreground, background and flags. A cluster of several code
  points is stored once in a table and the cell holds its number (see [Unicode](unicode.md)); links
  are numbered in the same way. A wide character is
  followed by a cell marked as its second half; every operation that would cut one erases both.
- **Wrapping again.** Lines remember whether the text continues in the next one. A new width joins
  and divides them again, and the cursor stays on its character. Blocks whose lines were read take those that are written, so a
  long history is never in the memory twice. The alternate screen is cropped.
- **Memory** that images and histories have left is returned to the system from 16 MiB on (`TerminalApp.return_memory()`).
- **Selection** refers to lines by a number that stays valid while the screen scrolls.
- **Search** walks over the ring line by line from a given place and goes on at the other end. It compares the code
  points in the cells, follows wrapped lines, and keeps no index: output would make one invalid all the time.
- **Images** (`src/term/images.c3`) are apart from the cells. A placement has the number of its first line, which stays valid
  while the screen scrolls, as for selections. So output costs one comparison per line if there are none. Wrapping again takes
  a mark along for every placement. `src/term/graphics.c3` interprets the commands.
- **Widths** and clusters come from tables generated from the data of Unicode, not from the C library.

## Tabs and panes

A `Pane` has all that belongs to one program: `Terminal`, `Pty`, the open search, and its `Place` in the window. A `Tab` has
a tree of `Part`s (`src/app/parts.c3`): each one is a pane, or two halves with a line between them and the share of the first.
The tree knows nothing about terminals and is tested on its own, with random divisions, removals and sizes.

The window has one `View`, whose fonts and glyphs all panes share, and shows one tab. All panes that are visible count
the frames together. The numbers, by which a buffer knows what it lacks, go on in the next terminal where the last one was
(`Terminal.continue_from()`).

Hidden programs are read as well, in shorter turns, so they never wait for somebody to look. The same is true for visible panes
without the input, so a flood in one does not delay the keys of another. While one pane is in the middle of a synchronized
frame, the others wait with theirs, except for the one with the input. A closed pane leaves its pidfd behind until its
program has ended, because somebody has to collect the status.

## Servers

`bt::ssh` knows files and arguments, and nothing about windows. `Book.read()` puts together what is in the file of the terminal
(`servers.c3`) and in the configuration of `ssh` (`ssh_config.c3`); `Server.command()` makes the arguments, and `read_login()` understands
those that somebody has typed. Changes go through `change_file()`, which replaces the lines of one table and nothing else.

A pane that was opened from the list has a `Connection` (`src/app/connections.c3`) with all that is needed to start it again. After
`ssh` has failed, the pane stays without a program: its `Pty` is closed, and Enter puts a new one into the same place. The list and
its form (`src/app/server_panel.c3`) are drawn over the panes in every frame while they are open, and get all keys before anything else.

## Program and pseudoterminal

`pty::spawn()` starts the program with `TERM=xterm-256color`. An error of `exec` comes back through
a pipe, so that a missing program is reported instead of an empty window. The kernel is told that the input is
UTF-8, because it edits the line for programs that do not do so themselves. The end of the program is
noticed through a pidfd. Input that the kernel does not accept at once waits in a queue.

The application reads for at most 4 ms before it returns to the event loop, and less if the compositor has sent
something, which it looks for every 0.1 ms. So a program that writes without end blocks neither the keyboard nor
drawing. After events of the compositor the program is served next, so neither can keep the other waiting. Between two frames the screen may
change any number of times; only the last state is drawn. A program can hold back drawing with
synchronized output (mode 2026) for up to 150 ms.

## Wayland bindings

libwayland's request functions are static inline C and cannot be linked from C3.
`tools/wayland_bindings.c3` generates equivalent C3 wrappers, enums and listener structs from the
protocol XML installed on the system. The interface tables for xdg-shell come from
`wayland-scanner private-code`. The layouts of hand-written foreign structs are checked against
the C headers by a test (`tests/native/abi_layout.c`).

## Window lifecycle

1. `wayland::open()` connects, binds `wl_compositor` (v4 to v6), `wl_shm`, `xdg_wm_base` (up to
   v5) and the first `wl_seat` (v5 to v7), and checks that XRGB8888 is supported. Fractional scales,
   the viewporter, presentation times, the primary selection and decorations are used if they exist.
2. It creates the surface and toplevel and commits **without a buffer**, as xdg-shell requires.
3. The first `xdg_surface.configure` is acknowledged; only then is a frame drawn and attached.
4. Later configure events change the size and always cause a new frame, because acknowledged
   state takes effect with the next commit. A size of zero keeps the current one.
5. `Window.run()` returns when the compositor or the application asks to close, or with a fault
   when the connection is lost. `Window.close()` releases everything, also after a partial open.

`run()` dispatches queued events, draws if needed, flushes, and blocks in `poll()` until the
compositor, the clipboard or a descriptor given to `watch()` has something, a held key has to
repeat, or the timer of the application expires. Without those there is no timeout, so a window
that does not change does not wake up. At most one frame is in flight: after a commit nothing is
drawn until the frame callback arrives, and redraw requests in between are merged.

Compositors are asked for a title bar through xdg-decoration. Where there is none, the application
draws its own and moves and resizes the window through the compositor.

**Scale.** Sizes of the compositor are logical; everything that is drawn is in physical pixels. With
`wp_fractional_scale_v1` the scale is a multiple of 1/120, the buffer has exactly the physical size
and a viewport maps it to the logical one, so nothing is resampled. Without the protocol the scale is
the whole number that the compositor or the outputs of the window ask for. A new scale loads the fonts in
the new size and empties the glyph cache. Pointer positions are converted once, where they arrive.

**Timing.** After a change the next frame is drawn as soon as the compositor is ready for it, or after the
pause of `renderer.frame_limit`. With `wp_presentation` the time at which a frame reached the screen is
recorded; the [frame log](benchmarks.md) follows a key from its arrival to that point.

## Input

- **Key repeat** is the client's job on Wayland. `KeyRepeat` decides when a held key produces
  another event, using the rate and delay sent by the compositor. It is given the time instead of
  reading the clock. The keymap decides which keys repeat, and losing the focus stops it. After a
  stall, missed repetitions are skipped.
- **Dead keys and Compose** are handled by libxkbcommon. The sequences of the locale take about 2 ms to load, so this
  happens at the first key that could begin one, unless the user has a file of their own. Keys that were used up
  reach neither the terminal nor the key repeat, and neither do their releases.
- **Input methods** use `text-input-unstable-v3`. Unfinished text belongs to the application, not to the screen: it
  is drawn over the row of the cursor and changes no cell. The compositor is told where the cursor is after
  every frame in which it moved.
- **Pasting** is asynchronous. `request_paste()` hands the write end of a pipe to the owner of the
  clipboard, and the event loop reads the other end in pieces. An owner that never delivers cannot
  block the window. More than 16 MiB are refused. The text is untrusted: control characters are
  removed before it reaches the program, also those that would end a bracketed paste.
- **The primary selection** is filled when the mouse selects text and pasted with the middle button, by the
  same code with another protocol object.
- **Dragged** text and files arrive through the same pipe as a paste. `term::append_uris()` turns a list of files into
  arguments for a shell.
- **Copying** works the other way: `copy_text()` offers a copy of the text, and the event loop
  writes it to whoever asks without waiting for them.
- **Scrolling** is reported in whole wheel steps, or in logical pixels by touch pads.

`TextArea` in `src/demo/` holds the text of the demonstration, the cursor, and the division into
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
and calls kernels only with rectangles that lie inside the framebuffer.

**Damage.** The terminal records for each row the number of the frame in which it changed last, and
each buffer remembers the frame it shows. Drawing into a buffer covers the rows that changed since
then, and the compositor is told about those that changed since the last commit.

**Text.** A character, a cluster of characters or a ligature becomes one image, which starts at the
left edge of its cells (`src/text/font.c3`):

1. Lines, blocks, Braille and Powerline separators are computed for the exact size of the cell,
   because glyphs of a font would leave gaps (`box.c3`).
2. Clusters that are emoji, by the rules of Unicode, are drawn with the color emoji font: bitmaps
   (CBDT) or layers of outlines (COLR version 0), reduced to the size of the cells.
3. HarfBuzz chooses and places the glyphs of everything else. If the font lacks a character, the
   whole cluster comes from one of up to 24 other fonts. Text that is wider than its cells is made
   smaller. Bold and italic come from the matching font files or are derived from the regular one.

Text is shaped cluster by cluster, so the grid always holds. Only with ligatures turned on, up to 16
operators of the same look are shaped together, and the result is used if it is as wide as their
cells.

Images are kept in a cache of at most 4096 entries and 16 MiB, whose key is the text and not its
place on the screen. When it is full, images that were used only once make room first. FreeType
delivers 8-bit coverage, which `Canvas.draw_mask()` blends with the color of the text in assembly,
because that is where most of the time to draw a frame goes. `Canvas.draw_image()` blends colored
images in C3.

**Images** are drawn row by row together with the text, between the backgrounds and the characters or above both. A row of cells
gets its part of the image scaled by a triangle filter, whose width grows when the image shrinks. These strips are kept in a
cache of 80 MiB, so scrolling only copies them.

## Assembly interface

All routines follow the System V AMD64 ABI, are leaf functions, use no stack and are position
independent. The headers of the `.asm` files list the registers they clobber.

```c
uint32_t bt_cpu_features(void);
void bt_fill_rect_sse2 (uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t color);
void bt_fill_rect_avx2 (uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t color);
void bt_blend_rect_sse2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t argb);
void bt_blend_rect_avx2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t argb);
void bt_blend_mask_sse2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t rgb,
                        const uint8_t *mask, size_t mask_stride);
void bt_blend_mask_avx2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t rgb,
                        const uint8_t *mask, size_t mask_stride);
```

| Topic | Contract of the kernels |
|---|---|
| Units | width in pixels, height in rows, stride in bytes |
| Alignment | `pixels` and `stride` are multiples of 4; nothing more is required |
| Ownership | the caller owns the memory; nothing is retained |
| Bounds | exactly `width` x `height` pixels are written and as many bytes of the mask read; row padding is not touched, not even with its old value |
| Empty | a zero width or height is a no-op that does not dereference `pixels` |
| Errors | none are reported; invalid arguments are the caller's bug, which `Canvas` prevents |
| CPU | SSE2 is part of x86-64; the AVX2 versions need AVX, AVX2 and saved YMM state |
| State | the AVX2 versions end with `vzeroupper` |

Fill stores the color unmodified. Blend composites a color that is not premultiplied over opaque
pixels, `round((source * alpha + destination * (255 - alpha)) / 255)` per channel, and sets the
unused byte to 0xFF. Blending through a mask does the same with an alpha for every pixel, one byte
each. The assembly result is identical to the C3 reference bit for bit.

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
- another control sequence is a case in `src/term/dispatch.c3`; `make test-tmux` generates random
  ones from a table in `tests/integration/compare_tmux.py`.
