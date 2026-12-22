# Benchmark

Latency through the installed command and app, against the fixture app (Test Fixture, `Tests/Fixtures/target`) in the background. It needs the app installed with Accessibility (`make install`) and an unlocked screen. Nothing comes to the front.

```sh
make bench                                  # 30 rounds
BENCH=1 BENCH_ROUNDS=100 swift test --filter BenchTests
```

Result on 2026-12-22, version 0.7.0, macOS 27.2.1, Apple M4 Pro, 15 rounds, on a Mac in use:

| Measure | p50 | p95 |
|---|---|---|
| First read of the session | 106 ms | |
| `list_apps` | 10.9 ms | 25.3 ms |
| `get_window_state` (about 25 elements) | 14.8 ms | 16.8 ms |
| `press` by number, with state report | 321 ms | 349 ms |
| `press` by name, with state report | 347 ms | 360 ms |
| `run_actions` with three presses | 803 ms | 833 ms |
| `screenshot` | 70 ms | 88 ms |

In 0.6.2 a `press` took 627 to 635 ms (p50).

Starting the MCP command, answering `initialize` and ending takes about 20 ms, with a peak of 8.6 MB of memory.

`press` includes waiting until the window has stayed the same for 0.1 s after the change shows, or 0.2 s in an app that does not report its changes. Before each `press` round the benchmark reads the window in full, outside the measure, so it presses the button as that read shows it. Real apps have far larger trees, so their reads take longer. The first read excludes building the app.

## A real agent

Latency says little about how far an agent gets. `agent.py` gives a real one, Claude Code with only Backstage's tools and no other instructions, five small tasks in the fixture app and scores them from the fixture's own log, not from what the agent says:

- `press`: press a button exactly three times;
- `form`: fill a field, set a slider, press a button;
- `sheet`: open and close a sheet, then type into another window;
- `delayed`: press a button that shows up a moment after another one;
- `duplicate`: press one of three buttons with the same name.

```sh
python3 bench/agent.py 0.7.0 --runs 3                          # every task three times, about two minutes
python3 bench/agent.py try --task sheet --transcripts out.json # one task, with what was called and answered
```

It uses your Claude Code login and its quota, stops when the screen locks, and writes `bench/results/<label>.json`.

Result on 2026-12-22, the same Mac, Claude Sonnet, medians of 15 runs:

| | 0.6.2 | 0.7.0 |
|---|---|---|
| Tasks done, by the log | 15 of 15 | 15 of 15 |
| Claimed done but was not | 0 | 0 |
| Time | 7.9 s | 6.2 s |
| Calls | 3 | 2 |
| Input tokens | 67,692 | 33,841 |

The longest tasks gain most: `delayed` went from 11.8 s and 6 calls to 6.3 s and 1. `duplicate`, whose button changes nothing on the screen, went from 8.0 s and 3 calls to 6.4 s and 2: a careful agent looks again, and the reply to the press now says that the app took it and that the window was read again, so it looks once (4 calls before that sentence). Three runs per task show the direction, not small differences. Times count only on a calm Mac: with a load average above 200 the median was 9.5 s, with the same calls.

The script checks the screen through `backstage call`, which 0.6.2 does not have, so its result comes from the script before that check.
