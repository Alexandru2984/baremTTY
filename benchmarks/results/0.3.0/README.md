# Raw results of 0.3.0

Measured on 2026-12-26 with the build of commit `329b416`, which still called itself 0.2.0; the real 0.2.0 is
named `baremtty-0.2.0`. [docs/benchmarks.md](../../../docs/benchmarks.md) explains the methods and shows the
summaries. Times are in the unit that the name of a value says, or in ms.

| File | Command |
|---|---|
| `terminals.json` | `compare.py --rounds=5 --repetitions=3 --megabytes=10`, all terminals |
| `terminals-cooked.json` | `compare.py --cooked --rounds=3 --repetitions=2 --megabytes=4`, all terminals, version 0.3.0 of 2026-12-27, processor at about half the speed |
| `startups.json` | `compare.py --startups=20`, all terminals |
| `parser.txt` | `baremtty-bench-parser`, three rounds taking turns |
| `latency-rates.json`, `latency-cat.json`, `latency-load.json` | `frames.py latency` with `--echo=kernel`, `cat` and `load` |
| `pacing-rates.json`, `pacing-sizes.json` | `frames.py pacing`, every frame |
| `pacing-0.2.0-*.json`, `pacing-0.3.0-*.json` | `frames.py pacing --no-frame-log --refresh=165 --seconds=2`, taking turns |
| `idle.json` | `frames.py idle --seconds=60 --refresh=165` |
| `render.txt` | `baremtty-bench-render --path=c3`, `sse2` and `avx2`, pinned to one core |
| `kernels.txt`, `kernels-scalar.txt` | `baremtty-bench` and `baremtty-bench-scalar`, pinned to one core |
| `soak.txt` | `resources.py --minutes=10`, commit `b9122e8` |

The JSON files also contain the options, the versions, the processor, the kernel and the load at the start. A
value that could not be measured is `null`.
