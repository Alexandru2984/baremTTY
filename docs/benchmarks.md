# Benchmarks

Speed of the rectangle kernels, measured on 2026-12-26 with `taskset -c 6 make bench`.

## Summary

- **Blend:** the assembly is clearly faster. At framebuffer sizes SSE2 is 2.7 times and AVX2 5.4
  to 5.6 times as fast as the C3 reference, although LLVM vectorizes the reference too.
- **Fill:** the assembly brings next to nothing for large rectangles. LLVM vectorizes the C3 loop,
  all three versions reach about the same bandwidth, and the differences of -2 % to +8 % are
  partly within the variation between runs. For a rectangle the size of a character cell AVX2 is
  1.9 times as fast.

## Environment

| | |
|---|---|
| CPU | AMD Ryzen 9 9955HX (Zen 5, 16 cores), 48 KiB L1d and 1 MiB L2 per core, 2 x 32 MiB L3 |
| Memory | 30 GiB usable |
| System | Ubuntu 26.04, Linux 7.0.0-48, mains power, `amd-pstate-epp` driver, governor `powersave` |
| Transparent huge pages | `madvise`, so the buffers use 4 KiB pages |
| Compiler | c3c 0.8.7 (LLVM 23.1.6), `-O3`, baseline x86-64 |
| Assembler | NASM 3.01 |

A desktop session was running and the load average was about 0.5. The frequency was not fixed.

## Methodology

- The program is `benchmarks/kernels/main.c3`. It calls the kernels through the same `KernelSet` as the
  application, on one thread, pinned to one core by `taskset`.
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

## Results

### Fill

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

### Blend, alpha 0x80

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

## Limitations

- One machine and one microarchitecture. Nothing here predicts the results on another CPU.
- The numbers cover the kernels alone, not text, presentation or latency.
- The reference is compiled for baseline x86-64 like the rest of the program. Compiled for AVX2 it
  would be faster; that comparison was not made.
- The placement of a loop relative to cache lines matters here: before the kernels were aligned,
  the SSE2 blend reached 15 GB/s in one program and 10 GB/s in the other with identical
  instructions. The kernels now start on 64-byte boundaries, so their speed no longer depends on
  the code linked before them. The C3 reference has no such guarantee.
- Repeated runs of the large fills differ by several percent.
