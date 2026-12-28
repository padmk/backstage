# Working while the screen is locked

When the Mac's screen is locked, macOS hides app windows from the interfaces Backstage normally uses. Backstage keeps doing what still works and says plainly what does not. It never unlocks the Mac, never asks for or stores the user's password, and never wakes the displays.

This page covers what changes when the screen locks, why, what Backstage does about it, and **Work in windows while locked**, on by default: how it works, what it costs and where it stops.

Unless they say otherwise, the measurements here are from 5 November 2026, on macOS 27.2 on an Apple M4 Pro, with the screen locked and both displays asleep. They came from probes run while locked and from the MCP server itself, against the Test Fixture app (`Tests/Fixtures/target`), TextEdit, Notes and the apps with ready operations.

## In short

| What an agent asks for | Screen locked | With Work in windows while locked turned off |
|---|---|---|
| Ready operations (`run_operation`) | Work | Work |
| `list_apps`, `describe_app`, `launch_app`, `note` | Work; `list_apps` reports `screen_locked: true` | Same |
| `press` with `menu` or `shortcut` | Works in the app's main window, and reports what changed in the windows; with `window` it is refused, since which one is the main one cannot be told | Works, except with `window` |
| `get_window_state` with `menu_bar` or `menu_extras`, or with `root` inside a menu; `press` on a menu item's number | Works | Works |
| `set_window` with `state` (hide, show the app) | Works | Works |
| `get_window_state` of a window | The text in its picture, each line with its point | `screen_locked` |
| `press`, `click_at` and `scroll` with `name` (and `near`), `click_at` with `x` and `y`, `drag` between names or points | Work, and report what changed | `screen_locked` |
| `press_key`, `type_text` without a target | Work, and report what changed | `screen_locked` |
| `wait_for` without `role` or `root`, `screenshot` | Work | `screen_locked` |
| `run_actions` with any of these | Works | The steps that work alone |
| Anything with an element number, `role` or `foreground: true`; `set_value`, `select_text`, `read_text`, `type_text` with a target, `set_window` otherwise, `close` | `screen_locked` | `screen_locked` |
| `list_windows` | Window server data only, without titles or states | Same |
| `record_audio` | Records; its `press` only on a menu item | Same |

An app that is hidden, as one Backstage started is, has no windows on the screen to take a picture of. While the screen is locked it is shown for as long as a request works in it, which no one sees, and hidden again afterwards, or at the next step once you unlock it (`set_window` with `state: "shown"` keeps it shown) (checked on macOS 27.3.1 with the fixture started while locked: press, click, typing, a plan and a sheet).

A refused request changes nothing. The `screen_locked` message names what still works, so an agent can switch routes at once instead of retrying.

## What macOS does to windows while the screen is locked

Measured per interface:

| Interface | While locked |
|---|---|
| Lock state | `CGSessionCopyCurrentDictionary()` reports `CGSSessionScreenIsLocked = 1`; the front app is `com.apple.loginwindow` |
| Window server list (`CGWindowListCopyWindowInfo` with `optionAll`) | Still lists every window with its number, title, bounds, layer and on-screen flag |
| Accessibility: `AXWindows`, `AXFocusedWindow`, `AXMainWindow` | Return the application element itself in place of each window (one entry per window), or nothing for an app whose windows were not on screen |
| Accessibility: `AXChildren` of the app | The app element repeated once per window, then the menu bar |
| Accessibility: the menu bar (`AXMenuBar`, `AXExtrasMenuBar`) | Complete: every menu and item, with titles and enabled state |
| Accessibility: `AXPress` on a menu item | Works: TextEdit's File > New opened a new document |
| Accessibility: hit testing (`AXUIElementCopyElementAtPosition`) | System-wide fails (-25200); on the app it returns the app |
| Accessibility: window elements built from a remote token (`_AXUIElementCreateWithRemoteToken`, element ids 0 to 3000) | Only the menu bar and menus; no window |
| ScreenCaptureKit (`SCShareableContent`) | Lists the windows but no display |
| ScreenCaptureKit capture (`SCScreenshotManager`) | Fails with error -3811, "Failed to start stream due to audio/video capture failure" |
| SkyLight capture (`SLSHWCaptureWindowList`, private) | Returns the window's current pixels; the image showed a counter that changed after the lock |
| Pointer events posted to the app's process, addressed to a window | Reach the window: the fixture logged a button press, a click in a view without accessibility and a click into a text field |
| Key events posted to the app's process | Reach the focused element: the fixture logged a key in a custom view and typed text in a field |
| Apple events, EventKit, Contacts framework, `shortcuts` | Work |
| Displays and idle time | Stay asleep through all of the above; the system's HID idle time kept counting, so nothing counted as user activity |

