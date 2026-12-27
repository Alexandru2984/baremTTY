# Results for 0.4.0

Two runs of `tests/integration/everyday.py` on 2026-12-27, at the same time, with the same program built from
commit `df5350e`. Later commits up to 0.4.0 changed nothing of the program but its version number.

| Files | Command | Script of commit |
|---|---|---|
| `everyday-cleared` | `everyday.py --minutes=360 --seed=20261227` | `f79677b` |
| `everyday-kept` | `everyday.py --minutes=335 --seed=20261228 --history=keep` | `28cb707` |

The `.csv` files have one line per round, the `.json` files the summary. They are explained in
[Long runs](../../../docs/benchmarks.md#long-runs).
