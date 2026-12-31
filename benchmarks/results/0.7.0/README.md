# Long runs of 0.7.0

`make workday HARD=1 MINUTES=240`, described in [Benchmarks](../../../docs/benchmarks.md#four-hours-with-servers). `.csv` has a line per round
and window, `.json` the summary.

| Files | Began | Seed | Program | Test of | Result |
|---|---|--:|---|---|---|
| `workday-first` | 2026-12-31 00:13 | 20270103 | `639dbf0`, sha256 `0dfe3885…` | `639dbf0` | 1 failure |
| `workday` | 2026-12-31 04:14 | 20270104 | `84b4d44`, sha256 `1c2995ec…` | `84b4d44` | no failures |

Both programs already called themselves 0.7.0, which their commits do not yet. In the first run up to 2.5 MiB of a window were in swap (`swap_mib`),
which the other columns do not contain. Other tests ran at the same time during its first minutes and in its last half hour.
