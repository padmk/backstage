# Backstage on real apps

Two programs try the installed app on apps of every kind. Both run against `/Applications/Backstage.app`, so `make install` comes first. They start apps hidden or behind the others and remove the run’s temporary apps and logs.

## The trial

```sh
python3 bench/apps/trial.py native webkit electron chrome qt --runtimes <folder> --out results.json
```

`trial.py` starts an app made for it and does about 40 to 80 things in it through Backstage: buttons, fields, passwords, sliders, lists, dialogs, tabs, drags, drawn controls, a hidden app, a window in the Dock, a window on another Space, a plan stopped in the middle, a menu bar item, save and open panels. Each app logs what happened to it, and what it logged during that trial decides, not Backstage's reply alone. A trial fails as well when anything showed on the screen: a window over another one, another app in front, a moved pointer, however briefly, or an icon that hops in the Dock for longer than 1.5 s (`SEEN`), or when the front app or the order of your windows is another one at the end. Only full screen, which is asked for, is left out. What has to be refused must get the right error code and leave no event in the log. Whether a window shows, whether its app is hidden and whether it is alone on its Space is asked of macOS. That a window is in the Dock is Backstage's word, together with the window not showing in an app that is not hidden.

- `native`: SwiftUI and AppKit (`native.swift`)
- `webkit`, `electron`, `chrome`: `page.html` in a WebKit view (`webkit.swift`), in Electron and in Chrome for Testing as Playwright installs it
- `qt`: PySide6 (`qt.py`)

`--runtimes` names a folder with `electron/node_modules/electron` and `qt/.venv` (PySide6). The others need none. `--only <text>` runs some of the trials. `--full-screen` adds one that switches Spaces and takes the front for some seconds, so it needs the consent of whoever uses the Mac. Somebody may use the Mac meanwhile: a pointer that moves with real input, and another app that comes up within a second of it, count as theirs. Only the full screen trial ends when somebody touches the Mac.

The Chrome trial includes a link whose local server waits three seconds before responding. It checks that the press warns about loading, the server sees a single request and `wait_for` finds the destination. Run it with `--only "first read" --only "slow destination" --only close`.

### Shorter runs

```sh
python3 bench/apps/trial.py webkit --quick smoke
python3 bench/apps/trial.py native webkit --quick text --quick dock --list
python3 bench/apps/test_trial.py
```

Use `--quick` during development. Choose `smoke` for a first check, or `text`, `controls`, `pointer`, `pictures`, `menus`, `windows`, `dock`, `wait` or `cancel` for the code touched. Groups combine in the original order and include setup such as selecting before typing and minimizing before working in the Dock. Each includes the first read, press, first write and quit. Use `--only` separately for a literal substring without setup. With `--list` nothing builds or opens. The Python tests above use fakes only. Run the whole suite for coverage.

One `backstage mcp` process serves each app. The interruption trials keep their separate `backstage call` processes and explicit sessions. Use `--cli` to compare the shell path throughout. A custom `--command` also uses that path. An unanswered MCP request stops the run without replaying it.

The Swift executables are cached under `.build/trial-cache` by source and toolchain. Each run still gets a fresh bundle, signature, log and browser profile where applicable. Clear the cache after local changes inside a runtime that leave its version unchanged. The per-app summary includes preparation, observation and cleanup. Individual tool timings exclude the final observation.

Run one kind at a time. The kinds in one command run in order. Even background actions can cause a system panel, a focus handoff or a window raised by another process. Its owner alone cannot identify the responsible trial if two run together.

`witness.swift` samples every 4 ms. Checkpoints on the same stream confirm the samples reached the runner before it closes each trial. An ordinary reply gets at least another 100 ms of observation, extended up to 250 ms when windows or focus change. Window and dialog trials keep 250 ms. Refusals watch the log for 500 ms, and an action that must leave the window hidden or in the Dock keeps the 400 ms check. A disconnected plan gets its entire four-second wait after the follow-up read. These intervals are observation limits. A later effect can still be attributed to the next trial.

### Results

Measured on 27 December 2026, Mac mini M4 Pro, macOS 27.3.1:

| App | Passed | Seen with a large window in front |
|---|---|---|
| Native | 65 of 65 | The first password field, about 40 ms, the AutoFill panel of macOS (104x59) up to three times later, and the panel for opening files (880x448), 30 to 50 ms |
| WebKit | 72 of 72 | Nothing |
| Qt (PySide6) | 40 of 40 | It took the front and covered windows for about 40 ms as it started |
| Electron 44 | 78 of 78 | It took the front for about 20 ms as it started; in other runs nothing |
| Chrome for Testing | 78 of 78 | Nothing |

A window moved beside the one in front (`move the window`) went over nobody's, but where several windows of the user overlap there, the lower ones showed over the upper ones for 40 to 80 ms while Backstage raised them again one by one.

Left out of the last column is what a call asks for: full screen.

With a small window in front, other windows were covered in part for 20 to 40 ms, until Backstage raised them again: as the Qt and Electron apps started, as a native app shown behind the others opened a popover, a save panel and an open panel, and as the Qt app opened a dialog. Where that window is too small to hide the app behind it, the app shows over the others for as long when it is shown or moved. macOS puts a new window right below those of the front app, and nothing keeps it from that.

The first password field that gets the focus in a shown native app raises that app's window for about 40 ms, once in the app's life, because macOS opens its AutoFill panel there.

## A real agent

```sh
python3 bench/apps/agent.py 0.8.0 --runtimes <folder> --out result.json
```

`agent.py` gives everyday tasks to a real agent, Claude Code with only Backstage's tools and no other instructions: a form, a long list and a text of three lines in a page of Chrome, the same form in an Electron and a native app, a TextEdit document saved into a given folder, and a detail in System Settings. The app's log, the saved file or macOS decide what counts as done, never the agent's words. To compare two versions, install one after the other. It uses your Claude Code login and its quota, and skips a task whose app is open already. It starts TextEdit and System Settings itself and quits only the process it started; for the result below the agent still started them. `shown` counts what `witness.swift` saw of the app on the screen.

Result on 28 December 2026, Mac mini M4 Pro, macOS 27.3.1, Claude Sonnet, two runs of each task, with somebody at the Mac:

| Task | 0.7.0 | 0.8.0 |
|---|---|---|
| Form in a page of Chrome | 0 of 2, 33 s, 11 to 12 calls | 2 of 2, 9 s, 2 calls |
| Row 47 of a list in a page | 0 of 2, 32 s, 12 to 14 calls | 2 of 2, 14 s, 3 calls |
| Three lines into a page's field | 0 of 2, 34 s, 11 to 13 calls | 2 of 2, 10 s, 2 calls |
| Form in an Electron app | 2 of 2, 47 s, 15 to 16 calls | 2 of 2, 8 s, 1 to 2 calls |
| Form in a native app | 0 of 2 | 0 of 2 |
| TextEdit document saved into a folder | 0 of 2, one ran out of its 180 s | 2 of 2, 26 and 38 s, 7 and 9 calls |
| Detail in System Settings | 2 of 2, 10 s | 2 of 2, 10 s |
| **All** | **4 of 14**, median 33 s | **12 of 14**, median 11 s |

The native form holds a pop-up button, whose menu would open over the user's work: the agent did the rest and said that it needs their consent for it. Two runs show the direction, not small differences.

## The survey

```sh
python3 bench/apps/survey.py [app ...] --out survey.json
```

`survey.py` starts, reads, pictures and quits the apps that come with macOS, or those it is given, and changes nothing in them. An app that runs already is only read. It keeps counts, never what a window says. It also checks that the apps Backstage must not operate are refused.
