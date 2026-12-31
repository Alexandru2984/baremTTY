# Benchmarks

| Question | Section | Command |
|---|---|---|
| How fast is output taken in, compared with other terminals? | [Terminals compared](#terminals-compared) | `benchmarks/terminals/compare.py` |
| How fast is the interpretation alone? | [Interpretation of output](#interpretation-of-output) | `make bench-parser` |
| How long does a key take to appear? | [Input latency](#input-latency) | `make bench-latency` |
| Are frames shown in time? | [Frame pacing](#frame-pacing) | `make bench-pacing` |
| What does a window cost that does nothing? | [Idle windows](#idle-windows) | `make bench-idle` |
| How long does it take to draw a frame? | [Drawing](#drawing) | `make bench-render` |
| Does it need more and more? | [Long runs](#long-runs) | `make soak`, `make everyday`, `make workday` |
| Is the assembly worth it? | [Rectangle kernels](#rectangle-kernels) | `make bench` |

These are different things, and one number cannot stand for another: a terminal that takes in output quickly
may still react slowly to a key.

**What was not measured:** the way from the key on the keyboard to the light of the screen. Everything here
ends at the compositor. Unless it says otherwise, that compositor is sway *without a screen*, whose
"presentation" is a timer. So these results show what the terminal needs, and whether it keeps up with a
rate; they do not prove that a real screen with 165 or 240 Hz shows every frame. For that there is a
[mode for your own screen](#on-your-own-screen).

All were measured on 2026-12-26, the [hours of ordinary use](#hours-of-ordinary-use) a day later, on this machine:

| | |
|---|---|
| CPU | AMD Ryzen 9 9955HX (Zen 5, 16 cores), 48 KiB L1d and 1 MiB L2 per core, 2 x 32 MiB L3 |
| Memory | 30 GiB usable |
| System | Ubuntu 26.04, Linux 7.0.0-48, mains power, `amd-pstate-epp` driver, governor `powersave` |
| Transparent huge pages | `madvise`, so the buffers use 4 KiB pages |
| Compositor | sway 1.11, headless, compositing on the GPU |
| Compiler | c3c 0.8.7 (LLVM 23.1.6), `-O3`, baseline x86-64 |
| Assembler | NASM 3.01 |

A desktop session was running and the load average was between 0.5 and 1. The frequency was not fixed, and
sleeping cores need time to wake up. That shows most where little happens, as with single keys.

The raw results are in `benchmarks/results/0.3.0`, with every single value, and those of the long runs in `0.4.0`. They are those of commit `329b416`; later
ones changed nothing that is measured here.

## Terminals compared

MB/s (10^6 bytes per second). Median of 15 runs with 10 MB each, and the range of the middle half of them.

| | plain | colored | unicode | screen | short_lines |
|---|--:|--:|--:|--:|--:|
| baremTTY 0.3.0 | 501 (388–555) | 346 (327–347) | 288 (275–295) | 441 (428–443) | 190 (186–195) |
| baremTTY 0.2.0 | 543 (511–560) | 344 (330–355) | 274 (264–279) | 431 (420–441) | 189 (186–198) |
| Ghostty 1.4.0 | 634 (598–643) | 118 (117–118) | 237 (232–243) | 115 (113–117) | 44 (43–44) |
| foot 1.25.0 | 277 (259–281) | 275 (268–283) | 108 (106–110) | 345 (332–353) | 33 (33–34) |
| Alacritty 0.16.1 | 139 (126–141) | 166 (163–167) | 139 (135–140) | 233 (228–241) | 157 (155–163) |
| kitty 0.45.0 | 102 (102–103) | 52 (51–52) | 103 (103–103) | 96 (93–98) | 8 (8–8) |
| Ptyxis 50.1, VTE 0.84.0 | 166 (133–172) | 94 (93–96) | 61 (57–62) | 122 (120–126) | 47 (46–49) |

- **Ghostty is the fastest with plain text.**
- baremTTY has the highest medians in the other four. With Unicode text the distance to Ghostty is small.
- Compared with 0.2.0, plain text is 8 % slower by the median, with overlapping ranges; the others are within
  5 %. The release build checks array bounds now, and characters are combined into clusters.

| | First answer, median (p95) | CPU time | Memory at the start | after all output | Peak RSS | Threads |
|---|--:|--:|--:|--:|--:|--:|
| baremTTY 0.3.0 | 15 (17) ms | 0.67 s | 7 (18) MiB | 42 (55) MiB | 55 MiB | 1 |
| baremTTY 0.2.0 | 16 (17) ms | 0.69 s | 7 (18) MiB | 42 (54) MiB | 54 MiB | 1 |
| Ghostty | 231 (235) ms | 3.54 s | 107 (187) MiB | 167 (249) MiB | 269 MiB | 40 |
| foot | 18 (19) ms | 3.58 s | 11 (24) MiB | 55 (70) MiB | 70 MiB | 33 |
| Alacritty | 94 (119) ms | 1.41 s | 63 (122) MiB | 118 (178) MiB | 189 MiB | 4 |
| kitty | 322 (339) ms | 7.22 s | 83 (146) MiB | 156 (220) MiB | 227 MiB | 2 |
| Ptyxis | 336 (358) ms | 2.56 s | 111 (201) MiB | 141 (235) MiB | 255 MiB | 15 |

Memory is the proportional set size (PSS), with the resident set size (RSS) in parentheses. Ghostty, Alacritty,
kitty and Ptyxis draw on the GPU: they load its drivers, which explains much of their memory and start, and
part of their work is not in the CPU time. baremTTY and foot draw on the CPU.

### With the line ends of ordinary programs

In the table above the kernel passes the output on as it is, so that it shows the terminals. Full-screen
programs do the same. For the output of `ls`, `cat` or a compiler the kernel has to put a carriage return
before every line end, and it hands over each line by itself. That is slower than most terminals:

| `--cooked`, MB/s | plain | colored | unicode | screen | short_lines | CPU time |
|---|--:|--:|--:|--:|--:|--:|
| baremTTY 0.3.0 | 76 | **166** | **118** | **211** | 5.0 | **2.4 s** |
| baremTTY 0.2.0 | 75 | 143 | 108 | 197 | 5.1 | **2.4 s** |
| Ghostty | 76 | 56 | 97 | 73 | 5.1 | 4.9 s |
| foot | 76 | 140 | 54 | 169 | 5.9 | 4.9 s |
| Alacritty | **77** | 87 | 73 | 118 | **6.1** | 2.7 s |
| kitty | 71 | 28 | 59 | 50 | 5.0 | 6.1 s |
| Ptyxis | 41 | 41 | 17 | 59 | 4.8 | 4.2 s |

- With plain text and short lines all but Ptyxis are about the same: this is the speed of the kernel. So the
  501 MB/s from above **cannot be seen in ordinary use**. `seq 1000000` takes 0.5 to 0.6 s in baremTTY, Ghostty,
  foot and Alacritty.
- These are medians of 3 rounds with 2 runs and 4 MB each, from 2026-12-27. The processor saved energy then and ran at
  about half the speed, so only compare them with each other, not with the first table.

A script that writes full screens of `█` and `░` without a pause got rid of 4900 per second in baremTTY, 6000 in
Ghostty, 4400 in Alacritty and 2000 in foot. baremTTY 0.3.0 showed 119 of them per second at 165 Hz. Such a number
says how fast a terminal reads, not how many pictures there are. Later versions let the compositor interrupt the
reading: they show 165 per second and get rid of 4300.

### One thread or two

baremTTY reads and interprets on one thread. Whether a second one that only reads would pay was measured in December
2026 before writing it, on the computer above in power-saving mode. In a flood of raw output the time was divided like
this (180 MB each, 210x65 cells):

| | plain | colored | unicode | screen | short_lines |
|---|--:|--:|--:|--:|--:|
| Reading | 117 ms | 103 ms | 109 ms | 154 ms | 108 ms |
| Interpreting | 260 ms | 444 ms | 564 ms | 262 ms | 846 ms |
| Drawing | 23 ms | 29 ms | 57 ms | 37 ms | 21 ms |

A small C program then emptied a pseudoterminal with one or two threads and spent a fixed time on every KB (medians
of 7 runs, MB/s):

| Work per KB | raw, one thread | two | line ends of ordinary programs, one thread | two |
|---|--:|--:|--:|--:|
| 0.9 µs | 549 | 929 | 184 | 172 |
| 1.5 µs | 422 | 666 | 193 | 171 |
| 4.5 µs | 189 | 226 | 154 | 182 |

So raw floods would gain at most the time for reading, a tenth to a half. The output of ordinary programs is limited by
the kernel: there the ranges of both overlap. For that, locks between reading, the screen and the window are not
worth it. Gathering several reads of about 4 KB before interpreting them was 9 to 18 % slower than doing it at once.

### Method

`benchmarks/terminals/compare.py` starts each terminal in a sway of its own with a window of 1920x1200 pixels.
Inside, `measure.py` writes a file to the terminal, followed by a request for the cursor position. The time
ends when the answer arrives, that is when the terminal has interpreted everything before it. It does not
say when the last frame was drawn.

| Data | Content |
|---|---|
| plain | lines of 1 to 20 words, numbers and paths |
| colored | words, each with a style and one of 256 colors |
| unicode | lines of 60 Latin, Cyrillic, Greek, Chinese, Japanese, Korean and box characters |
| screen | cursor movements, 24-bit colors and words, as from a full-screen program |
| short_lines | `y` and a line end |

- **Order:** five rounds. In each, all terminals run once in random order, with three measured runs of each
  kind of data after one that is not counted. So a slower phase of the machine hits all of them.
- **Settings:** the defaults with two exceptions. The font is DejaVu Sans Mono with 15 pixels, only Ptyxis uses
  the one it chooses itself. foot and kitty were set to the 10 000 lines of history that baremTTY has, the
  others keep what is their default. No setting of baremTTY was changed.
- **Builds:** Alacritty, foot, kitty and Ptyxis are the packages of Ubuntu. Ghostty is a package from a PPA and
  reports the build mode `.fast`.
- **First answer:** from the creation of the process to the first answer of the terminal, median and 95th percentile
  of 20 starts. That includes the start of Python, about 10 ms, for all alike.
- **CPU time** is that of the terminal and its helpers for a whole round, without the compositor and the GPU.
- **Memory** is the median over the rounds, without the program inside the terminal. The history of 10 000
  lines is full afterwards.
- No run failed. 17 of 525 runs were outliers, more than 1.5 times the middle half away from it. They are
  included.

```sh
benchmarks/terminals/compare.py --rounds=5 --repetitions=3 --megabytes=10 --json=results.json \
    "build/release/baremtty -e" "foot" "alacritty -e"
benchmarks/terminals/compare.py --cooked --rounds=3 --repetitions=2 --megabytes=4 "build/release/baremtty -e" "foot"
benchmarks/terminals/compare.py --startups=20 "build/release/baremtty -e" "foot"
```

### Limits

- What was drawn in between is not checked. Terminals skip frames under load, and they should.
- No ordinary program writes hundreds of megabytes per second. Differences at this level matter for
  accidental floods of output, not for daily work.
- The terminals do not do the same: they differ in the size of the history, in the handling of clusters and in
  features such as images and ligatures.
- The windows have the same size in pixels, but title bars and cell sizes lead to slightly different numbers
  of rows and columns.
- One machine, and a compositor without a screen instead of that of a desktop.

**Images** were measured once, in a headless compositor of 1920x1200 pixels at 165 Hz, shown in 120x38 cells, by a script
that was not kept. The time goes from the first byte sent to the answer to a question behind the image.

| | |
|---|--:|
| PNG, 3840x2160, 7.4 MB as base64, 5 times | 72 to 79 ms |
| RGB, 1920x1080, 8.3 MB as base64, 5 times | 11 to 15 ms |
| a frame while the PNG scrolls, 341 frames: median; 95 %; longest | 1.8; 2.9; 12.5 ms |

The longest one contains the scaling of the whole image. After that its rows are only copied.

## Interpretation of output

`make bench-parser` feeds the same kinds of data, 20 MB each, to the terminal core alone: no
pseudoterminal, no window, 210x65 cells, 10 000 lines of history, 64 KiB at a time. The program prints the
median of 9 repetitions after one that is not counted; these are the medians of three such runs, taking turns
between the two versions, in MB/s.

| | 0.2.0 | 0.3.0 | |
|---|--:|--:|--:|
| plain | 1114 | 1105 | −1 % |
| colored | 494 | 487 | −1 % |
| unicode | 362 | 397 | +10 % |
| screen | 762 | 689 | −10 % |
| short_lines | 216 | 217 | 0 % |

Both were built with the same compiler and flags, except that 0.3.0 checks array bounds and contracts, which
0.2.0 did not do in its release build. These checks cost 5 to 10 % with data full of control sequences. They
stay, because a mistake in the parser should end the program and not corrupt its memory. In a whole
terminal the difference disappears behind the work of the kernel and the pseudoterminal, see the table above.

**Images** made a difference too, at first of 6 to 13 %: a function that was now used in two places was no longer
inlined, and every line cost another comparison. Afterwards, against the version before them, pinned to one core and
taking turns: 0 to 3 % more for plain text, −1 % for unicode and −1 to −2 % for short lines, where equal
programs differ by up to 1 %.

Unicode text is faster although characters are now combined into clusters: the properties of a character
come from one table without branches, and pairs of characters that can never join are recognized first.

## Input latency

`make bench-latency` types with a virtual keyboard and follows every key through the terminal. The log of the
frames (`--frame-log=FILE`) has the times:

| Stage | From | To |
|---|---|---|
| delivery | the test sends the key to the compositor | the terminal receives it |
| encode, write | | the bytes are in the pseudoterminal |
| program | | the terminal has read the answer. This is the time of the kernel and of the program, not of the terminal |
| interpret | | the screen contains the character |
| wait | | the compositor is ready for a frame, drawing starts |
| draw | | the pixels are in the buffer |
| commit | | the compositor has been told |
| present | | the time that the compositor reports for the frame (`wp_presentation`) |

"Terminal" is the sum of the stages that are its own: all but delivery, program and present. 1920x1200
pixels, 100 keys at each rate, echoed by the line discipline of the kernel; the last two rows have 150.
Milliseconds.

| | Terminal, median | p95 | p99 | max | Sent to presented, median | p95 | p99 | max |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| 60 Hz | 0.03 | 0.14 | 0.23 | 0.29 | 0.31 | 0.91 | 1.11 | 1.21 |
| 120 Hz | 0.03 | 0.09 | 0.14 | 0.15 | 0.28 | 0.48 | 0.55 | 1.51 |
| 144 Hz | 0.08 | 0.18 | 0.21 | 0.26 | 0.86 | 1.16 | 1.92 | 2.59 |
| 165 Hz | 0.08 | 0.16 | 0.20 | 0.26 | 0.90 | 3.49 | 5.38 | 6.31 |
| 240 Hz | 0.03 | 0.07 | 0.08 | 0.13 | 0.41 | 1.09 | 5.41 | 6.12 |
| 165 Hz, echoed by `cat` | 0.06 | 0.17 | 0.19 | 0.27 | 0.74 | 1.17 | 1.27 | 1.71 |
| 165 Hz, while a program writes a line per ms | 2.42 | 5.69 | 6.01 | 6.02 | 9.03 | 11.91 | 12.02 | 12.32 |

The stages at 165 Hz, echoed by the kernel:

| | delivery | encode, write | program | interpret | wait | draw | commit | present |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| median | 0.298 | 0.020 | 0.056 | 0.009 | 0.001 | 0.027 | 0.025 | 0.414 |
| p95 | 0.339 | 0.022 | 0.099 | 0.014 | 0.002 | 0.101 | 0.037 | 2.987 |
| max | 0.417 | 0.026 | 0.190 | 0.033 | 0.006 | 0.200 | 0.046 | 5.868 |

- Alone the terminal needs less than 0.1 ms for a key by the median, whatever the rate, and never needed more
  than 0.3 ms. The medians differ mostly because a processor core that slept for a while is slow at first.
- "Sent to presented" is so short because sway shows a frame at once after a pause. A real screen adds up to
  one refresh.
- **Under load** a frame is usually on its way already. The next one has to wait for the compositor, and is
  shown one refresh later: 1.5 refreshes on average. This waiting is what "terminal" contains there; the work
  itself remains at 0.2 ms.
- Under load some keys take up to 5 ms before the terminal receives them. That is sway, which composites the
  busy window on the GPU in the meantime: with `--software` no key took longer than 0.3 ms.
- **Next to a busy pane** (`--echo=pane`, 0.6.0-dev) a key takes as long as in a terminal that is busy itself. A program that writes
  without a pause in the other pane changes every frame, but its output is read in turns of 1 ms, and keys come first. At
  165 Hz with 250 keys, medians and 95th percentiles in ms, all measured one after the other:

  | | Terminal | p95 | Sent to presented | p95 |
  |---|--:|--:|--:|--:|
  | nothing else runs | 0.09 | 0.18 | 1.03 | 3.70 |
  | a line per ms in the same terminal | 2.79 | 6.37 | 9.73 | 13.39 |
  | output without a pause in another pane | 3.01 | 6.03 | 9.76 | 12.36 |

0.2.0 has no log of its frames, so there is nothing to compare with.

## Frame pacing

`make bench-pacing` runs a program for a few seconds that changes the screen all the time, and looks at every
frame. A frame is *missed* if the time between two presentations is more than 1.5 refreshes although there was
something to draw. The budget is the time between two refreshes.

**The timer of a sway without a screen only knows whole milliseconds.** It ticks every 16 ms for 60 Hz, 8 ms for
120 Hz, 6 ms for both 144 and 165 Hz, and 4 ms for 240 Hz. The tables name the rate that was asked for and the
period that resulted; judged is by the period.

| Workload | What happens |
|---|---|
| scroll | lines, faster than they can be shown |
| fullscreen | every cell changes its character and color |
| cursor | the cursor jumps |
| partial | a few rows change |
| colored, unicode | scrolling text with many colors, or many scripts |
| typing | keys are typed while a program writes |
| resize | the window changes its size every 4 ms |

**Every rate**, 1920x1200 pixels, 2.5 s each. In each cell: median and maximum of the time to draw a frame in ms, then how many refreshes were missed.

| | 60 Hz (16 ms) | 120 Hz (8 ms) | 144 Hz (6 ms) | 165 Hz (6 ms) | 240 Hz (4 ms) |
|---|--:|--:|--:|--:|--:|
| scroll | 0.23, 0.6; 0 of 155 | 0.21, 1.2; 0 of 311 | 0.21, 1.0; 0 of 414 | 0.21, 1.1; 0 of 415 | 0.21, 1.1; 0 of 621 |
| fullscreen | 0.54, 1.6; 0 of 155 | 0.52, 1.2; 0 of 311 | 0.52, 1.7; 0 of 414 | 0.52, 1.4; 0 of 415 | 0.43, 2.2; 0 of 621 |
| cursor | 0.01, 0.0; 0 of 155 | 0.01, 0.0; 0 of 311 | 0.01, 0.0; 0 of 415 | 0.01, 0.0; 0 of 414 | 0.01, 0.0; 0 of 621 |
| partial | 0.01, 0.1; 0 of 155 | 0.01, 0.0; 0 of 310 | 0.01, 0.0; 0 of 414 | 0.01, 0.1; 0 of 415 | 0.01, 0.1; 0 of 621 |
| colored | 0.31, 0.8; 0 of 156 | 0.27, 0.8; 0 of 311 | 0.27, 0.8; 0 of 415 | 0.26, 0.8; 0 of 414 | 0.26, 0.9; 0 of 622 |
| unicode | 0.54, 1.2; 0 of 155 | 0.52, 1.6; 0 of 310 | 0.52, 1.4; 0 of 414 | 0.52, 1.6; 0 of 414 | 0.46, 2.0; 0 of 622 |
| resize | 0.59, 3.3; 617 of 712 discarded | 0.44, 3.1; 619 of 848 discarded | 0.50, 3.3; 613 of 852 discarded | 0.50, 3.2; 612 of 885 discarded | 0.45, 3.1; 614 of 980 discarded |
| typing | 0.24, 1.3; 0 of 155 | 0.22, 0.6; 0 of 311 | 0.21, 1.0; 0 of 415 | 0.21, 1.2; 0 of 415 | 0.21, 0.6; 0 of 622 |

**At 165 Hz in detail:**

|  | Draw, median | p95 | max | Over budget | Refreshes missed | CPU | RSS |
|---|--:|--:|--:|--:|--:|--:|--:|
| scroll | 0.21 | 0.60 | 1.14 | 0 | 0 of 415 | 5 % | 26 MiB |
| fullscreen | 0.52 | 0.70 | 1.38 | 0 | 0 of 415 | 12 % | 19 MiB |
| cursor | 0.01 | 0.01 | 0.03 | 0 | 0 of 414 | 1 % | 18 MiB |
| partial | 0.01 | 0.03 | 0.10 | 0 | 0 of 415 | 1 % | 19 MiB |
| colored | 0.26 | 0.39 | 0.77 | 0 | 0 of 414 | 6 % | 26 MiB |
| unicode | 0.52 | 1.03 | 1.58 | 0 | 0 of 414 | 10 % | 31 MiB |
| resize | 0.50 | 1.52 | 3.19 | 0 | 612 of 885 discarded | 26 % | 24 MiB |
| typing | 0.21 | 0.47 | 1.19 | 0 | 0 of 415 | 5 % | 27 MiB |

- Apart from `resize`, no frame of any rate and size took longer than its budget, and no refresh was missed (27985 frames).
- `resize` asks for a new size up to 250 times per second. The compositor discards the frames whose size is
  outdated when they arrive, in large windows nearly all of them, until the size stays the same. With
  3840x2160 pixels 10 frames were over the budget too, because every size needs a new picture of
  everything and often new memory.

**Other sizes** at 165 Hz, in the same form:

| | 1280x720 | 1920x1080 | 2560x1440 | 2560x1600 | 3840x2160 |
|---|--:|--:|--:|--:|--:|
| scroll | 0.11, 0.5; 0 of 415 | 0.19, 0.9; 0 of 415 | 0.32, 1.6; 0 of 415 | 0.36, 1.5; 0 of 414 | 0.83, 1.6; 0 of 414 |
| fullscreen | 0.21, 0.7; 0 of 414 | 0.47, 1.2; 0 of 414 | 0.71, 2.7; 0 of 414 | 0.80, 2.6; 0 of 414 | 1.87, 3.9; 0 of 412 |
| cursor | 0.00, 0.0; 0 of 415 | 0.01, 0.0; 0 of 414 | 0.01, 0.0; 0 of 415 | 0.01, 0.0; 0 of 414 | 0.01, 0.0; 0 of 414 |
| partial | 0.01, 0.1; 0 of 414 | 0.01, 0.1; 0 of 414 | 0.02, 0.1; 0 of 415 | 0.02, 0.1; 0 of 415 | 0.02, 0.1; 0 of 414 |
| colored | 0.13, 0.4; 0 of 414 | 0.24, 0.8; 0 of 415 | 0.42, 1.1; 0 of 415 | 0.50, 1.3; 0 of 414 | 1.23, 2.4; 0 of 415 |
| unicode | 0.29, 0.9; 0 of 414 | 0.47, 1.4; 0 of 415 | 0.69, 2.0; 0 of 414 | 0.75, 1.8; 0 of 414 | 1.27, 2.5; 0 of 415 |
| resize | 0.31, 1.6; 624 of 963 discarded | 0.49, 2.9; 618 of 899 discarded | 1.18, 4.5; 579 of 593 discarded | 0.90, 4.5; 592 of 593 discarded | 1.54, 7.1; 448 of 449 discarded |
| typing | 0.10, 0.6; 0 of 415 | 0.19, 1.2; 0 of 414 | 0.31, 1.7; 0 of 414 | 0.34, 2.0; 0 of 413 | 0.83, 2.7; 0 of 415 |

**Compared with 0.2.0.** Its frames can only be counted and the time to draw them is known. Two runs each, taking
turns, at 165 Hz with 1920x1200 pixels, 2 s per workload; median and 95th percentile in ms:

| | 0.2.0 | CPU | 0.3.0 | CPU |
|---|--:|--:|--:|--:|
| scroll | 0.52 (0.90), 0.51 (0.79) | 11, 10 % | 0.21 (0.30), 0.21 (0.28) | 5, 5 % |
| fullscreen | 1.53 (2.06), 1.53 (1.97) | 28, 28 % | 0.52 (0.81), 0.52 (0.80) | 12, 12 % |
| cursor | 0.00 (0.01), 0.01 (0.01) | 1, 1 % | 0.01 (0.01), 0.01 (0.01) | 1, 1 % |
| partial | 0.02 (0.04), 0.02 (0.04) | 1, 1 % | 0.01 (0.03), 0.01 (0.03) | 1, 1 % |
| colored | 0.69 (1.27), 0.68 (1.12) | 14, 13 % | 0.26 (0.58), 0.27 (0.42) | 6, 6 % |
| unicode | 0.98 (1.63), 0.91 (1.41) | 19, 17 % | 0.52 (0.99), 0.52 (0.68) | 11, 10 % |
| resize | 0.83 (1.92), 0.46 (1.49) | 30, 28 % | 0.40 (1.32), 0.64 (1.81) | 24, 27 % |
| typing | 0.52 (0.82), 0.52 (1.46) | 10, 14 % | 0.21 (0.88), 0.21 (0.64) | 7, 6 % |

### On your own screen

```sh
make release
make bench-pacing FRAMES=--live
make bench-latency FRAMES=--live      # type into the window, then close it
```

opens windows of baremTTY in the running session and reports the times of its compositor. The results depend on
the screen and on what else is running. Nobody has done this for 0.3.0 yet.

## Idle windows

`make bench-idle FRAMES="--seconds=60"`, at 165 Hz. CPU time and wake-ups come from the kernel, for the terminal and
the shell in it.

| | CPU time | Wake-ups | RSS | PSS | Threads | Open files |
|---|--:|--:|--:|--:|--:|--:|
| with the focus | 0.0 ms | 0 | 18.8 MiB | 6.8 MiB | 1 | 6 |
| with the focus and a blinking cursor | 2.6 ms | 28 | 18.8 MiB | 6.7 MiB | 1 | 6 |
| without the focus | 0.0 ms | 0 | 18.8 MiB | 6.8 MiB | 1 | 6 |
| on a hidden workspace | 0.0 ms | 0 | 18.7 MiB | 6.8 MiB | 1 | 6 |

A window that does not change does nothing at all: it waits without a timeout. A cursor blinks for ten seconds
after the last key or output and then stands still, so all of its wake-ups are in the beginning.

## Long runs

`make soak MINUTES=10` repeats a round of 5 s: 10 MB of colored lines, more different characters, clusters and
links than the caches keep, endless strings, 2000 changes of the screen, a million random pieces of control sequences,
38 changes of the font size, a paste of 1 MB, 60 changes of the window size and ten more windows. After
each round it takes a picture of the same screen.

| 126 rounds in 10 minutes | After round 2 | After round 126 |
|---|--:|--:|
| Memory without the frames | 60.8 MiB | 60.4 MiB |
| Private memory, with two or three frames of 8.8 MiB | 78.9 MiB | 79.1 MiB |
| Open files, threads | 6, 1 | 6, 1 |

All pictures were the same, all 1260 windows ended with status 0, and afterwards the terminal used no CPU time.
The most resident memory was 160 MiB, with the largest font and a full history. The first run of this test
failed. It showed that the scroll bar could be in the wrong place after a change of the width, and that clusters
were cut although there was room for them again; both are corrected.

### Hours of ordinary use

`make everyday MINUTES=360` uses one window like a person: a virtual keyboard and pointer do 34 or 35 things in random
order, with pauses, and every result is checked. Among them are commands with mistakes, pipelines, Vim, Neovim, less, htop, tmux,
Git, SSH, other shells, a million lines at once, random bytes, copying, pasting, searching, dragging files, changes of the size and
the scale, a screen that disappears, and a terminal that is stopped for a while. Two windows ran side by side with 0.4.0,
in a window of 1280x800 pixels:

| | History cleared at times | History never cleared |
|---|--:|--:|
| Duration | 6 h | 5 h 37 min |
| Rounds, things done | 161, 5635 | 147, 5292 |
| Failures | 0 | 0 |
| Memory without the frames, median of the first and the last quarter | 40.1, 40.5 MiB | 41.9, 42.6 MiB |
| Most resident memory | 119 MiB | 117 MiB |
| Open files, threads, in every round | 7, 1 | 7, 1 |
| From Enter to the next prompt, first and last quarter | 2.2, 1.7 ms | 2.2, 1.7 ms |
| CPU time of the terminal | 383 s | 399 s |

The memory after a round was between 30 and 64 MiB, depending on what the history held. A slope over that much noise says
little: 0.1 ± 0.7 and 0.8 ± 0.5 MiB per hour over the whole time, and nothing measurable in the second half. So similar
output was repeated without pauses for 70 s in four more windows, by a script that was not kept, and measured after the same
lines each time. In 1900 repetitions the memory
stayed the same to 0.1 MiB in three of them after the first eighth, and fell in the fourth. Nothing is lost, then.

What this does not show: other compositors, real hardware such as a laptop that sleeps, and days instead of hours. The time
to the next prompt includes the shell, and why it became shorter is unknown.

### Hours of work in several tabs

`make workday MINUTES=240` opens three windows with eleven tabs that stay open and are never cleared, one window with a history
of 100 000 lines. The same virtual hands go from tab to tab and do 42 things in random order, while up to five jobs go on in other tabs: an
imitated agent, a build, a log, top, tmux. With 0.5.0-dev (`da4da7a`), on 2026-12-28, in windows of 1280x800 pixels:

| | work | servers | archive |
|---|--:|--:|--:|
| Tabs, lines of history for each | 5, 10 000 | 3, 10 000 | 3, 100 000 |
| Memory without the frames, median of the first and the last quarter | 115, 122 MiB | 86, 95 MiB | 802, 809 MiB |
| The most after a round, and at any time with the frames | 138, 232 MiB | 113, 195 MiB | 888, 1565 MiB |
| Open files, threads, in every round | 15, 1 | 11, 1 | 11, 1 |
| From Enter to the next prompt, first and last quarter | 2.8, 3.1 ms | 2.8, 3.0 ms | 2.7, 3.1 ms |
| Output that was read | 10.0 GiB | 10.5 GiB | 7.9 GiB |
| CPU time of the terminal in 4 h 2 min | 289 s | 262 s | 224 s |

- **Done:** 4305 things in 57 rounds, 591 jobs, 2866 changes of the tab. In 1013 of these nothing had changed the size of the window or the
  text of the tab, and it looked the same to the pixel. The first of 57 notes was still found in the end, and the oldest lines of that tab, with
  pictures, looked the same in every round.
- **Failures:** 2, both the same and not of the terminal. `tail -f` ended with "OS file watch limit reached", because an editor outside of
  the test had taken 64 972 of the 65 536 file watches of the account. The test then reset the screen
  of that tab, and now follows its log without file watches.
- **An interrupted run before it** lasted 24 minutes, with 5 rounds and no failures, until the script of another project ended every compositor
  on the machine.
- **Memory:** in the end every tab was cleared. That keeps the lines for new text, at most 107, 64 and 637 MiB, but 107, 113 and 815 MiB
  were left. The rest is free memory that the allocator had not returned: after two rounds of the same test it said that 71 and 650 MiB
  were in use for servers and archive, with up to 121 MiB free, and `malloc_trim` returned them.
- **Nothing is lost:** 40 of the 42 things were repeated 8 times in a full tab, and the memory in use was read from the allocator each time, after
  clearing. 36 of them left at most 0.02 MiB in the last four repetitions. The others fill caches and stop: many characters at 6 MiB after 20
  repetitions, colors at 1.3 MiB, random bytes add nothing once the characters are there, and changes of the size end at 0.45 MiB after 40.
  The scripts for this were not kept.

**Changing the font size with a long history was expensive.** A line took the full width in memory, and twelve steps of
Ctrl+Minus make 314 columns out of 139. One tab of 100 000 lines then needed 480 MiB instead of 212, for a moment both, which is probably
where the 1565 MiB come from. After going back, 494 MiB were free but not returned to the system. The next section is about what
was changed after this run.

### The memory of the history

Since then the history only keeps the cells up to the last character of a line. Private memory of a window of 139 columns
with three tabs, each with 100 000 lines of `seq`, before (`f91ffe9`) and after the change:

| | before | after |
|---|--:|--:|
| Full history | 649.6 MiB | 31.6 MiB |
| After twelve steps of Ctrl+Minus, 314 columns | 1276 MiB | 36.5 MiB |
| After going back | 1143.7 MiB | 36.5 MiB |
| The most at any time | 1369 MiB | 52.4 MiB |

These are the shortest lines, so the best case. Lines as long as the window is wide need as much as before, plus 24 bytes each as before.

Time to divide 100 000 lines again, in milliseconds, without drawing, median of 5 runs on one core:

| | 6 characters | 60 characters | 130 characters |
|---|--:|--:|--:|
| 140 to 139 columns | 40.0 → 2.8 | 64.0 → 17.2 | 65.9 → 36.2 |
| 139 to 314 columns | 38.5 → 2.8 | 64.6 → 17.9 | 76.7 → 36.4 |
| 40 to 20 rows | 20.8 → 0.5 | 21.3 → 0.7 | 1.8 → 0.2 |

Output, `compare.py --rounds=6` with the method [above](#method), median and range in MB/s:

| | plain text | colored | Unicode | screen updates | short lines | memory after it |
|---|--:|--:|--:|--:|--:|--:|
| before | 467 (420-573) | 361 (349-373) | 320 (317-325) | 443 (437-452) | 195 (190-200) | 55 MiB |
| after | 666 (470-681) | 375 (352-378) | 310 (306-312) | 439 (428-446) | 185 (184-189) | 35 MiB |

Lines are copied now when they leave the screen. That costs 5 % with lines of a single letter and 3 % with Unicode. Plain text became
faster, but its values are spread so widely that the size of the gain is uncertain.

`workday` ran twice for 8 minutes with the new program and other seeds: 0 failures. After two rounds the window with three tabs of up to 100 000 lines
had 38 and 92 MiB in use, where the old program had 650 after two rounds. At most it had 118 and 150 MiB with the frames.

### Four hours with the new history

`make workday MINUTES=240` again, on 2026-12-29, with the program that became 0.5.0 (`c84f12a`) and another seed. In brackets the run
[before the change](#hours-of-work-in-several-tabs):

| | work | servers | archive |
|---|--:|--:|--:|
| Tabs, lines of history for each | 5, 10 000 | 3, 10 000 | 3, 100 000 |
| Memory without the frames, median of the first quarter | 25 MiB (115) | 16 MiB (86) | 72 MiB (802) |
| The same in the last quarter | 36 MiB (122) | 27 MiB (95) | 63 MiB (809) |
| The most after a round | 45 MiB (138) | 38 MiB (113) | 159 MiB (888) |
| The most at any time, with the frames | 98 MiB (232) | 88 MiB (195) | 240 MiB (1565) |
| After clearing every tab | 19 MiB (107) | 15 MiB (113) | 19 MiB (815) |
| Open files, threads, in every round | 15, 1 | 11, 1 | 11, 1 |
| From Enter to the next prompt, first and last quarter | 2.1, 3.2 ms | 2.2, 3.1 ms | 2.1, 3.0 ms |
| Output that was read | 19.6 GiB | 17.6 GiB | 9.4 GiB |
| CPU time of the terminal in 4 h 3 min | 253 s | 218 s | 147 s |

- **Done:** 4367 things in 57 rounds, 600 jobs, 2942 changes of the tab, of which 1061 could be compared to the pixel. No failures and no
  crash reports.
- **Answers became slower** in round 38, from about 2.2 to 3.1 ms, in all three windows at once. That is the machine and not the age of the
  windows: after 17 minutes of the same work in another session, tabs in the three used windows, a new tab in one of them and a new window
  were measured by turns, 9 times each. The medians were 2.99, 2.98, 3.05, 2.99 and 2.93 ms. In windows that had hardly been used the same
  measurement gave anything from 1.3 to 3.5 ms, rising and falling in all of them together. The power profile changed to `power-saver`
  in round 38 too, but new windows also answered in 2 ms with it, so it does not explain the difference alone. The time includes the shell, which
  starts a program for every prompt.
- **Memory:** two windows had 11 MiB more in the last quarter than in the first. To see whether something is lost, 40 of the 42 things
  were repeated 8 times in a full tab, as [before](#hours-of-work-in-several-tabs). 37 of them left at most 0.02 MiB in the last four
  repetitions, and the others fill caches with a limit: random bytes, many characters, colors. Then the same seed ran for 10 and for 48
  minutes, and the allocator was asked after every tab had been cleared:

  | In use after clearing | work | servers | archive |
  |---|--:|--:|--:|
  | 176 things in 10 minutes | 4.2 MiB | 6.3 MiB | 10.5 MiB |
  | 808 things in 48 minutes | 7.6 MiB | 7.2 MiB | 12.8 MiB |

  Growth at that rate would have left more than the 19 MiB of `work` after four hours, and those still contain free memory, which is only
  returned from 16 MiB on. The scripts for this are not in the repository.
- The seeds differ, and with them the output, so the CPU times cannot be compared directly.

### Four hours with panes

`make workday MINUTES=240` with the program that became 0.6.0 (`a885460`), on 2026-12-29. New among the 43 things is dividing a tab into two to
four panes: something quiet or busy runs next to the shell, which goes on working while lines are moved, panes are shown alone and
closed again.

| | work | servers | archive |
|---|--:|--:|--:|
| Tabs, lines of history for each | 5, 10 000 | 3, 10 000 | 3, 100 000 |
| Memory without the frames, median of the first and the last quarter | 26, 29 MiB | 24, 22 MiB | 54, 65 MiB |
| The most after a round, and at any time with the frames | 41, 99 MiB | 34, 86 MiB | 206, 315 MiB |
| After clearing every tab | 15 MiB | 21 MiB | 16 MiB |
| Open files, threads, in every round | 15, 1 | 11, 1 | 11, 1 |
| From Enter to the next prompt, first and last quarter | 2.9, 3.0 ms | 2.8, 3.0 ms | 2.9, 3.1 ms |
| Output that was read | 11.5 GiB | 7.7 GiB | 8.9 GiB |
| CPU time of the terminal in 4 h 2 min | 296 s | 200 s | 231 s |

- **Done:** 4201 things in 53 rounds, 602 jobs, 2819 changes of the tab, of which 1008 could be compared to the pixel. No failures, and
  the terminals wrote no messages.
- **A run before it was stopped** after 46 minutes, because it had found a mistake of the terminal. Between two commands of a loop the shell
  has the terminal to itself, for 0.6 to 5.7 % of the time in the loops that were measured. Ctrl+Shift+W in such a moment closed the pane without
  a question. 0.5.0 does the same with tabs. The test failed with 4 of 4 seeds before the change and with none after it, and
  now insists on the question.
- **The 206 MiB** of `archive`, reached in rounds 13 and 53 with 45 to 165 MiB between them, are text. One of the floods writes 6 MB as
  base64, which fills a history of 100 000 lines with 76 characters each: 118 MiB, as [documented](configuration.md). Three such tabs
  took 362 MiB in a separate measurement, and after clearing them 8.4 MiB were in use, as before.
- **A mistake of the test:** the flood of long lines never happened, in this run and all before it, because `seq` rejected the
  command, and the test did not look at its status. Now it does. After that `workday` ran for 9 and 12 minutes with other seeds, with 0 failures.
  A separate script filled the history with 20 000 of those lines, 20 times, and changed the size of the window, the font, the scale and the panes: all
  200 pictures of the first and the last lines were the same afterwards. It is not in the repository.

### Twenty-four hours of harder work

`make workday MINUTES=1440 HARD=1` with 0.6.0 as of `e745a3d`, from 2026-12-29 to 2026-12-30: 29 tabs in five windows, up to twelve jobs at once,
Git and file managers, up to twelve more tabs for a moment, and one window in which twelve panes show agents, logs, builds and `htop`
all the time. After every 20 rounds nobody touches anything for ten minutes. **It ended with 17 failures of 20 952 things.** One mistake of the terminal
caused 13 of them, and one was only understood later.

| | work | servers | archive | projects | standing |
|---|--:|--:|--:|--:|--:|
| Tabs, lines of history for each | 8, 30 000 | 6, 10 000 | 5, 100 000 | 6, 10 000 | 4 with 4 panes, 20 000 |
| Memory without the frames, median of the first and the last 4 h | 75, 117 MiB | 39, 50 MiB | 139, 171 MiB | 34, 45 MiB | 115, 134 MiB |
| The most after a round, and at any time with the frames | 188, 273 MiB | 68, 114 MiB | 431, 477 MiB | 65, 117 MiB | 156, 173 MiB |
| After clearing every tab: this run | 24 MiB | 25 MiB | 27 MiB | 26 MiB | 6 MiB |
| … a run of 11 h, and one of 4 h | 34, 15 MiB | 13, 18 MiB | 26, 20 MiB | 27, 24 MiB | 14, 16 MiB |
| Open files, threads, in every round | 21, 1 | 17, 1 | 15, 1 | 17, 1 | 37, 1 |
| From Enter to the next prompt, first and last 4 h | 2.2, 1.2 ms | 2.2, 1.2 ms | 2.1, 1.1 ms | 2.2, 1.2 ms | |
| Output that was read | 92 GiB | 64 GiB | 63 GiB | 72 GiB | 25 GiB |
| CPU time of the terminal in 24 h 4 min | 1566 s | 1072 s | 1031 s | 1140 s | 1776 s |

- **Done:** 218 rounds, 3407 jobs, 14 787 changes of the tab, of which 3033 could be compared to the pixel. No terminal ended or wrote a message.
- **A mistake of the terminal, after 20 hours:** of quick steps with Alt+Shift and an arrow key only those counted that a frame had been drawn for. The test
  moves the lines between panes and takes every step back, so they wandered, until a pane was too narrow to be divided. That is corrected
  in `98584fc`. After 300 such visits the panes had 58 and 92 instead of 68 columns before, and exactly 68 now.
- **One key had no effect.** After 12.6 hours a `q` did not end `top`, which went on in the right tab. It did not happen again in 20 424 keys that were
  typed right after a change of the tab, nor with about 3800 more `top`. Since then the test keeps what `top` reads, and a second case
  [in the tests of 0.7.0](#four-hours-with-servers) most likely explains this one too: a mistake of the terminal, corrected there.
- **Three mistakes of the test**, corrected in `d6fb1ed` and `7396370`: twice it did not notice a new tab because another one ended at the same moment, and
  once it did not wait until one of three imitated agents had rested.
- **Two more runs had no failures:** 11 hours with the same program (9729 things), and 4 hours with the corrected one (3702 things).
- **Memory** grows with the text in the histories, and most of it is free again after clearing. All windows together kept 94 MiB after 4 hours, 114 after
  11, and 108 after 24, with up to 13 MiB more in swap. Most of that should be free memory that the allocator keeps: in a separate
  measurement with the corrected program, in which it was asked, 1.7 to 2.9 MiB of a window were in use after clearing. After eight rounds of opening panes, working next to them and closing them, or of
  many short tabs, that was at most 0.02 MiB more than after the first one. The script for it is not in the repository.

### Four hours with servers

`make workday MINUTES=240 HARD=1` on 2026-12-31, twice: with the program that was meant to be 0.7.0, and after a correction. New among the 47
things is a server from [the list](servers.md). Each connection has an `sshd` of its own on the same machine, so this says nothing about networks.
It is opened in a tab or a pane, breaks up to two times and comes back with Enter, is needed a second time, and is closed. After everything
that is done the terminal is asked whether a mode was left switched on; this check is new in the second run, to which the table belongs.

| | work | servers | archive | projects | standing |
|---|--:|--:|--:|--:|--:|
| Tabs, lines of history for each | 8, 30 000 | 6, 10 000 | 5, 100 000 | 6, 10 000 | 4 with 4 panes, 20 000 |
| Memory without the frames, median of the first and the last quarter | 76, 87 MiB | 33, 35 MiB | 157, 143 MiB | 25, 39 MiB | 95, 117 MiB |
| The most after a round, and at any time with the frames | 137, 210 MiB | 53, 99 MiB | 238, 408 MiB | 53, 99 MiB | 146, 163 MiB |
| After clearing every tab: this run, and the first one | 29, 23 MiB | 13, 10 MiB | 21, 18 MiB | 24, 22 MiB | 13, 4 MiB |
| Open files, threads, in every round | 21, 1 | 17, 1 | 15, 1 | 17, 1 | 37, 1 |
| From Enter to the next prompt, first and last quarter | 2.3, 2.5 ms | 2.7, 2.3 ms | 2.6, 2.6 ms | 2.7, 2.5 ms | |
| Output that was read | 13.6 GiB | 7.9 GiB | 8.2 GiB | 9.7 GiB | 3.6 GiB |
| CPU time of the terminal in 4 h 5 min | 314 s | 187 s | 186 s | 238 s | 318 s |

- **Done:** 3669 things in 35 rounds, 105 of them with servers, 624 jobs, 2586 changes of the tab, of which 523 could be compared to the pixel. No
  failures, and the terminals wrote no messages.
- **The first run had one failure of 3642,** after 1.8 hours: a `q` did not end `top`. This time there was a record of what `top` had read: the key had
  arrived, but together with two reports about the focus (`ESC [ O`, `ESC [ I`), and `top` ignores what it does not know as a whole. It had never asked for
  such reports. `kitten icat` had, earlier in the same tab. It saves all modes with `CSI ? s` before and puts them back with `CSI ? r`, and the
  terminal ignored both. That is corrected in `84b4d44`. The new check fails with the program before it, and not after it.
- **Servers lose no memory:** in a separate measurement that asked the allocator, 72 visits in four windows left 1.84 MiB in use after clearing, in the last round as
  in the first two. The script for it is not in the repository.

## Drawing

`make bench-render` draws whole screens into memory, without a compositor. Median in milliseconds per frame,
pinned to one core. C3 is the reference and never chosen by itself.

| | C3, 1920x1200 | SSE2, 1920x1200 | AVX2, 1920x1200 | C3, 3840x2160 scale 2 | SSE2, 3840x2160 scale 2 | AVX2, 3840x2160 scale 2 |
|---|--:|--:|--:|--:|--:|--:|
| empty | 0.29 | 0.08 | 0.07 | 0.90 | 0.59 | 0.53 |
| half full, one color | 1.19 | 0.28 | 0.24 | 4.18 | 1.12 | 0.89 |
| full, one color | 2.46 | 0.55 | 0.45 | 8.38 | 1.79 | 1.32 |
| full, many colors | 2.46 | 0.55 | 0.45 | 9.06 | 2.32 | 1.67 |
| full, many scripts | 3.56 | 1.27 | 1.12 | 11.72 | 4.35 | 3.71 |

Ordinary frames are cheaper, because only rows that changed are drawn.

The kernels for text (`blend_mask`) were written after a profile showed 77 % of all instructions and 94 % of all
mispredicted branches of a frame in the C3 loop that blends a glyph. A version without branches that the
compiler vectorizes was slower than that loop. AVX-512 was not tried: drawing takes a tenth of the budget at
165 Hz, so a wider vector has little to win.

## Rectangle kernels

Speed of the assembly, measured with `taskset -c 6 make bench`.

### Summary

- **Text:** blending a glyph with AVX2 is 2.8 to 3.6 times as fast as the C3 reference, with SSE2 1.6 to 1.9 times.
- **Blend:** at framebuffer sizes SSE2 is 2.7 times and AVX2 5.5 times as fast as the C3 reference, although LLVM
  vectorizes the reference too.
- **Fill:** the assembly brings next to nothing for large rectangles. LLVM vectorizes the C3 loop, all
  three versions reach about the same bandwidth, and the differences of -3 % to +11 % are partly within
  the variation between runs. For a rectangle the size of a character cell SSE2 is *slower* than C3, and AVX2
  1.3 to 1.4 times as fast.

### Methodology

- The program is `benchmarks/kernels/main.c3`. It calls the kernels through the same `KernelSet` as
  the application, on one thread, pinned to one core by `taskset`.
- Sizes are whole framebuffers from 640x480 to 2560x1440 with rows padded to 64 bytes, and a
  10x20 rectangle, about one character cell, in a framebuffer 1920 pixels wide. Masks have the size of a
  letter at scale 1 and 2.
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

| Size | Implementation | Median (µs) | MAD | p95 (µs) | GB/s | vs C3 |
|---|---|--:|--:|--:|--:|--:|
| cell 10x20 | C3, not vectorized | 0.027 | 0.11 % | 0.027 | 30.02 | 0.41x |
| cell 10x20 | C3 | 0.011 | 1.36 % | 0.012 | 69.95 | 1.00x |
| cell 10x20 | SSE2 asm | 0.014 | 0.98 % | 0.016 | 56.98 | 0.79x |
| cell 10x20 | AVX2 asm | 0.008 | 0.80 % | 0.009 | 98.77 | 1.38x |
| 640x480 | C3, not vectorized | 36.925 | 1.93 % | 39.504 | 33.28 | 0.22x |
| 640x480 | C3 | 8.289 | 1.01 % | 8.779 | 148.25 | 1.00x |
| 640x480 | SSE2 asm | 8.426 | 0.87 % | 8.751 | 145.83 | 0.98x |
| 640x480 | AVX2 asm | 7.828 | 1.05 % | 8.011 | 156.97 | 1.06x |
| 1280x720 | C3, not vectorized | 112.532 | 0.26 % | 134.092 | 32.76 | 0.25x |
| 1280x720 | C3 | 28.452 | 0.36 % | 29.358 | 129.57 | 1.00x |
| 1280x720 | SSE2 asm | 29.031 | 0.45 % | 29.683 | 126.98 | 0.98x |
| 1280x720 | AVX2 asm | 29.326 | 0.45 % | 29.856 | 125.70 | 0.97x |
| 1920x1080 | C3, not vectorized | 217.670 | 6.13 % | 253.607 | 38.11 | 0.30x |
| 1920x1080 | C3 | 65.418 | 1.84 % | 68.539 | 126.79 | 1.00x |
| 1920x1080 | SSE2 asm | 62.180 | 2.28 % | 65.056 | 133.39 | 1.05x |
| 1920x1080 | AVX2 asm | 59.188 | 2.75 % | 63.803 | 140.14 | 1.11x |
| 2560x1440 | C3, not vectorized | 365.918 | 0.26 % | 373.622 | 40.30 | 0.29x |
| 2560x1440 | C3 | 105.779 | 2.17 % | 114.124 | 139.40 | 1.00x |
| 2560x1440 | SSE2 asm | 107.182 | 2.56 % | 114.725 | 137.58 | 0.99x |
| 2560x1440 | AVX2 asm | 102.724 | 1.21 % | 107.201 | 143.55 | 1.03x |

#### Blend, alpha 0x80

| Size | Implementation | Median (µs) | MAD | p95 (µs) | GB/s | vs C3 |
|---|---|--:|--:|--:|--:|--:|
| cell 10x20 | C3, not vectorized | 0.347 | 0.16 % | 0.365 | 2.31 | 0.26x |
| cell 10x20 | C3 | 0.090 | 0.93 % | 0.092 | 8.87 | 1.00x |
| cell 10x20 | SSE2 asm | 0.031 | 0.75 % | 0.031 | 25.79 | 2.90x |
| cell 10x20 | AVX2 asm | 0.023 | 0.87 % | 0.023 | 35.55 | 3.91x |
| 640x480 | C3, not vectorized | 531.690 | 0.83 % | 540.596 | 2.31 | 0.22x |
| 640x480 | C3 | 118.568 | 0.52 % | 120.772 | 10.36 | 1.00x |
| 640x480 | SSE2 asm | 43.975 | 0.46 % | 45.065 | 27.94 | 2.70x |
| 640x480 | AVX2 asm | 21.273 | 0.65 % | 21.923 | 57.76 | 5.57x |
| 1280x720 | C3, not vectorized | 1570.944 | 0.17 % | 2525.358 | 2.35 | 0.22x |
| 1280x720 | C3 | 350.860 | 0.36 % | 354.637 | 10.51 | 1.00x |
| 1280x720 | SSE2 asm | 128.411 | 0.43 % | 133.000 | 28.71 | 2.73x |
| 1280x720 | AVX2 asm | 64.374 | 0.43 % | 66.852 | 57.27 | 5.45x |
| 1920x1080 | C3, not vectorized | 3522.764 | 0.11 % | 3577.787 | 2.35 | 0.22x |
| 1920x1080 | C3 | 778.624 | 0.29 % | 786.839 | 10.65 | 1.00x |
| 1920x1080 | SSE2 asm | 284.725 | 0.61 % | 293.412 | 29.13 | 2.73x |
| 1920x1080 | AVX2 asm | 141.256 | 0.41 % | 148.129 | 58.72 | 5.51x |
| 2560x1440 | C3, not vectorized | 6265.281 | 0.19 % | 6895.797 | 2.35 | 0.22x |
| 2560x1440 | C3 | 1383.170 | 0.23 % | 1395.243 | 10.66 | 1.00x |
| 2560x1440 | SSE2 asm | 506.001 | 0.41 % | 519.126 | 29.14 | 2.73x |
| 2560x1440 | AVX2 asm | 251.673 | 0.49 % | 261.261 | 58.59 | 5.50x |

#### Blend through a mask (text)

| Size | Implementation | Median (µs) | MAD | p95 (µs) | GB/s | vs C3 |
|---|---|--:|--:|--:|--:|--:|
| cell 9x18 | C3, not vectorized | 0.305 | 0.38 % | 0.313 | 2.13 | 0.31x |
| cell 9x18 | C3 | 0.095 | 0.33 % | 0.096 | 6.82 | 1.00x |
| cell 9x18 | SSE2 asm | 0.059 | 0.37 % | 0.061 | 10.93 | 1.61x |
| cell 9x18 | AVX2 asm | 0.034 | 0.33 % | 0.034 | 19.29 | 2.79x |
| cell 18x36 | C3, not vectorized | 1.224 | 0.39 % | 1.236 | 2.12 | 0.31x |
| cell 18x36 | C3 | 0.383 | 0.43 % | 0.394 | 6.76 | 1.00x |
| cell 18x36 | SSE2 asm | 0.202 | 0.47 % | 0.207 | 12.84 | 1.90x |
| cell 18x36 | AVX2 asm | 0.107 | 0.34 % | 0.111 | 24.18 | 3.58x |

### Limitations

- **Absolute times depend on the clock of that moment.** The table published with 0.2.0 has times that are twice as
  long. Its unchanged program, run again next to the present one, is as fast as this one: the processor ran at half
  the clock then. The ratios between the implementations were the same, except for the smallest fill.
- One machine and one microarchitecture. Nothing here predicts the results on another CPU.
- The numbers cover the kernels alone, not presentation or latency.
- The reference is compiled for baseline x86-64 like the rest of the program. Compiled for AVX2 it
  would be faster; that comparison was not made.
- The placement of a loop relative to cache lines matters here: before the kernels were aligned,
  the SSE2 blend reached 15 GB/s in one program and 10 GB/s in the other with identical
  instructions. The kernels now start on 64-byte boundaries, so their speed no longer depends on
  the code linked before them. The C3 reference has no such guarantee.
- Repeated runs of the large fills differ by several percent.

## Historical results

Of 0.2.0, as published with it. The method was a different one: every terminal ran once, five times in a row
without a run to warm up. **They cannot be compared with the tables above**, which contain 0.2.0 measured
again in the new way.

<details><summary>Terminals compared with 0.2.0</summary>

MB/s, median of 5 repetitions with 10 MB each. The percentage is the largest deviation from the median.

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

</details>
