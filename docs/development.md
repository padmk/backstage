# Development

Backstage is one Swift package with three modules: the helper app (`Sources/App`), the `backstage` command that serves MCP and sets the app up (`Sources/Tool`), and what both share (`Sources/HelperLink`). The design and its reasons are in [architecture.md](architecture.md).

## Commands

```sh
make app       # build/Backstage.app: release build, bundle assembly, ad hoc signature (Command Line Tools are enough)
make install   # make app, then its setup: install into /Applications signed for this Mac, Accessibility, MCP registration
make dev       # the same with a debug build, which compiles only what changed: for trying a change
make test      # swift test
make tsan      # swift test under the thread sanitizer; fails on any report, also from the helper and command the tests start
make lint      # SwiftLint with .swiftlint.yml (brew install swiftlint)
make hooks     # lint the staged Swift files before each commit: puts a hook that runs .githooks/pre-commit in the repository's hooks folder, not core.hooksPath, so global hooks stay on
make check     # what CI runs: make lint, make app, then the tests
make live      # LIVE=1: the installed app operates the fixture app in the background
make bench     # BENCH=1: latency against the installed app
python3 bench/apps/trial.py native webkit electron chrome qt --runtimes <folder>   # the installed app on every kind of app (bench/apps/README.md)
make clean     # remove build/ and .build/
```

`swift test` runs two test targets: `Tests/ToolTests`, the protocol tests against a fake helper and the app tests against a bare build of the app in a temporary home, and `Tests/AppTests`, which tests the app's pure functions through `@testable import App`. It needs Xcode, but no macOS permission. The live test and the benchmark need the app installed with Accessibility (`make install`). The fixture is `Tests/Fixtures/target`, a small app named "Test Fixture" (bundle id `app.foreverbeta.backstage.fixture`) that logs what happened to it as JSON lines, so the live test checks the effect instead of the reply. The fixture compiles once per test process. Each test still gets its own signed bundle and log. Benchmark results are in [bench/README.md](../bench/README.md).