The pattern is deliberate on Apple's part: the interfaces that tell other processes *what is in a window* (Accessibility below the menu bar, ScreenCaptureKit) stop answering, while the window server itself keeps the windows, keeps drawing them and keeps routing events to them. The apps keep running. Nothing in the public API documents this; it is what the probes showed on this macOS version, and it can change with any update.

Two findings correct earlier assumptions:

- The window server does not hide windows. An earlier note said it lists none while locked; that came from a query for on-screen windows only. With `optionAll` they are all there.
- Notes and Music showed no `AXWindows` at all while TextEdit, Home, Brave and the fixture showed the app element in their place. Notes' and Music's windows were not on screen when the screen locked, so this may come from their Space rather than from the lock.

## What Backstage does while the screen is locked

### Reporting the lock

`list_apps` (both forms) and the helper's `status` carry `screen_locked`, and while locked `list_apps` also carries `windows_while_locked`, the user's setting below. The MCP server instructions tell agents what works then, and `screen_locked` never to try to unlock the Mac. The lock is read on every request, so an agent never works from a stale answer: a request that started before the lock is checked again once it holds the app's lock.

### Ready operations

Ready operations go through each app's scripting dictionary, EventKit, the Contacts framework, PhotoKit, the `shortcuts` command or an app's own database read-only, none of which needs a window. Measured while locked through the MCP server: Notes `list_folders` and `search`, Reminders `list_lists` and `list`, Calendar `list_calendars`, Contacts `search`, Mail `list_mailboxes`, Messages `list_chats`, Music `now_playing` and `list_playlists`, Finder `selection` and `front_folder`, System Settings `get_appearance`, `get_volume` and `set_volume`, and Shortcuts `list`. The other operations use the same routes and are expected to work, though they are not measured while locked: among them WhatsApp's operations, Messages `read_chat` and `save_attachment` from its history, and Photos' operations. The exceptions:

- **Messages `send`** sends, but confirms the message by reading the chat list in Messages' window, which cannot be read while locked. It then returns `verified: false` with a `check` that says so and tells the agent not to send again. Sending a message twice cannot be undone, so the agent must wait for the user rather than retry.
- **System Settings `open_pane`** confirms the pane by the window's title, which cannot be read while locked, so expect `verified: false` with a `check` (not measured).
- **Shortcuts `run`** should work for shortcuts that need no input and show nothing (not measured). One that asks a question or shows a result waits for an answer no one can give, until its timeout.
- **A first macOS prompt cannot be answered while locked.** Operations never show one during a task anyway: a grant macOS has not asked about fails with `permission_missing`, as when unlocked.

### The menu bar

The menu bar is the one part of an app's accessibility tree that stays whole while locked, and its commands work. So `get_window_state` with `menu_bar: true` (or `menu_extras: true` for the app's status items) runs as usual, and so does `press` on a leaf menu item, alone or in a `run_actions`. Only leaf items can be pressed; opening a status item (`foreground: true`) is refused with `screen_locked`. Right-click, Control-click and Control-Return are refused even with Windows while locked on. A coordinate click cannot check the control under it while locked. The reply reports what changed in the menu bar: after File > New in TextEdit it showed the new document in the Window menu.

The helper decides this per element: it looks up the element number in the session's table and allows it only when its role is a menu bar, menu bar item, menu or menu item. In a `run_actions` each step meets the same check when its turn comes, and the plan stops at the first one the lock blocks.

While locked, the header of a read lists the app's windows from the window server, numbered as `screenshot` and `click_at` take them, and adds `screen=locked`:

```text
app="Test Fixture" windows=[0:"Fixture Other" 1:"Fixture Main"] screen=locked
```

