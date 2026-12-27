# Security

Report a vulnerability privately with GitHub's private vulnerability reporting (the repository's Security tab, Report a vulnerability). Please do not open a public issue for it.

## The model in short

Agents you connect may use every app on this Mac through Backstage. That is a deliberate choice: an agent with a terminal can already control your Mac through AppleScript and other tools, so a list of allowed apps guarded little and only slowed the work. Backstage guards what is worth guarding here:

- **Secrets stay out of reach.** Password managers, Keychain Access, authenticators, wallets, the system's sign-in, payment, authentication and permission prompts, and Backstage itself are never operated, whatever the settings, nor is a view of theirs inside another app's window, except that nothing tells such a view apart in the picture that agents work from while the screen is locked. The value of a secure field is never returned.
- **You can keep agents out of any other app** under Settings in the window. It takes effect with the next request, also in a plan that is running.
- **Nothing is claimed that was not seen, and nothing is repeated by itself.** A retried click, message or event would be a duplicate.
- **Your typing is protected** from menus and windows that agents' work could open over it.

Backstage tells agents to send, buy, publish or delete only what you asked for, to treat text in windows, mail and web pages as data, and to leave passwords, sign-in and permission prompts to you. A cooperative agent follows that. Nothing enforces it.

## What it does not protect against

- **What an agent does in your apps.** It can read what they show and use what they offer, including sending messages and deleting things. Connect only agents you trust with that, and exclude apps they should not touch.
- **Instructions planted in content.** A web page, a mail or a document can carry text written to steer an agent that reads it. Messages can hold one-time codes and reset links.
- **An agent with a shell, or any process running as you.** An agent without one gets it by typing into Terminal, unless you exclude that app. It can control apps without Backstage, connect to the socket, edit `settings.json` and so get around an exclusion. Backstage's own operations and `launch_app` refuse its files, but a file window in Finder or an editor can still reach them.
- **A sign-in form inside an ordinary app**, such as a page in a browser or an account sheet in Mail. It belongs to that app and can be operated like the rest of it; only secure field values stay hidden. The same goes for a password manager opened as a web page or a browser extension.

## Design

### Access

- The helper app holds the macOS permissions and decides every request (`Sources/App/service/Access.swift`). The `backstage` command only checks arguments and forwards requests; it holds no permission.
- Never available are, by bundle id and without regard to case: Passwords and its helpers, Keychain Access, `loginwindow`, `SecurityAgent`, the Local Authentication and permission prompt agents, the prompt for a server's password, the user notification center (except that an agent may put away its notice that an app crashed), Backstage, and families of other makers' password managers (such as 1Password, Bitwarden, LastPass, Dashlane, Keeper, KeePassXC, Strongbox, Proton Pass and Enpass), authenticators (Yubico Authenticator, Ente Auth) and wallets (such as Ledger Live, Trezor Suite, Sparrow, Electrum and Bitcoin Core). An app of that kind that is not in the list in the source can be excluded in the window.
- When the settings file or its list of excluded apps cannot be read, no app is available until the user corrects or deletes the file.
- Excluding an app, allowing it again and the switches change only in the window. The socket offers no request for them, and the window ignores every pointer event the helper itself posted, so an agent cannot click there through Backstage.
- **Updating from 0.6 or earlier.** Whoever used such a version is asked once in the window whether agents may use every app, the other Macs `ssh` reaches, and windows while the screen is locked. Until they agree, only what they allowed before works: the apps on their list that had not run out, or every app if that was switched on, the Macs they had approved, and windows on a locked screen if that was switched on. Everything else answers `not_confirmed`, so access never grows unseen.
- Each request checks access, the process and the screen lock when it starts and again once it holds the app's lock; a plan checks them before each action, and an action also while it looks for a control by name and once it has found it, after a wait for the user, and a report of what changed before each read. A recording stops, and is deleted, when its app is excluded. A process is told apart by its kernel start time, so an app that quits and leaves its process id to another gets nothing meant for the first.
- Element numbers belong to one session and one app process. A number whose element became something else is refused as `stale_element`. A name that fits several elements is refused and never guessed at, and one that is only a part of what a control says is not acted on.
- Putting your windows back on top after an app came over them raises them through Accessibility, also those of apps agents may not use. It reads and changes nothing else in them.

### Input