Clients run the command inside the installed app, so changes in the checkout reach them only after `make dev` or `make install`. `make install` compiles the whole module again, about 35 s after any change. `make dev` takes 6 to 11 s after a small one: it uses the debug build in `.build` that `swift test` uses too, assembles `build/dev/Backstage.app` and installs it with the same `setup`, so the permissions, the signature and running sessions carry on as after `make install`. Use it while working; before a benchmark, a final trial and at the end of the work run `make install`, whose release build is what users get. Running sessions then move to the new command on their next request ([Builds and updates](architecture.md#builds-and-updates)).

The window renderer writes both tabs at 2x offscreen. To reproduce the documentation with sample apps and activity, create an output directory, run `swift build`, then run `"$(swift build --show-bin-path)/Backstage" --render-window <output-folder> --sample light`. Use `--sample dark` for the dark appearance. Both use a fixed model, so they read no personal activity. The output files are `window-activity.png` and `window-settings.png`. For a private diagnostic picture with live settings, omit `--sample`. A bare build accepts `--home <folder>` for isolated files.

`backstage version` prints `Product.version` from `Sources/HelperLink/Product.swift`, which `make app` also writes into the bundle's `Info.plist`; the Homebrew formula's test checks it.

For a standard build the Makefile copies both executables through SwiftPM's `.build/release` or `.build/debug` link. When the link is missing or build settings can redirect the output, it asks SwiftPM for `--show-bin-path`. Set `SWIFT_BUILD_FLAGS` to pass extra flags to both calls. The formula passes `--disable-sandbox` because SwiftPM's own sandbox cannot start inside Homebrew's build sandbox.

## Checks

Every target, the tests included, builds in the Swift 6 language mode, so the compiler checks for data races, and any warning fails the build. `ALLOW_WARNINGS=1` (`make app ALLOW_WARNINGS=1`, or in the environment of `swift build`) keeps warnings warnings; the Homebrew formula passes it, so warnings a newer Xcode adds never stop an install.

Shared mutable state follows these rules, which the compiler holds the code to:

- State behind a lock lives in one `Mutex<State>` (`Synchronization`) holding all of it, so a check and the change it allows happen in one `withLock`.
- A framework object that is not `Sendable`, such as a contact or event store, is reached only through `Exclusive` (`Sources/App/service/Common.swift`), and nothing of it is kept past the closure.
- `@unchecked Sendable` and `nonisolated(unsafe)` appear only with a comment that says what guards the value. JSON handed to another thread goes in `SharedJSON` (`Sources/HelperLink/SharedJSON.swift`), which checks in debug builds that it holds only JSON values.
- AppKit code is `@MainActor`; work from another thread reaches it through `onMain` or `DispatchQueue.main`.

SwiftLint (`.swiftlint.yml`) enables only `force_cast`, `file_length` and `function_body_length` (800 and 200 lines), and `try_without_reason`: a `try?` says in a comment on its line or the line above why dropping the error is right. Casts to Core Foundation types go through `cfCast` in `Sources/App/reading/Accessibility.swift`, which compares type ids first and is the one force cast. CI and the pre-commit hook run `swiftlint lint --strict`.

The app writes failures no request hears about, such as a write to the activity log or the settings that did not happen, to the unified log through `appLog`: `log show --last 1h --predicate 'subsystem == "app.foreverbeta.backstage"'`.

## Environment variables

| Variable | Read by | Effect |
|---|---|---|
| `HELPER_TEST_HOME` | `backstage mcp`, `backstage call`, `backstage uninstall` | Use this folder for the socket, the settings and the log instead of the XDG directories; `uninstall` then removes nothing. Tests only; a bare app build is started with `--home` to match |
| `HELPER_NO_START` | `backstage mcp`, `backstage call` | Never start the helper; fail when nothing listens on the socket. Tests only |
| `HELPER_TEST_INSTALLED_APP` | the command, only with `HELPER_TEST_HOME` | The bundle the command treats as the installed app, for tests of builds and handoffs |
| `HELPER_TEST_SSH` | the command, only with `HELPER_TEST_HOME` | The program run in place of `/usr/bin/ssh` for `computer`, for tests of calls to another Mac |
| `HELPER_TEST_EXEC_DELAY` | the command, only with `HELPER_TEST_HOME` | Seconds a handoff waits at most right before its exec, holding the lock a stop takes, after writing `exec-hold` in the test home, for tests of a stop at that moment; removing `exec-hold` ends the wait |
| `HELPER_TEST_STOP_DELAY` | the command, only with `HELPER_TEST_HOME` | Seconds a stop waits at most after it began, before the process ends, after writing `stop-hold` in the test home, for tests of what may still happen then; removing `stop-hold` ends the wait |
| `HELPER_TEST_TIMEOUT` | the command, only with `HELPER_TEST_HOME` | Seconds the command waits for a reply from the helper instead of 200 |
| `INACTIVE_FIXTURE` | isolated AppKit test | Run `INACTIVE_FIXTURE=1 swift test --filter inactiveWindowClick` alone in a graphical session with the mouse still. An invisible, inactive window receives events inside the test process. This tests AppKit dispatch, paired local activation records and cleanup after refusal without Accessibility permission or a running helper. |
| `LIVE` | the live test | `LIVE=1` runs `LiveTests` (what `make live` sets) |
| `LIVE_FOREGROUND` | the live test | `LIVE_FOREGROUND=1` runs `LiveForegroundTests` with `swift test --filter LiveForegroundTests`: a menu and a popover open in the menu bar for some seconds, in front of whoever is at the Mac |
| `LIVE_COMMAND` | the live test | The command the live test runs; default the test build's `backstage-tool` |
| `BENCH` | the benchmark | `BENCH=1` runs `BenchTests` (what `make bench` sets) |
| `BENCH_ROUNDS` | the benchmark | Rounds per measure, default 30 |

Only a bare build outside a bundle honors `--home`; any copy of the app bundle uses the user's real files.

## CI

CI (`.github/workflows/ci.yml`) runs on `macos-26` on every push to `main` and every pull request, and cancels a run that a newer push to the same branch supersedes. One job prints the Swift version, lints with SwiftLint's release (checked against its published digest), builds and assembles the app (`make app`, failing on any warning in its log, since the release build reports some concurrency warnings that `-warnings-as-errors` leaves as warnings), type-checks the fixture app and runs `swift test`; a second runs the tests under the thread sanitizer, with the reports of the helper and the command the tests start written to files, and fails on any report. The live test needs real permissions, so it runs only locally. Dependabot proposes updates of the pinned GitHub Actions once a month.

If GitHub reports that it could not assign a macOS runner, `recover.yml` retries once for a push to the current tip of main or a version tag. It runs on Linux without checking out code. It retries the missing job and its dependents, or the whole run if no job started. It leaves test failures, manual cancellations and any run that reached publication alone. Check the original run for attempt 2. If capacity is still unavailable, the run stays red and publication remains blocked. The release waits up to an hour for checks, including three minutes for a retry to start after a first CI failure.

## Releasing

1. Set `Product.version` in `Sources/HelperLink/Product.swift`.
2. Head the release's section of `CHANGELOG.md` with `## <version>`, exactly; its text becomes the release notes.
3. Review the whole difference since the previous `v<version>` tag independently, given only the code and the project's rules, not earlier findings; confirm each finding in the code and fix the confirmed ones first. Reviews of single changes miss what lies between them.
4. Push `main` and wait until CI passes for that commit.
5. Push the tag `v<version>` on that commit.

The tag starts `.github/workflows/release.yml`. It builds the app and runs the tests on `macos-26`, checks the signature and that `backstage version` matches the tag, renders the formula, and takes the CHANGELOG section as notes; a tag without a matching version or section stops there, as does one while the `release` environment (open to `v*` tags only) has no `HOMEBREW_TAP_TOKEN`, a fine-grained token that may write to the tap's contents. It then requires the tag to point at a commit of `main` whose CI run passed, waiting up to an hour for one still running, and creates the GitHub release. Last, it renders `packaging/homebrew/backstage.rb.tmpl` with the version and the checksum of the tag's source archive into the tap (`<owner>/homebrew-tap`) as `Formula/backstage.rb`. Running the workflow by hand is a dry run that builds and checks without publishing.

## Code map

| Path | Responsibility |
|---|---|
| `Package.swift`, `Makefile`, `packaging/Info.plist` | The Swift package, and assembling and installing the app bundle |
| `.swiftlint.yml`, `.githooks/pre-commit` | The lint rules ([Checks](#checks)) and the hook that runs them on each commit |
| `packaging/homebrew/backstage.rb.tmpl` | The template of the formula, rendered into the tap at each release |
| `.github/workflows/ci.yml`, `release.yml` | CI, and the release from a `v<version>` tag ([Releasing](#releasing)) |
| `.github/ISSUE_TEMPLATE/`, `.github/dependabot.yml` | The bug report form and the pointer to private vulnerability reports; updates of the pinned actions |
| `assets/` | The app icon |
| `Sources/HelperLink/Product.swift` | The product's name, version, bundle id, install locations, handoff revision and directories; the steps `run_actions` takes |
| `Sources/HelperLink/BuildIdentity.swift`, `Framing.swift` | The build identity (the linker's UUID); line-delimited JSON for the socket and stdio |
| `Sources/HelperLink/PipeReader.swift`, `SharedJSON.swift` | Reading a child's output to its end; JSON handed to another thread |
| `Sources/HelperLink/OpenAccess.swift` | Whether someone who kept an app list has agreed that agents may use every app |
| `Sources/HelperLink/ComputerName.swift` | Which names `computer` takes, checked before ssh runs |
| `Sources/Tool/ToolMain.swift`, `Commands.swift` | The command's entry; `setup`, `doctor`, `uninstall`, `version` |
| `Sources/Tool/CallCommand.swift` | `call` and `tools`: one tool from a shell, and the session its callers share |
| `Sources/Tool/Install.swift` | Installing and signing the app for this Mac |
| `Sources/Tool/MCPServer.swift`, `Tools.swift` | MCP over stdio, the tool definitions and their argument checks |
| `Sources/Tool/ServerLifecycle.swift` | The phase of the `backstage mcp` process (starting, serving, handing off, stopping) and its one transition function |
| `Sources/Tool/HelperClient.swift` | Starting the app and talking to it over its socket, with the build check |
| `Sources/Tool/Handoff.swift` | Handing a running MCP session to the installed command after an update |
| `Sources/Tool/RemoteComputers.swift` | Calls with `computer`: one SSH connection per Mac to its `backstage mcp` |
| `Sources/Tool/Processes.swift` | Running other programs; naming the command and its app in messages |
| `Sources/App/service/` | The app itself and what a request passes |
| `HelperMain.swift`, `Server.swift`, `Requests.swift`, `Sequences.swift` | The app's start, the Unix socket, connections and sessions; the request router; `run_actions`, which calls it for each step |
| `Common.swift`, `AgentSession.swift`, `ActivityLog.swift` | Types and small helpers all of the app shares; what the app keeps for a session; the activity log and who is working where now |
| `Access.swift`, `Effects.swift`, `ProcessIdentity.swift` | Which apps agents may use, checked by every request; the gate every effect passes: its cancel and deadline checked right before the effect, and `outcome_unknown` for a stop after one began; kernel process start times and checking that a resolved process is still the same one |
| `Preferences.swift`, `LaunchAtLogin.swift`, `SystemPermissions.swift` | The settings in `settings.json`, starting at login, and Screen Recording and System Audio Recording, asked for only from the window |
| `Sources/App/reading/` | What a window says |
| `Accessibility.swift`, `Tree.swift` | Reading apps and numbering elements; rendering windows as lines |
| `Targets.swift`, `OtherWindowSearch.swift`, `WaitFor.swift` | Finding a control by what it says, and waiting for it; the app's windows behind the front one; `wait_for` |
| `Observation.swift` | Change reports after actions, and the per-app lock |
| `Capture.swift`, `TextRecognition.swift` | Screenshots, and the text recognized in one with Vision, in reading order |
| `Sources/App/acting/` | Acting on a window |
| `Actions.swift`, `Pressing.swift`, `VisibleClick.swift` | Presses, keys, scrolls, clicks and drags; clicks in JUCE windows, which take them only on top |
| `SettingValues.swift`, `PopUpValue.swift`, `Typing.swift`, `TextSelection.swift` | Setting a value and watching what the app makes of it; choosing a title in a pop-up button; putting text at the cursor and checking what arrived; reading and selecting text by what it says |
| `Input.swift`, `BackgroundEvents.swift` | Key and pointer events, and their background delivery through private calls |
| `FilePanels.swift` | Keys for the panels in which files are opened and saved, which another process draws |
| `MenuCommands.swift`, `MenuOpeners.swift` | Menu commands with their shortcuts; the actions refused because they would open a menu over the user's work |
| `AudioRecording.swift` | `record_audio`: a muted Core Audio tap of an app and its helper processes |
| `Sources/App/engines/` | What Chromium, WebKit, Qt and others do their own way |
| `Engines.swift` | Telling what an app, or an element of its window, is made with. New conditions on an engine ask here |
| `WebPages.swift`, `WebInput.swift`, `FormattedText.swift` | Having an app build its page, and finding it; clicks, sliders, lists of options and text in a page; putting text into formatted text |
| `CoveredPages.swift` | Pages in windows others cover, and the window that shows its edge so that they draw |
| `Sources/App/desktop/` | Apps and windows on the user's screen, and staying out of the way |
| `Attention.swift` | Takes back an app's request for attention, so its icon stops hopping in the Dock |
| `Apps.swift`, `InstalledApps.swift`, `HiddenApps.swift`, `OtherSpaces.swift` | Finding apps, starting them in the background and handing them files; what hidden apps cannot do; windows on other Spaces |
| `WindowManagement.swift`, `SystemDialogs.swift` | `list_windows`, `set_window`, `close`: displays, frames, layouts; what macOS itself asks or tells over everything, and putting away a crash notice |
| `Presence.swift`, `PointerActivity.swift`, `UsersView.swift` | The user working in the target app, from the system's input times and the app each click, scroll and drag went to; keeping their windows on top |
| `LockedWindows.swift`, `LockedText.swift` | The locked screen, and working in windows from their pictures while it is |
| `Sources/App/window/` | The Backstage window: one file per tab, the waiting section, the drag panel for Full Disk Access, its model, texts and look (`Theme.swift`), the menu bar item (`MenuBar.swift`), and drawing the tabs into the pictures of the documentation (`WindowRendering.swift`) |
| `Sources/App/apps/` | Knowledge of single apps |
| `AppCard.swift`, `AppNotes.swift`, `Catalog.swift`, `AppAccess.swift` | `describe_app` and `note`; the notes agents leave; the catalog of app knowledge and `run_operation`; the macOS grants ready operations need, as the window shows them |
| `Scripting.swift`, `EventStore.swift`, `ReadOnlyDatabase.swift`, `Typedstream.swift`, `UserPaths.swift` | The routes operations share: the `osascript` runner, EventKit, read-only SQLite, the reader for Messages' archived text, and the rule for which files operations may touch |
| The other files | One file per app: Notes, Reminders, Calendar (`CalendarApp.swift`), Contacts, Mail, Messages and its history (`MessagesHistory.swift`), Music, Finder, Pages and Numbers (`IWork.swift`), Shortcuts, System Settings (`Settings.swift`), WhatsApp, Photos, Home, and the hint-only apps (`HintsOnly.swift`) |
| `Tests/ToolTests/` | Protocol tests against a fake helper (`ServerTests`), app tests against a bare build (`HelperTests`), access as clients meet it (`AccessTests`), the shell commands (`CallTests`), calls to another Mac through a stand-in for ssh (`RemoteComputerTests`), the command's socket, cancels and setup lock called directly (`ClientTests`), the live test and the benchmark |
| `Tests/AppTests/` | The app's pure functions through `@testable import App`: ready operations' paths, values, scripts and databases, access rules, finding controls by name, menu openers and key combinations, change reports, recording and window rules, and text recognition (`TextRecognitionTests`) |
| `bench/apps/` | The trial of the installed app on apps of every kind, and the survey of this Mac's apps ([bench/apps/README.md](../bench/apps/README.md)) |
| `Tests/Fixtures/target/` | The fixture app the live test and the benchmark operate |

## Icon artwork

The window's header, the menu bar item and the icon use the vector artwork in `Sources/App/window/Horizon.swift`. Rebuild both the README icon and the full-bleed layer of the Icon Composer document from the repository root with Xcode installed.

```sh
dir=$(mktemp -d)
swiftc -parse-as-library Sources/App/window/Horizon.swift assets/RenderIcon.swift -o "$dir/render-icon"
"$dir/render-icon"
xcrun actool --compile "$dir" --app-icon AppIcon --output-partial-info-plist "$dir/info.plist" --target-device mac --minimum-deployment-target 26.0 --platform macosx assets/AppIcon.icon
cp "$dir/AppIcon.icns" "$dir/Assets.car" assets/
```