Menu commands that act on the current document (Save, Duplicate) need a key window inside the app, locked or not, and get one; see [What works in the background](architecture.md#what-works-in-the-background).

### Window requests

A window has no elements to read while locked, so Backstage works from its picture; see below. What needs an element stops with `screen_locked`: acting on an element number read before the lock would act on something the agent can no longer see or check. An element number from before the lock is not used for anything but menu items.

## Windows while locked

An agent works on windows the way a person works from a picture of the screen. The setting is **Work in windows while locked**.

### How it works

| Request | Route while locked |
|---|---|
| `screenshot` | The window is picked from the window server's list of the app's ordinary windows (layer 0) that are on screen, front to back, by number or title. `SLSHWCaptureWindowList` captures it at full resolution, and the helper scales the image to one pixel per window point, so its coordinates work with `click_at`, as unlocked. `text: true` recognizes the text in that image ([Tools](tools.md#reading)) |
| `get_window_state` | The same picture, with the text recognized on this Mac by Vision. Each line comes with the point in its middle: `"Load Later" 57,420` |
| `name` in `press`, `click_at`, `scroll` and `drag` | The line that says exactly that, in the window asked for or in the app's first five windows, looked for until it is there (3 s by default); the windows behind the front one are searched once that time is over. Several are `ambiguous`, listed with their points; `near` picks the one in the same row as that text and never one in another row. A line that says more, such as Don't Save for Save, is only listed as close |
| A click, drag or scroll | Posted to the app's process and addressed to the window number and point, the background route used when unlocked. The app is told it is active for as long as a click takes, since many views ignore the first click otherwise; macOS's own idea of the front app does not change. A sheet is drawn through a larger glass window centered on it, while the sheet itself is listed as not on screen; the click goes to the sheet |
| `press_key` | A menu command's shortcut runs that command; other keys go as key events to whatever element has focus. |
| `type_text` | Each character as key events to the focused element; line breaks, tabs and other control characters are refused, as when unlocked. `window` is refused, since nothing tells which window has the focus: click the field first. |
| `wait_for` | Looks at the pictures again and again, 0.25 s after it is done with the last ones. Text in a window behind the front one counts at once when that window or the text is new or the last action worked there, and otherwise is only mentioned when the time is up, as when unlocked. What counts as missing, with `gone` or before it is new, has to be missing twice in a row, since recognition can miss a line once |

For Chromium and Electron apps a click first makes the target window key inside the app, as when unlocked, because they take input only in their key window; keys then go to that window, so click before typing. Nothing activates the app, moves the cursor or touches the lock screen.

**What changed.** Before an action the helper captures the app's windows, and afterwards again until they stay the same for a moment. Where the pictures differ it recognizes the text of both, and `state` reports the lines that came (`added`, with points), those that went (`removed`), a `new_window` and `windows` when they are others than before. When nothing differs, `changed` is false; when a window could be captured only before or only after, or the screen was unlocked meanwhile, `state` is `unknown`; when a window looks different but says the same, as with a check mark or a moved slider, `state` is `unknown` and says so.

The sequence measured on the fixture on 22 December 2026 with the installed app, on macOS 27.2 with the screen locked and both displays asleep, and confirmed by the fixture's log:

```text
press       name=Press Me                              → added: "presses: 1" 43,85
run_actions press Load Later, press Take Result        → waits 1.5 s for the button and presses it
run_actions click_at Plain, type_text Warsaw, wait_for → added: "Warsaw" 42,112   removed: "Plain"
scroll      name=line 3 direction=down                 → added: "line 8" … "line 13"
press       name=Open Sheet, press name=Close Sheet    → new_window "Fixture Sheet", then gone; 10 of 10 times
```

Right before each action, and before each picture of the report, the helper checks again that the screen is still locked, the app still allowed and its process the same. A user who comes back while an agent looks for a button gets the app as it was.

A sign-in view that macOS puts inside an app's own window looks like any other part of it in the picture. Unlocked, Accessibility tells which process it belongs to and Backstage refuses it; locked, nothing does.

### Why it is built this way

Unlocked, Backstage prefers accessibility: it reads elements, acts on them by number, and confirms each action by reading the window again. While locked, accessibility has nothing below the menu bar. What remains is what the window server still does: list windows, draw them and route events to them.

- **The window server list instead of accessibility** to find windows, because it is the one source that still knows their numbers, titles and bounds.
- **`SLSHWCaptureWindowList` instead of ScreenCaptureKit**, because ScreenCaptureKit has no display to capture from while locked. The SkyLight call captures a window by number without a display. It is private, so it is looked up at run time; on a macOS without it, requests fail with `action_failed` instead of crashing.
- **The existing background input route.** It addresses events to the app's process and window, never to the system's event stream, so they cannot reach the lock screen or another app.
- **No mixing with element requests.** Element numbers are refused while locked except for menu items, so an agent cannot act on a stale reading of a window it cannot see.

### What it costs

- **Recognized text is less certain than an element.** Vision misreads some characters (`presses: O` for `presses: 0`), and a control without text, such as an icon or a slider, has no name; take a `screenshot` and use its point.
- **A field cannot be found by its label.** `type_text` and `set_value` with `name` are refused: click the field, then type.
- **Private API.** The capture call and the event routing rely on undocumented window server behavior. A macOS update can change or remove either, and Apple can decide that a locked screen should hide windows from them too.
- **It reaches past a protection macOS applies on purpose.** Apple stops Accessibility and ScreenCaptureKit while locked; this reads and operates windows anyway. It does not weaken the lock against a person at the keyboard: nothing here shows on screen, unlocks the Mac or wakes it. Turning it on or off is recorded in the Activity tab.
- **The user cannot watch.** Unlocked, a person at the Mac can see what an agent does and stop it. Locked, they cannot.

### Limits

- **An alert that opens while the screen is locked, other than as a sheet, waits for the user.** macOS does not draw it while the displays sleep: measured, its window stayed at 4×4 points and transparent, so there is nothing to read or press. The reply shows a `new_window` without text. A sheet is drawn and works.
- **Only windows that are on screen.** A window that was minimized or on another Space when the screen locked is not in the list.
- **A Chromium browser window opened while locked stays blank.** Chrome for Testing 159, started on a locked screen, never painted its page, so nothing in it could be read or pressed (macOS 27.3.1, 28 December 2026). A window that was open before the lock is read as usual, and an Electron app started while locked works.
- **A checkbox or radio button is read with its mark**, as "• Agree • Option A", so its name alone may not be found. Click at the point the reply gives.
- **The window number can change.** It is the window server's front-to-back order, so prefer the title.
- **No view of what a click opens.** The menu check that needs elements is out of reach, so right-click and Control-click are refused.
- **Same access.** It applies to the apps agents may use and nothing else. Excluded apps, Passwords, Keychain Access, other password managers, authenticators and wallets, the system's login and authentication prompts and Backstage itself stay unavailable.

### Turning it off

Under Settings > When you are not at the Mac, switch off **Work in windows while locked**. The setting is stored as `worksInWindowsWhileLocked` in `~/.config/backstage/settings.json` and applies to the next request. The switch changes only in the window, though a process that can write files can edit the setting ([SECURITY.md](../SECURITY.md#what-it-does-not-protect-against)).

## What Backstage does not do

- **Unlock the Mac.** Unlocking needs the user's password or Touch ID. Backstage does not keep, ask for or type either, and the server instructions tell agents never to try: a password an agent can type is a password it can leak.
- **Wake the displays.** Nothing allowed while locked posts to the system's event stream (which would reach the lock screen) or asserts user activity; `click_at` with `foreground: true`, the one tool that posts there, is refused while locked.
- **Wait for unlock.** A refused request returns at once. A queue that runs requests on unlock would act at a moment the user did not choose.

## Measuring it yourself

The live test (`make live`) covers these routes with a development build started with `--locked`, which acts as on a locked screen; only a build outside the app bundle takes that argument. What macOS itself does while locked needs the real thing. To repeat the locked measurements, start the fixture app (`Tests/Fixtures/target`, built as the live test builds it), start a script that waits until `CGSessionCopyCurrentDictionary()` reports `CGSSessionScreenIsLocked` and then calls the installed server over stdio, and lock the screen (Control-Command-Q). Read the fixture's log to see which events arrived; it records `press`, `raw_click`, `raw_key` and `text` events with `active: false` while the app stays in the background.

## Open questions

- An Apple event to TextEdit (`count documents`) timed out while locked when sent from a terminal, while Notes answered. A pending Automation prompt for the terminal, which cannot show while locked, would explain it; not checked yet.
- Whether apps whose windows were on another Space when the screen locked can be listed and captured.
