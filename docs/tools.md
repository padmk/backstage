# Tools

Backstage serves 24 MCP tools over stdio. This page lists each one with its arguments and defaults, what an action replies, and every error code an agent can get. The tool definitions live in `Sources/Tool/Tools.swift`; the server checks every call against them before it reaches an app.

## Using them well

If you are an agent asked to install Backstage: follow [Install](install.md). It needs the user at the keyboard once, to enable Accessibility in System Settings and to choose apps on the Apps tab; say so, and do not try to grant permissions or change the app list yourself.

If you are an agent using Backstage, this is the shortest path to doing it well:

1. **Check access first.** Call `list_apps` (with `app` for one that is not running). Use an app only when its `access` is `allowed`, by any route, including osascript and other tools. If it is not, tell the user which app to add on the Apps tab and carry on with the rest.
2. **Prefer ready operations, then menu commands.** Call `list_operations` with the app. If an operation fits, `run_operation` is faster than the window, works in the background and checks its own result. Otherwise `list_menu_commands` (with `query`) shows what the app can do; `run_menu_command` runs it.
3. **Read, act by number, check `state`.** `get_window_state`, then `press`, `set_value`, `type_text` or `select_text` with the element number. Read `state` in the reply: it lists what changed. `verified: false` or `state.unknown` means look again before going on.
4. **Use pixels only when there are no elements.** For web content, canvases, remote desktops and other custom views, `screenshot` then `click_at` with window coordinates. `screenshot` with `text: true` also lists the text it recognizes in the image, with each line's frame in the same coordinates:

   ```json
   { "width": 900, "height": 600, "png_base64": "…", "title": "Board",
     "text": [ { "text": "Sprint 12", "confidence": 1, "frame": [24, 18, 96, 20] },
               { "text": "Add card", "confidence": 0.98, "frame": [40, 520, 70, 16] } ] }
   ```

   A click at the middle of a frame (`x` + `width` / 2, `y` + `height` / 2) lands on that text. Recognized text can be misread and is only an observation: check the effect with another screenshot.
