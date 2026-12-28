# Long run of 0.5.0-dev

`make workday MINUTES=240` on 2026-12-28 with the binary of `da4da7a` (sha256 `cac28545…`), seed 20261228, described in
[Benchmarks](../../../docs/benchmarks.md#hours-of-work-in-several-tabs). `workday.csv` has a line per round and window,
`workday.json` the summary.

Both failures are of `tail -f`, for which no file watch was left on the machine. From minute 45 on the sandbox had a `tail` that
polls, which shells did not use if they had run the other one before. The rest of the test was not touched.