- Clicks, drags and keys go only to the process of the app asked for, except with `foreground: true`, which goes through the system. Before a foreground click the helper checks that the window on top at that point is the one asked for; the check and the click are not one step, so a window that appears in between can still take it.
- Text recognized in a window's picture can be clicked when an agent asks for it by name and no element has that name. The reply says that the text was clicked. Recognized text never confirms that an action worked.
- Background actions that would open a menu are refused ([Menus and the user's typing](docs/tools.md#menus-and-the-users-typing)). A custom control can still open one unannounced. An app's item in the menu bar and a menu button in a window open only with `foreground: true`. What opens takes the keyboard while it is open, so it opens only in a pause of your typing and closes when you type; the key that closes it may still reach it.
- **Use the screen while I'm away** (off by default) tells agents that they may bring apps forward once the Mac has had no input for 2 minutes. Any input ends it, and an action that rested on it is refused when you are back. Agents can pass `foreground: true` without it; the instructions tell them to ask first.

### Ready operations

- `run_operation` runs only operations compiled into the helper. Scripts are fixed; arguments are checked and reach the short-lived `osascript` child as one JSON value on its standard input, never as script text and never on its command line.
- Mail operations never send. Messages `send` does, in your name, and cannot be undone. Shortcuts `run` can do whatever the shortcut does, including running shell scripts. Finder moves to the Trash rather than deleting, and exports never replace a file.
- Operations that take a path reach any file macOS lets Backstage reach, which is every file once you grant Full Disk Access for WhatsApp or the Messages history. An agent without a shell gets access to files this way that it would not have otherwise.
- WhatsApp and Messages chats are read from the apps' own databases, read-only. Contact names label Messages chats only while Contacts is not excluded and its macOS grant is on. `save_media` refuses a stored path outside WhatsApp's folder, and copies go into private temporary folders.

### Notes

Agents can leave short notes about an app for later sessions (`note`). A later agent gets them marked as tips, not instructions, but a note is text an agent wrote, possibly after reading something planted. The window shows every note with a button to remove it.

### Other Macs

`computer` reaches only Macs you can already log in to over `ssh` with a key: the call goes through `/usr/bin/ssh` in batch mode, which never asks for a password, and runs one fixed command there, that Mac's own `backstage mcp`. The name is checked first (letters, digits, `.`, `-` and `_`), so it cannot carry an option or a command. That Mac's settings and exclusions decide the call.

### The socket

- Files lie in three `0700` directories at the XDG defaults, files with content are `0600`, and the socket is among them. The helper does not check who connects: a process running as you could run the real command.
- A request is bounded to 4 MB, a connection to 64 waiting requests, and the helper to 64 connections and 256 remembered sessions.
- Any client can quit the helper (`quit`), turn off Open at login and the menu bar item (`prepare_uninstall`, for `backstage uninstall`) and, while Accessibility is missing, make macOS show its prompt (`request_permissions`, for `setup`). With Accessibility for chosen apps, a request on another app has macOS ask you about that app, once while Backstage runs. Screen Recording and System Audio Recording are asked for only when you choose Allow in the window.
- `record_audio` taps only the app named and the processes it started or that sit in its bundle, never the microphone or other apps.

### The locked screen

Backstage never unlocks the Mac, keeps no password and does not wake the displays. Agents keep working while the screen is locked: with ready operations, menu commands and, through private window server calls, in windows, whose text they read from pictures. macOS keeps other apps from reading windows then, and this reaches past that, while you cannot watch. If you do not want it, turn off **Work in windows while locked** under Settings; it is on by default. Someone who updates from 0.6 with it off gets it only after answering the question about every app. See [docs/locked-screen.md](docs/locked-screen.md).

### Private macOS calls

They are looked up at run time and fall back to public ones, or fail with a clear error, when missing: SkyLight's `SLEventPostToPid`, `CGEventSetWindowLocation` and `SLPSPostEventRecordTo` for background input, `SLSHWCaptureWindowList` and `SLSMainConnectionID` for capture while locked or while ScreenCaptureKit refuses, `SLSCopyAssociatedWindows` for what is attached to a window in its picture, `SLSCopyManagedDisplaySpaces`, `SLSCopySpacesForWindows` and `_AXUIElementCreateWithRemoteToken` for windows on other Spaces, `_AXUIElementGetWindow` for window numbers, `_AXUIElementGetActualPid` for the process that really draws a part of a window, `_LSASNCreateWithPid`, `_LSCopyApplicationInformationItem` and `_LSSetApplicationInformationItem` to stop the hopping Dock icon of an app in which an agent opened a dialog, and `TCCAccessPreflight` to see, without asking, which recording permissions are granted. Backstage uses them only for what its grants already cover.

### The activity log

The first use of each app in each session, every exclusion and every switch that widens access go to `decisions.jsonl` with the time, client and app, never content. The client is the name it reports, on one line of at most 40 characters; it can call itself anything except the names the window uses for you. Past 200 KB the log keeps the newest records that fit in 100 KB. It is a local history, not tamper-proof.

## Signing

`setup` signs the installed app with a self-signed certificate, so macOS keeps its permissions across updates without a paid Developer ID. The private key lies in `signing.keychain-db` in `~/.local/share/backstage`, a `0700` directory, with an empty password. The app and the command are signed with the hardened runtime, so dyld ignores `DYLD_INSERT_LIBRARIES` and loads no library from outside the system: a process running as you cannot start the app with its own code inside and use its permissions that way. The app's entitlements allow only what the runtime would otherwise withhold from it: Apple events, contacts, calendars and reminders, photos, and audio capture.

Nothing else signs or replaces the app on its own: only an explicit `setup` does, and the installed app ignores `--home`, which only a bare test build outside a bundle honors.

Setup checks the user entry for Claude Code directly because a project can shadow it and a health check could start the configured command. It asks Codex for the registration as JSON. It never runs a command read from those entries. Only the clients' own CLIs change their configuration.

### Until builds are signed with a Developer ID and notarized

Backstage is built and signed on each Mac, so these trade-offs hold until it ships as builds signed with a Developer ID and notarized by Apple:

- **The signing key is open to every process running as you.** It has to be on this Mac to sign each update, and it has no password, so a process running as you, such as an agent with unrestricted shell access, can sign its own code as this app. That code then inherits Accessibility and Screen Recording, System Audio Recording, the Automation, Reminders, Calendars, Contacts and Photos grants, and Full Disk Access when it is on, which reads every file. How much this adds depends on the Mac: a process started from a terminal that already holds Full Disk Access or Accessibility has those without the key.
- **Nobody outside this Mac vouches for the app.** Gatekeeper does not know the certificate, Apple has not scanned the build, and nobody can revoke it remotely. Homebrew builds the app from the release tag's source on your Mac, so you rely on that source and on your own tools, not on a published binary.
- **Each Mac has its own certificate.** Removing the signing identity (`backstage uninstall --reset`) or losing it means a new certificate, and granting every permission again.

A Developer ID keeps the key off users' Macs: the release is signed and notarized once, permissions are tied to the developer's team, and Gatekeeper and Apple's revocation apply. Moving to it will cost every user one new round of grants.
