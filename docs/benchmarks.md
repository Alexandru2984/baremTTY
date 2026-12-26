# Benchmarks

1. [Terminals compared](#terminals-compared): how fast baremTTY and others take in output
2. [Interpretation of output](#interpretation-of-output): the same without a window
3. [Rectangle kernels](#rectangle-kernels): assembly against C3

All were measured on 2026-12-26 on this machine:

| | |
|---|---|
| CPU | AMD Ryzen 9 9955HX (Zen 5, 16 cores), 48 KiB L1d and 1 MiB L2 per core, 2 x 32 MiB L3 |
| Memory | 30 GiB usable |
| System | Ubuntu 26.04, Linux 7.0.0-48, mains power, `amd-pstate-epp` driver, governor `powersave` |
| Transparent huge pages | `madvise`, so the buffers use 4 KiB pages |
| Compiler | c3c 0.8.7 (LLVM 23.1.6), `-O3`, baseline x86-64 |
| Assembler | NASM 3.01 |

A desktop session was running and the load average was between 0.5 and 1. The frequency was not
fixed.

## Terminals compared

MB/s (10^6 bytes per second), median of 5 repetitions with 10 MB each. The percentage is the
largest deviation of a repetition from the median.

| | plain | colored | unicode | screen | short_lines |
|---|--:|--:|--:|--:|--:|
| baremTTY 0.2.0 | 367.9 (12 %) | 350.6 (9 %) | 276.4 (11 %) | 436.1 (2 %) | 184.6 (1 %) |
| Ghostty 1.4.0 | 662.0 (56 %) | 119.7 (1 %) | 247.6 (32 %) | 147.9 (1 %) | 43.7 (3 %) |
| foot 1.25.0 | 239.5 (19 %) | 275.1 (4 %) | 105.9 (2 %) | 337.9 (4 %) | 31.1 (4 %) |
| Alacritty 0.16.1 | 131.1 (20 %) | 161.5 (5 %) | 134.5 (1 %) | 231.7 (2 %) | 159.0 (3 %) |
| kitty 0.45.0 | 102.3 (10 %) | 50.8 (2 %) | 101.3 (3 %) | 90.8 (2 %) | 7.9 (1 %) |
| Ptyxis 50.1, VTE 0.84.0 | 132.8 (27 %) | 93.1 (19 %) | 61.9 (10 %) | 121.1 (3 %) | 48.6 (3 %) |

| | Window | First answer (ms) | CPU time (s) | Memory (MiB) |
|---|---|--:|--:|--:|
| baremTTY | 210x65 | 16 | 0.9 | 42 |
| Ghostty | 212x70 | 227 | 4.1 | 165 |
| foot | 213x66 | 21 | 4.4 | 56 |
| Alacritty | 213x66 | 97 | 1.7 | 118 |
| kitty | 213x66 | 315 | 9.0 | 181 |
| Ptyxis | 209x63 | 314 | 3.1 | 146 |

- baremTTY is the fastest of the six with colored text, screen updates and short lines.
- **Ghostty is the fastest with plain text.** The comparison of these two was made five times. The
  medians of Ghostty were between 604 and 662 MB/s, those of baremTTY between 368 and 568 MB/s.
- With Unicode text the median of baremTTY was 9 to 18 % above that of Ghostty in all five runs,
  but single repetitions of Ghostty deviate by more than that.

### Method

`benchmarks/terminals/compare.py` starts each terminal in a headless sway of its own that
composites on the GPU, one terminal after the other, with a window of 1920x1200 pixels. Inside,
`measure.py` writes a file to the terminal, followed by a request for the cursor position. The time
ends when the answer arrives, that is when the terminal has interpreted everything before it.

| Data | Content |
|---|---|
| plain | lines of 1 to 20 words, numbers and paths |
| colored | words, each with a style and one of 256 colors |
| unicode | lines of 60 Latin, Cyrillic, Greek, Chinese, Japanese, Korean and box characters |
| screen | cursor movements, 24-bit colors and words, as from a full-screen program |
| short_lines | `y` and a line end |

The data come from a fixed random seed and are the same for all. The terminals run with their
default settings with two exceptions. The font is DejaVu Sans Mono with 15 pixels, only Ptyxis uses
the one it chooses itself. foot and kitty were set to the 10 000 lines of history that baremTTY has,
the others keep what is their default. Alacritty, foot, kitty and Ptyxis are the packages of Ubuntu.
Ghostty is a package from a PPA and reports the build mode `.fast`.

- "First answer" is the time from starting the terminal to its first answer, including the start of
  Python.
- CPU time is that of the terminal process for the whole run, without the compositor and the GPU.
- Memory is the proportional set size of the terminal and its helpers after the run.

```sh
benchmarks/terminals/compare.py --repetitions=5 --megabytes=10 \
    "build/release/baremtty -e" "foot" "alacritty -e"
```

### Limits

- Throughput is not latency. How long a key press takes to appear, and how smooth scrolling looks,
  was not measured.
- What was drawn in between is not checked. Terminals skip frames under load, and they should.
- No ordinary program writes hundreds of megabytes per second. Differences at this level matter for
  accidental floods of output, not for daily work.
- The windows have the same size in pixels, but title bars and cell sizes lead to slightly
  different numbers of rows and columns.
- One machine, and a compositor without a screen instead of that of a desktop.

## Interpretation of output

`make bench-parser` feeds the same kinds of data, 20 MB each, to the terminal core alone: no
pseudoterminal, no window, 210x65 cells, 10 000 lines of history, 64 KiB at a time. MB/s, median of
9 repetitions after one that is not counted. "Before" is commit `222c77b` measured by the same
program.

| | Before | 0.2.0 | |
|---|--:|--:|--:|
| plain | 665 | 1145 | 1.7x |
| colored | 292 | 518 | 1.8x |
| unicode | 175 | 373 | 2.1x |
| screen | 281 | 778 | 2.8x |
| short_lines | 39 | 230 | 5.9x |

What made the difference:

- A line knows how many of its cells are in use, so a line end no longer clears a whole row of
  cells that were blank or are about to be overwritten.
- Plain text is found eight bytes at a time.
- A control sequence that arrives complete is read in one loop instead of one state change per
  byte, and characters of several bytes are decoded in place.
- Widths of characters are looked up in a table filled from `wcwidth()`.

## Rectangle kernels

Speed of the assembly, measured with `taskset -c 6 make bench`.

### Summary

- **Blend:** the assembly is clearly faster. At framebuffer sizes SSE2 is 2.7 times and AVX2 5.4
  to 5.6 times as fast as the C3 reference, although LLVM vectorizes the reference too.
- **Fill:** the assembly brings next to nothing for large rectangles. LLVM vectorizes the C3 loop,
  all three versions reach about the same bandwidth, and the differences of -2 % to +8 % are
  partly within the variation between runs. For a rectangle the size of a character cell AVX2 is
  1.9 times as fast.

### Methodology

- The program is `benchmarks/kernels/main.c3`. It calls the kernels through the same `KernelSet` as
  the application, on one thread, pinned to one core by `taskset`.
- Sizes are whole framebuffers from 640x480 to 2560x1440 with rows padded to 64 bytes, and a
  10x20 rectangle, about one character cell, in a framebuffer 1920 pixels wide.
- A sample is the time of as many calls as fit into 250 µs, at least one, divided by their
  number. The implementations take turns, one sample each per round. 10 warm-up rounds are
  discarded and 101 are kept.
- The table shows the median, the median absolute deviation relative to it (MAD), and the 95th
  percentile. GB/s is 10^9 bytes of written pixels per second; blending also reads each of them.
- Memory is allocated and touched before the first measurement. No allocation or output happens
  between the two clock readings.
- The kernel is loaded through a volatile function pointer, so the compiler can neither inline
  nor remove a call.
- "C3, not vectorized" is the same C3 source in a second program built with the loop and SLP
  vectorizers switched off (`baremtty-bench-scalar` in `project.json5`). It stands in for a
  scalar assembly version, which does not exist.

### Results

#### Fill

| Size | Bytes | Implementation | Median (µs) | MAD | p95 (µs) | GB/s | vs C3 |
|---|--:|---|--:|--:|--:|--:|--:|
| cell 10x20 | 800 | C3, not vectorized | 0.044 | 0.16 % | 0.045 | 18.01 | 0.73x |
| cell 10x20 | 800 | C3 | 0.032 | 0.11 % | 0.032 | 25.15 | 1.00x |
| cell 10x20 | 800 | SSE2 asm | 0.029 | 0.06 % | 0.029 | 27.58 | 1.10x |
| cell 10x20 | 800 | AVX2 asm | 0.017 | 0.16 % | 0.017 | 47.78 | 1.88x |
| 640x480 | 1228800 | C3, not vectorized | 63.858 | 0.62 % | 65.566 | 19.24 | 0.26x |
| 640x480 | 1228800 | C3 | 16.308 | 0.26 % | 17.213 | 75.35 | 1.00x |
| 640x480 | 1228800 | SSE2 asm | 16.556 | 0.61 % | 16.968 | 74.22 | 0.99x |
| 640x480 | 1228800 | AVX2 asm | 15.112 | 0.70 % | 15.704 | 81.31 | 1.08x |
| 1280x720 | 3686400 | C3, not vectorized | 187.713 | 0.07 % | 193.043 | 19.64 | 0.30x |
| 1280x720 | 3686400 | C3 | 56.118 | 0.65 % | 58.388 | 65.69 | 1.00x |
| 1280x720 | 3686400 | SSE2 asm | 56.997 | 0.33 % | 59.023 | 64.68 | 0.98x |
| 1280x720 | 3686400 | AVX2 asm | 57.468 | 0.25 % | 59.302 | 64.15 | 0.98x |
| 1920x1080 | 8294400 | C3, not vectorized | 419.479 | 0.53 % | 423.547 | 19.77 | 0.30x |
| 1920x1080 | 8294400 | C3 | 124.154 | 3.15 % | 134.583 | 66.81 | 1.00x |
| 1920x1080 | 8294400 | SSE2 asm | 123.833 | 3.89 % | 135.785 | 66.98 | 1.00x |
| 1920x1080 | 8294400 | AVX2 asm | 117.451 | 2.82 % | 133.390 | 70.62 | 1.06x |
| 2560x1440 | 14745600 | C3, not vectorized | 743.118 | 0.20 % | 749.329 | 19.84 | 0.28x |
| 2560x1440 | 14745600 | C3 | 209.304 | 2.76 % | 225.184 | 70.45 | 1.00x |
| 2560x1440 | 14745600 | SSE2 asm | 209.334 | 2.11 % | 224.472 | 70.44 | 1.00x |
| 2560x1440 | 14745600 | AVX2 asm | 201.379 | 2.35 % | 220.846 | 73.22 | 1.04x |

#### Blend, alpha 0x80

| Size | Bytes | Implementation | Median (µs) | MAD | p95 (µs) | GB/s | vs C3 |
|---|--:|---|--:|--:|--:|--:|--:|
| cell 10x20 | 800 | C3, not vectorized | 0.702 | 0.06 % | 0.710 | 1.14 | 0.25x |
| cell 10x20 | 800 | C3 | 0.172 | 0.06 % | 0.176 | 4.66 | 1.00x |
| cell 10x20 | 800 | SSE2 asm | 0.059 | 0.08 % | 0.061 | 13.56 | 2.92x |
| cell 10x20 | 800 | AVX2 asm | 0.043 | 0.07 % | 0.045 | 18.68 | 4.00x |
| 640x480 | 1228800 | C3, not vectorized | 1068.139 | 0.24 % | 1072.517 | 1.15 | 0.21x |
| 640x480 | 1228800 | C3 | 225.254 | 0.39 % | 230.133 | 5.46 | 1.00x |
| 640x480 | 1228800 | SSE2 asm | 83.537 | 0.50 % | 85.871 | 14.71 | 2.70x |
| 640x480 | 1228800 | AVX2 asm | 40.322 | 0.74 % | 41.815 | 30.47 | 5.59x |
| 1280x720 | 3686400 | C3, not vectorized | 3204.406 | 0.06 % | 3211.058 | 1.15 | 0.21x |
| 1280x720 | 3686400 | C3 | 675.921 | 0.34 % | 680.190 | 5.45 | 1.00x |
| 1280x720 | 3686400 | SSE2 asm | 247.796 | 0.57 % | 252.284 | 14.88 | 2.73x |
| 1280x720 | 3686400 | AVX2 asm | 124.388 | 0.75 % | 127.990 | 29.64 | 5.43x |
| 1920x1080 | 8294400 | C3, not vectorized | 7199.900 | 0.07 % | 7223.214 | 1.15 | 0.21x |
| 1920x1080 | 8294400 | C3 | 1517.183 | 0.24 % | 1526.191 | 5.47 | 1.00x |
| 1920x1080 | 8294400 | SSE2 asm | 555.194 | 0.43 % | 562.518 | 14.94 | 2.73x |
| 1920x1080 | 8294400 | AVX2 asm | 276.270 | 0.62 % | 283.433 | 30.02 | 5.49x |
| 2560x1440 | 14745600 | C3, not vectorized | 12790.633 | 0.05 % | 12822.965 | 1.15 | 0.21x |
| 2560x1440 | 14745600 | C3 | 2694.607 | 0.23 % | 2725.505 | 5.47 | 1.00x |
| 2560x1440 | 14745600 | SSE2 asm | 983.850 | 0.36 % | 1000.551 | 14.99 | 2.74x |
| 2560x1440 | 14745600 | AVX2 asm | 490.683 | 0.44 % | 500.771 | 30.05 | 5.49x |

### Limitations

- One machine and one microarchitecture. Nothing here predicts the results on another CPU.
- The numbers cover the kernels alone, not text, presentation or latency.
- The reference is compiled for baseline x86-64 like the rest of the program. Compiled for AVX2 it
  would be faster; that comparison was not made.
- The placement of a loop relative to cache lines matters here: before the kernels were aligned,
  the SSE2 blend reached 15 GB/s in one program and 10 GB/s in the other with identical
  instructions. The kernels now start on 64-byte boundaries, so their speed no longer depends on
  the code linked before them. The C3 reference has no such guarantee.
- Repeated runs of the large fills differ by several percent.
