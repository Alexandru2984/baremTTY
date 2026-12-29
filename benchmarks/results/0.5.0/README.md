# Long run of 0.5.0

`make workday MINUTES=240` on 2026-12-29 with the binary of `c84f12a` (sha256 `c64f1b8d…`), seed 20261229, described in
[Benchmarks](../../../docs/benchmarks.md#four-hours-with-the-new-history). That program still called itself 0.5.0-dev;
0.5.0 differs from it only in the version. `workday.csv` has a line per round and window, `workday.json` the summary.

From round 38 on answers take longer in all three windows. New windows were just as slow in a later comparison, see there.
