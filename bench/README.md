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

## Which model, and kept loaded or not

The same tasks and a longer one with six parts, on 2026-12-24, with one agent process kept for all tasks (warm) or a new one for each (cold). The first column of times is the median of the five small tasks.

| Agent | Done | Small task | Long task | Calls for a small task |
|---|---|---|---|---|
| Terra, low, fast tier, warm | 18 of 18 | 2.5 s | 6.3 s | 1 |
| Haiku, warm | 12 of 12 | 3.6 s | 7.6 s | 1 |
| Luna, low, warm | 18 of 18 | 4.1 s | 9.6 s | 1 |
| Opus, warm | 6 of 6 | 4.1 s | 8.2 s | 1 |
| Terra, low, warm | 18 of 18 | 4.9 s | 8.9 s | 1 |
| Haiku, cold | 6 of 6 | 5.3 s | 18.0 s | 3 |
| Astra, medium, warm | 18 of 18 | 6.9 s | 10.6 s | 1 |
| Terra, low, cold | 17 of 18 | 7.1 s | 16.1 s | 1 |

A large agent that hands the task to a small one gains nothing: Astra with a warm Terra (low, fast tier) as its only tool took 19 to 32 s for a task that needs a look in between, 13 to 22 s by itself, and 18 to 31 s instead of 11 s for the long one (two runs each). The small model's calls are quicker, but the large one still has to write the task down and read the answer. A small model pays off where the user talks to it directly. The Mac was in use and its load changed between the rows, so differences under a second say little.
