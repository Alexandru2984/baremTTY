# Long runs of 0.6.0

`make workday MINUTES=240` on 2026-12-29 with the binary of `a885460` (sha256 `44b70b4d…`), seed 20261230, described in
[Benchmarks](../../../docs/benchmarks.md#four-hours-with-panes). That program still called itself 0.6.0-dev;
0.6.0 differs from it only in the version. `workday.csv` has a line per round and window, `workday.json` the summary.

One of the four floods of output printed an error instead of long lines, see there.

## Harder work

`make workday HARD=1`, described in [Benchmarks](../../../docs/benchmarks.md#twenty-four-hours-of-harder-work). `.csv` and `.json` are as above.

| Files | `MINUTES` | Began | Seed | Program | Test of | Result |
|---|--:|---|--:|---|---|---|
| `workday-24h` | 1440 | 2026-12-29 16:27 | 20261231 | `e745a3d`, sha256 `1973d291…` | `fab7851` | 17 failures |
| `workday-11h` | 660 | 2026-12-30 05:28 | 20270101 | the same | `839616c` | no failures |
| `workday-4h-hard` | 240 | 2026-12-30 12:36 | 20270102 | `98584fc`, sha256 `52800893…` | `98584fc` | no failures |

The runs overlapped, all on one machine. In that of 24 hours up to 3.5 MiB of a window were in swap at the end (`swap_mib`), which the other
columns do not contain.