5. **Wait instead of polling.** After an action that takes time, `wait_for` the text that shows when it is done (or `gone: true` for a progress bar).
6. **Never retry a change blindly.** `outcome_unknown` means it may have happened: read the state first. Messages `send` cannot be undone.
7. **Keep menus off the screen.** [Choose the final item directly](#choosing-a-menu-item). Opening a menu can interrupt typing in another app. Avoid actions that show popovers or palettes over the user's work.
8. **Start apps with `launch_app`,** not `open` in a shell, which brings the app forward and takes the user's focus.
9. **On a locked screen** (`screen_locked` in `list_apps`), use ready operations and the menu bar; never try to unlock the Mac. See [Working while the screen is locked](locked-screen.md).

The server repeats the essentials in its MCP instructions, so a client that loads them gets the same rules.

## Common arguments

- `app`: the app's name, bundle id or process id. `list_apps`, `launch_app`, `list_operations` and `run_operation` take a name or bundle id only; `launch_app` never takes a path.
- `window`: the window index shown on the first line of `get_window_state`, from 0; default the first window.
- `computer`: another of the user's Macs, by the name `ssh` reaches it under (a host name or a `Host` alias in `~/.ssh/config`), taken by every tool. The Mac has to be on this Mac's list of other Macs (the Apps tab in the Backstage window), by the same name, letter case included; otherwise the call is refused with `computer_not_approved` before anything reaches it, and the request waits in the window for the user. The call runs there: the command opens `ssh <computer>` in batch mode, runs that Mac's installed `backstage mcp` and passes the call on without `computer`, so that Mac's app list, settings and checks decide it, and file paths in arguments and replies are on that Mac. One connection per Mac stays open for the session, so element numbers from its reads stay valid; when it drops, when that Mac gives no answer 30 s past its own deadline (the call answers `timeout` and the connection is closed, so other calls still running there answer `outcome_unknown`), or the session moves to a new build, the next call opens a new one, a new session there that numbers its elements from a range of its own, so a number read before names no element there (an older Backstage there numbers them anew), and its reply starts with a note saying so: read the window state again before using a number. That Mac needs Backstage installed and an SSH login with a key that asks for no password. A name with characters other than letters, digits, `.`, `-` and `_` is refused, and `run_actions` takes `computer` once, not in its steps.
- `element`: an element number from `get_window_state`. Numbers belong to one session and one app process and stay valid across reads in that session; a number read before the app quit answers `unknown_element` in its new process, also when that has the same process id. A new session numbers elements anew. Each new connection of a session, as after the helper restarted, and each move to a new build after an update gets numbers from a range of its own, so older numbers fail with `unknown_element` instead of naming another element; a helper that kept the session keeps its numbering.

## The tools

Arguments in the second column are optional unless marked required.

Each tool tells MCP clients what it may do, so a client can decide what to allow without asking: the tools that only read (`list_apps`, `list_operations`, `get_window_state`, `read_text`, `screenshot`, `list_windows`, `list_menu_commands`, `wait_for`) are marked read-only; those that send input or run what an app offers (`press`, `set_value`, `type_text`, `press_key`, `drag`, `click_at`, `run_actions`, `run_operation`, `run_menu_command`, `close`) are marked destructive, since they can replace or delete what an app holds; `launch_app`, `select_text`, `scroll`, `set_window`, `set_app_state` and `record_audio` change only what is shown or started.

### Apps and ready operations

| Tool | Arguments | What it does |
|---|---|---|
| `list_apps` | `app` | Lists running apps with `access` for each: `allowed`, `not_approved` (not on the user's list) or `never_available`. With `app`, that one app, running or only installed, without starting it; the bundle id of a never-available app answers `never_available` even when this Mac does not have it. Also reports `every_app`, `screen_locked` and `windows_while_locked` (the user's setting). Being listed does not allow an app |
| `launch_app` | `app` (required, name or bundle id), `files` (1 to 20 absolute paths) | Starts an app in the background, giving the focus back if it takes it while starting; an app that is already running and gets no files is left as it is. With `files`, hands the app files to open: the user's own reachable files, or copies Backstage made, such as `record_audio`'s recordings. Needs the app on the list |
| `list_operations` | `app` | Without `app`, every app with ready operations or hints, with a summary each. With `app`, its operations and their arguments, hints and pitfalls. Needs no approval: it is static knowledge and touches no app |
| `run_operation` | `app`, `operation` (both required), `arguments` (object) | Runs one ready operation through the app's own automation surface, in the background. The reply carries the result and, for a change, `verified`. The helper checks the arguments and names the whole argument list when one is wrong |

The apps with ready operations and the operations themselves are in [App knowledge](app-knowledge.md#operations).

### Reading

| Tool | Arguments | What it does |
|---|---|---|
| `get_window_state` | `app` (required), `window`, `full`, `screenshot`, `menu_bar`, `menu_extras`, `root` (element), `max_elements` (1 to 5000, default 800) | Reads a window, the menu bar (`menu_bar`), the app's items on the right of the menu bar (`menu_extras`) or one element's subtree (`root`) as numbered lines with role, labels, value and actions. The first line lists the app's windows, and the app's hints and pitfalls follow it. Reading the same place again returns only what changed since the last read or action there, or the whole tree when lines changed places; `full: true` returns everything. `screenshot: true` adds a PNG of the window (needs Screen Recording). A read cut at `max_elements`, at the time limit, below 60 levels, where the app did not give an element's children, or after the session used up its element numbers is partial, says why, and an action after it cannot report what changed; read less, or deeper, with `root` |
| `read_text` | `app`, `element` (both required), `start` (from 0), `length` (1 to 50,000, default all up to 50,000) | Reads the full text of an element, or part of it, where the tree cuts a long value or label (marked `length=` or `label_length=`). An element without a text value gives its label, and `source` says which. Positions count UTF-16 units, like `select_text`; the reply gives the total and whether more follows |
| `screenshot` | `app` (required), `window`, `text` (default false) | Captures a window as a PNG, one image pixel per window point, so its coordinates work with `click_at`. The window is found by its window number, or by its frame and title where that number cannot be read; a tie is `window_not_found`, never another window. Needs Screen Recording, which is optional: without it the reply is `permission_missing` and the Backstage window shows the user a button to allow it. With `text: true` the reply also has `text`: the lines Apple's Vision framework recognizes in the image on this Mac, each with `text`, `confidence` (0 to 1) and `frame` as `[x, y, width, height]` in window points from the window's top left, top to bottom and left to right, at most 200, with `text_truncated: true` when cut. When recognition fails or runs out of time, the image still comes back, with `text_error` (a code and a message) instead of `text`. The first recognition after the helper starts loads Vision's models and can take about 15 seconds; later ones take a fraction of a second. Recognized text can be wrong; nothing clicks by it, and it is not part of change reports, element numbers or `wait_for`, so a change in it does not prove that an action worked. `get_window_state` with `screenshot: true` does not recognize text |

### Acting on elements and points

| Tool | Arguments | What it does |
|---|---|---|
| `press` | `app`, `element` (both required), `action` (an action the element lists, such as `Confirm`, default press) | Presses an element in the background or runs a listed action. Known menu openers return `menu_requires_user`. A list row without actions, or the text in one, is selected |
| `set_value` | `app`, `element`, `value` (all required), `foreground` (optional) | Replaces an editable value or selects an exposed pop-up item by exact title. Opening a native pop-up requires consent and `foreground: true` |
| `type_text` | `app`, `text` (both required, up to 100,000 characters), `element` | Inserts text at an element, or without one sends it as keys to the app's focused element. Line breaks and tabs need an element that takes text directly; otherwise send them with `press_key`. Nothing is typed if the element cannot take it |
| `select_text` | `app`, `element`, `text` (all required), `prefix`, `suffix`, `place` (`select`, `before` or `after`; default `select`) | Selects text in a field or document by what it says, or puts the cursor just before or after it, so `type_text` replaces or inserts exactly there. When the text occurs more than once, `prefix` or `suffix` picks one occurrence |
| `press_key` | `app`, `key` (both required), such as `return` or `cmd+s` | Sends a key or combination to the app in the background. A native view receives it once it has focus, so click the view with `click_at` first; prefer pressing the menu item where there is one. See [Keys and shortcuts](#keys-and-shortcuts) for what is refused |
| `scroll` | `app`, `element`, `direction` (`up`, `down`, `left`, `right`; all required), `pages` (1 to 20, default 1) | Scrolls the area containing an element by `pages`: by moving its scroll bar by the visible share of the content, so one page is about one screenful, or through the area's own page actions where it has no scroll bar. When neither is known, a vertical scroll posts a wheel event (`verified: false`) and a horizontal one fails with `action_failed`. A scroll bar's value is read back for `verified`; one already at its end says so in `note`. Page actions are `verified: false`, and a page refused after earlier ones went through is `outcome_unknown` |
| `drag` | `app` (required), `window`, `from_element` or `from_x` and `from_y`, `to_element` or `to_x` and `to_y` | Drags from one place to another in the background, without moving the cursor: a slider's knob, an item onto a target, a selection. Each end is an element's center or a point in window coordinates |
| `click_at` | `app` (required), `element` or `x` and `y`, `window`, `count` (1 to 3, default 1), `button` (`left`, `right`, `middle`; default left), `modifiers` (`cmd`, `shift`, `alt`, `ctrl`), `foreground` | Clicks a point in window coordinates or an element's center. Background clicks leave the pointer in place and refuse right-click, Control-click and known menu openers. `foreground: true` raises the window and moves the cursor. Use it only with explicit consent to interrupt the user's work |
| `run_actions` | `app`, `steps` (both required, 1 to 20) | Runs up to 20 steps in one app in order and reports the combined change once. Each step is `{"tool": ..., ...}` with one of `press`, `set_value`, `type_text`, `select_text`, `press_key`, `scroll`, `drag` or `click_at` and that tool's arguments without `app`. Every step's tool name and arguments are checked before the first step runs, and before each later step the list, the app, the screen lock and `user_active` are checked again. Steps stop at the first that fails or may have worked (`failed` names it); a step that was delivered but cannot be confirmed (`verified: false`) does not stop the others. The focus goes back to the user's app after the last step (`focus_returned`). Elements a step makes appear have no number yet |

For a single left click at coordinates without modifiers, Backstage can send one press and release with a click count of zero. This lets some AppKit views receive the pair when they would otherwise discard the first click. It applies only below the top 32 points of a numbered window in an inactive, non-Chromium app when Accessibility exposes only the window frame. Views that require a click count of one may ignore it. Check the result before taking another action. Backstage never retries the click automatically.

For a recognized JUCE view in that case, Backstage checks which window would receive the point. If it is covered, Backstage looks for a temporary position on a connected display away from the pointer. The window may briefly become visible. Backstage keeps its size and stacking order, checks the same window and point again, and restores the position even on cancellation unless the window changed. If no suitable position is found, the click is refused. It never switches to foreground input automatically.

### Windows

| Tool | Arguments | What it does |
|---|---|---|
| `list_windows` | `app` (only this app's windows) | Lists windows across apps and displays: id, app, bundle id, `access`, frame (global points, origin at the top left of the main display), display, front-to-back index, on screen, and Space (`current`, `other`, `unknown`). For apps on the user's list it adds the title, the window index, minimized, full screen, modal, movable and resizable. Displays come with their frame and visible area (without the menu bar and the Dock), and the reply names the front app |
| `set_window` | `app` (required), `id` or `window`, exactly one of `frame` (`{x, y, width, height}` in points, each within ±1,000,000), `layout`, `minimized`, `fullscreen`; `display` (with `layout`: a display id, `next` or `previous`), `foreground` | Changes one window in one way. `layout` is `maximize`, `center`, a half (`left_half`, `right_half`, `top_half`, `bottom_half`), a quarter (`top_left`, `top_right`, `bottom_left`, `bottom_right`) or a third (`left_third`, `center_third`, `right_third`, `left_two_thirds`, `right_two_thirds`) of a display's visible area. The reply reads the frame or state back: `verified` within 2 points, `adjusted` when the app kept it within its own limits or the window refused part of the change. A change the window refused while nothing moved fails with the Accessibility error, and a minimized or full-screen state that cannot be read back is `outcome_unknown`. Bringing a window back from the Dock or into full screen needs `foreground: true`. Windows on another Space cannot be changed |
| `set_app_state` | `app`, `state` (`hidden` or `shown`; both required) | Hides an app's windows, or shows them again without bringing the app forward |
| `close` | `app` (required), `id` or `window`, `quit` | Closes a window through its close button, or quits the app (`quit: true`) as if the user chose Quit. A window counts as closed once the window server or the app no longer lists it, or once it was drawn and no longer is while not minimized, as with apps that keep a closed window hidden, such as Music. Nothing is forced: when the app asks about unsaved work, or the window stays, the reply is `outcome_unknown` |

### Menus

| Tool | Arguments | What it does |
|---|---|---|
| `list_menu_commands` | `app` (required), `query`, `enabled_only`, `max` (1 to 2000, default 300) | Lists the app's menu commands with their path (`File > Export…`), keyboard shortcut, enabled state and element number, without opening a menu. `query` keeps commands whose path or shortcut contains it. The Apple, Services and Share menus are left out. A menu title read error marks the list `truncated` |
| `run_menu_command` | `app` (required), `command` (a path separated by `>`, or the last title alone when it is unique) or `shortcut` (such as `cmd+shift+s`) | Runs one menu command in the background, without opening the menu or typing the keys. A path that starts with its menu (`File > Export…`) reads only that menu. A disabled or ambiguous command is refused, with the matches. An incomplete menu read or a failed shortcut read when matching by shortcut returns `timeout` without running anything. Try the full path from its menu. A toggle is verified by its checkmark |

Commands that act on the current document (Save, Duplicate) are disabled while the app is in the background, because it has no key window.

### Choosing a menu item

For an app with a `Settings` submenu, use the full path, for example `Logic Pro > Settings > Audio…`. The app's own audio settings and the open project's audio settings have separate commands.

1. Look for a ready operation or search `list_menu_commands` with `query`. Pass the exact enabled path to `run_menu_command`. This presses the command without displaying the menu or typing its shortcut.
2. For a control inside a window, read `get_window_state` with its element number as `root`. If the app already exposes the desired enabled `MenuItem` without a submenu, use `press` on that item. Check `state` and read the value back. A partial read cannot establish that an item is missing.
3. For a native `PopUpButton`, use `set_value` with the exact title in the background first. Backstage writes an editable value or selects a unique, enabled item in an already exposed attached menu and checks the value. If the menu is only populated when opened, `menu_requires_user` means no choice was sent. With explicit consent to interrupt, use `set_value` with `foreground: true`. The app comes forward, opens the control and selects the item. On failure Backstage tries to dismiss the identified menu it opened. Check the state on any uncertain outcome.
4. For other visible-only choices, ask the user to select the item. Do not retry with coordinates or keys.

Within the user's authorization, operate ordinary buttons, checkboxes, settings and file dialogs by element number. An expanded or collapsed state, a group of labels or an adjacent menu button does not identify a menu. A declared dialog can open a file chooser. If the button lists no action, use `press` without `action` to allow a selection or click fallback. Naming `Press` explicitly requires the app to offer that action. Check the new window and its owner before continuing. Leave sign-in, secrets and permission grants to the user.

`ShowMenu` and `AXShowMenu` request a visible menu. Backstage omits them from reads and refuses both. Background activation also stops at menu bars and headings, menus, submenu parents, pop-up buttons, menu buttons, combo boxes and buttons with a declared menu or attached menu. This includes the default press and its click fallback. `AXCancel` can still dismiss an allowed menu. Right-click, Control-click and Control-Return are refused in the background. Return and Space check the selected menu item or focused menu control. A focused combo box is not one: there they commit the text and type a space, while a press or click on it is still refused.

Custom controls can look like ordinary buttons, a coordinate can lack a readable target, and commands and app-specific shortcuts can display their own UI. An app can also reorder its windows after a click while another app stays active. Prefer direct commands and value changes when available. Restoring focus does not recover intercepted typing.

### Keys and shortcuts

`press_key`'s `key` and `run_menu_command`'s `shortcut` name modifiers as `cmd` (also `command` or `super`), `alt` (`option`), `ctrl` (`control`) and `shift`, joined with `+`. A trailing `+` is the plus key (`cmd++`). Key names ignore case and underscores (`page_up` is `pageup`), and `enter`, `esc` and `backspace` name return, escape and delete. `click_at` takes the four modifiers `cmd`, `shift`, `alt` and `ctrl`.

`press_key` refuses with `not_allowed` a shortcut of an item in the Apple, Services or Share menu, and return or space while such an item is selected in an open menu. `type_text` refuses text with a space with `not_allowed` while the app shows a menu, where a space would confirm the selected item; close the menu first, or choose the item with `press`. A check that cannot read what it needs (the menus, an item's place in them, whether one is open or selected) does nothing either: the reply is `timeout` when the app did not answer in time, `stale_element` when an element went away meanwhile, and `action_failed` otherwise. A combination with `cmd` or `ctrl` is checked against the Apple menu's fixed shortcuts (such as shift+cmd+Q) and against the shortcuts of the items in the app's Apple menu, the Services submenu of its app menu, and Services or Share submenus directly under a top-level menu; the rest of the menu bar is not read. When those menus cannot be read in full within about a second, the key is not sent and the reply is `timeout`; try again in a moment. The routes that are checked and the gaps are in [SECURITY.md](../SECURITY.md#design).

### Waiting and recording

| Tool | Arguments | What it does |
|---|---|---|
| `wait_for` | `app`, `text` (both required), `role`, `gone`, `timeout` (0.5 to 30 s, default 10), `window`, `menu_bar`, `root` | Waits until text shows in the place `get_window_state` reads, or with `gone: true` until it stops showing. `role` limits it to elements of one role or subrole, such as `Button` or `Sheet`. The reply says whether it was found and gives the matching line, preferring one whose title or value is exactly the text; its element number can be used at once |
| `record_audio` | `app` (required), `press` (element), `seconds` (1 to 180, default 60), `until_silent` (0.5 to 30 s, default 3) | Records what the app and its helper processes play into an `.m4a` file, muted for the user, for example a voice message that cannot be downloaded. `press` names the element that starts playback, pressed once the recording runs. It ends after `until_silent` seconds without sound once sound was heard, at `seconds`, or when the app quits (`ended: "app_quit"`). The recording also stops at the time the request has left before its deadline, less a reserve, for example after waiting for another request in the app (`ended: "time_limit"`); with too little time left the reply is `expired`. The reply gives the file's path, its length, `heard_sound` and how it ended (`ended`). Needs System Audio Recording. Other requests for the app wait until it ends; a playback speed set in the app applies to the recording |

## Action replies

Every action reply says how it was delivered and what changed:

```json
{ "delivery": "pointer_event", "verified": false, "state": { "changed": true, "added": ["7 Button \"Save\""], "removed": [] } }
```

- `delivery`: `unchanged` (the requested pop-up title already matched), `accessibility`, `value_appended_at_end` (an unfocused one-line field took the text at its end, ignoring the cursor), `key_events`, `pointer_event` or `foreground_pointer_event`.
- `verified: true` means Backstage read the intended result back. With `verified: false`, check the result yourself. An app can accept `AXPress` without doing anything, and a posted click can miss in a covered window. A change elsewhere in the tree does not confirm the requested effect. When no change is visible, check the target directly or wait for the expected result before repeating any action. A custom view can switch screens while Accessibility still lists only the window controls. Compare screenshots before retrying a posted click. If the view ignores background input, ask before interrupting the user.
- `app_error`: a press or a menu command the app answered with an error (AX error -25200), which apps built with SwiftUI also do when a press opens or closes a sheet. The reply has it, with `verified: false`, only when `state` shows a change in what was read before the action. Otherwise, also when no change could be read, the reply is `outcome_unknown`, since the action may have changed something elsewhere or later, or nothing. In `run_actions` such a step stops the steps as `outcome_unknown`.
- `state`: the difference from the last read of this app, taken once the app has settled: its Accessibility notifications have paused and a read shortly after shows the same, for up to 5 s while a new busy indicator shows (see [A request, step by step](architecture.md#a-request-step-by-step)). Its fields are `changed`, `added`, `removed` and, when they apply, `renumbered`, `reordered`, `more_changes`, `more_renumbered`, `settled` and `note`.
  - `changed`, `added` and `removed` cover real changes only: lines are compared without their element numbers.
  - `renumbered` lists elements that kept their content and only got a new number, as apps such as System Settings hand out new elements for unchanged ones; use the number shown there. It is present only when not empty.
  - `reordered: true` means lines came back in another order, such as a list sorted anew, with or without lines in `added` and `removed`; `changed` is then true. The next read of that place returns all of it, in the new order.
  - Each list shows at most 40 lines. `more_changes: true` or `more_renumbered: true` means one was cut, and the next read of that place returns all of it.
  - `settled: false`, with a `note`, means the app was still changing. `{ "unknown": true, "reason": "..." }` means it cannot tell, for example when the window closed or the last read was partial, or because the app may no longer be read: it left the list, quit, the screen locked or the request was cancelled or ran out of time while the report waited; the reason names the code, and nothing read is shown. Changes outside the area last read do not show.
  - A value or a label longer than 300 characters shows its start, its `length` or `label_length`, and a `digest` of all of it, so a change anywhere in it shows as a changed line; read the rest with `read_text`.
- `focus_returned: true`: the app brought itself forward in response, and the helper gave the focus back to the app the user was in.

Requests for the same app run one at a time, also across agents, so two sessions never interleave their input in one app. The calls of one session to this Mac also run one after another, so while `record_audio` (up to 180 s) or `wait_for` (up to 30 s) runs, that session's other calls wait; another session is not held up unless it works in the same app. Actions, `run_actions`, `run_menu_command`, `record_audio`, window changes, `launch_app` with `files` and ready operations that change something in a running app are refused with `user_active` while the user works in that app.

## Errors

A failed call returns an MCP tool error whose text starts with the code, such as `not_approved: ...`, followed by a message that says what to do. A few failures of the command itself carry a message without a code, such as `Backstage is not installed. Run: backstage setup`, or a command from another build that could not hand its session over ([Troubleshooting](install.md#troubleshooting)).

| Code | Meaning | What to do |
|---|---|---|
| `not_approved` | The app is not on the user's list | Ask the user to add it on the Apps tab; do not reach it another way |
| `not_allowed` | Never available: the app (Passwords, Keychain Access, other password managers, authenticators and wallets, the system's login and permission prompts, Backstage), an item in the Apple, Services or Share menu or its shortcut, a toolbar's Share button, or what an operation's rules refuse (a read-only calendar, a recurring event, a file outside your home folder or in its Library, a locked note) | Change the arguments, or ask the user to do it |
| `permission_missing` | A macOS grant is missing (Accessibility, Screen Recording, System Audio Recording, or one a ready operation needs), or a path lies in a folder macOS keeps from Backstage, which the message names | Tell the user what to allow: for Screen Recording and System Audio Recording the window already shows them a button to allow it; for a folder, System Settings > Privacy & Security > Files and Folders |
| `access_denied` | The user declined that grant | The message names the pane in System Settings |
| `screen_locked` | The screen is locked, so windows cannot be read | Use ready operations or the menu bar; see [locked-screen.md](locked-screen.md) |
| `restarting` | Backstage is restarting to pick up a permission the user just allowed: new requests are turned away from the moment the restart is planned, and it restarts once the running ones have finished | Try again in a few seconds |
| `computer_not_approved` | The Mac named by `computer` is not on the list of other Macs in this Mac's Backstage window; the request waits there | Tell the user to add it in the Backstage window; do not reach it another way |
| `computer_unreachable` | `ssh <computer>` failed without a password prompt, or Backstage is not installed on that Mac; the message gives ssh's reason | Check the name with the user, or ask them to set up SSH or install Backstage there |
| `user_active` | In the last 2 s the user typed or clicked in the app while it was in front, or moved the pointer, scrolled, dragged or clicked over its window; while the app is in the background, only scrolling, dragging or clicking that went to its window counts. In `run_actions` it is checked before every step, and the steps that ran are reported. Once the request has brought the app forward itself, as a foreground step does, only input from then on counts | Try again in a few seconds |
| `outcome_unknown` | The action or operation may have worked, for example it opened a blocking dialog, was cancelled midway, the connection to another Mac ended during it, or its script ended while a process it started kept the output open or still ran | Read the state before trying again; never retry blindly |
| `stale_element`, `unknown_element` | The element number no longer names what was read | Read the window again |
| `stale_window` | A window id from `list_windows` now belongs to another app | List the windows again |
| `menu_requires_user` | A background action could show a menu and intercept typing. That action was not sent | [Choose a command directly](#choosing-a-menu-item) or use `set_value` for a named pop-up choice |
| `needs_foreground` | The change would bring a window in front (back from the Dock, full screen) | Pass `foreground: true` if that is what the user wants, and tell them |
| `disabled` | The control or command is disabled. Document commands may require a key window | Check the selection and available operations |
| `helper_stopped` | The app quit or restarted while a request ran; it may or may not have run | Read the state before trying again |
| `busy` | Too many requests are waiting on one connection, or too many apps wait for the user in the window | Wait for answers |
| `request_too_large` | The command refused a request larger than 4 MB before sending it; other calls in flight go on | Send less at once |
| `unknown_app`, `unknown_operation`, `unknown_method` | No ready operations for that app, no such operation, or no such request | Check `list_operations` and the tool name |
| `store_failed` | The app list could not be saved | Tell the user |
| `unsupported_format` | WhatsApp keeps its data in a format Backstage does not know, usually after an update | Read the chat through the window |
| `window_not_found`, `out_of_window`, `point_covered` | No such window, a point outside it, or a covered point for a foreground click or a view that requires exposure | Read again and pick another target |
| `invalid_request`, `invalid_arguments`, `invalid_key` | The request is malformed; the message names the problem and, for operations, the whole argument list | Fix the call |
| `not_settable`, `no_text`, `text_not_found`, `ambiguous_text`, `ambiguous`, `not_found` | The element or item cannot do what was asked, or the target is not unique | Follow the message |
| `cancelled`, `interrupted`, `expired`, `app_changed` | The request was cancelled, ran out of the time the command waits for it before acting, or the app stopped | Read the state, then try again if nothing changed |
| `stopping` | The command was stopping, so the call was not sent to the helper or to another Mac | Try again in a new session |
| `timeout` | Something did not finish in time: a script, an app starting, a capture or an export; or the app's menus could not be read in time, so `run_menu_command` ran nothing, or `press_key` sent no shortcut because the Apple, Services and Share menus could not be checked | Read the state; for `run_menu_command`, give the whole path from its menu; for `press_key`, try again in a moment |
| `app_not_found` | The app is not running (`launch_app` starts it) or not installed, stopped while the request ran, or an app the user was asked about is no longer installed where it was | Check the name with `list_apps`, or start the app with `launch_app` |
| `action_failed` | macOS or the app refused the action | The message names the reason |
| `failed` | An unexpected system error the helper did not classify; the message is the framework's description | Read the state before trying again, and tell the user if it repeats |
| `error` | The helper answered with an error that carried no code | Read the state, then tell the user if it repeats |
