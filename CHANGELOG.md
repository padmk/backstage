# Changelog

## 0.8.1

**Better**

- With Screen Recording allowed, Backstage hides the flash of a hidden app's windows as it is shown behind yours, also when your front window is too small to cover them. Where your pointer is, nothing is hidden, so a click never lands in a window you cannot see.

**Removed**

- *Use the screen while I'm away* and `screen_free` in `list_apps`. Agents work beside you in the background, and what cannot be done there waits for your consent whether you are at the Mac or not.

## 0.8.0

Tried on every kind of app: AppKit, SwiftUI, Catalyst, WebKit, Electron, Chrome and Qt, and on the apps that come with macOS ([bench/apps](bench/apps/README.md)).

**Works now**

- A name no app has, such as half of one, is refused with the names of the open apps, so an agent picks the one that is meant.
- Windows on other Spaces and in full screen can be read, pressed, typed into and pictured, without the Space changing.
- Pages in Chrome and other Chromium browsers are read as elements. Before, only a picture of them was.
- Chromium and Electron windows that others cover whole can be read and report what changed.
- Fields, sliders, lists of options, drags and list rows in web pages; list rows, sliders and scrolling in Qt.
- Pages of WebKit, as in Safari, Mail and many small apps: typing keeps formatted text as it is, and fields, sliders, lists of options, clicks and drags work while the app stays in the background.
- A text of several lines goes into an empty chat or editor in Chrome and Electron or replaces what is there, and a long one goes in at once instead of letter by letter. A line break there never sends the message.
- `get_window_state` and `screenshot` start an app that is not running, in the background, instead of failing.
- Keys and typing in the panels for opening and saving files, while the app stays in the background: a name and Return, Escape, Cmd-Shift-G with a folder's path.
- Menu commands and shortcuts of the current document, such as Save and Duplicate, while the app stays in the background. They were refused as disabled, or the keys did nothing.
- Date pickers: their date is told, and `set_value` sets it.
- `get_window_state` says what text is selected, and `read_text` gives a link's address.
- A command of an app's own item in the menu bar runs by its name.
- `press` with `foreground: true` opens an app's item in the menu bar, with the menu, popover or panel it shows. The agent can read it, use it, picture it and close it. It closes by itself when you type or when the agent leaves it.
- `press` with `foreground: true` also presses a menu button in a window, which may open something else: the one that adds an alarm in Clock opens a sheet and was refused before.
- Windows with a part that the app does not tell, such as Reminders with its sidebar, are read to the end. Before, everything after that part was missing, the reminders themselves included.
- `screenshot` pictures panels that lie above ordinary windows, such as those of the menu bar.
- Sheets of SwiftUI and Catalyst apps that Backstage started hidden, such as the welcome at the first start.
- A dialog macOS shows over everything, such as a permission prompt, is told with the next reply to any call, also one that fails (`system_dialogs`), and the notice that an app crashed can be put away.

**Changed**

- A coordinate click in a panel for opening or saving files is refused with what to do instead. It did nothing before.
- A coordinate click in a JUCE window that is covered is refused instead of moving the window for a moment.

**Better**

- The Backstage window opens on Settings, with opening at login, the menu bar and the permissions at the top. Activity is the second tab.
- `list_apps` and `setup` say when Accessibility is granted for chosen apps only, and `list_apps` which running apps that leaves out (`not_granted`).
- Updates keep matching Claude Code and Codex registrations and no longer check each app's Automation permission during setup. The full check stays in `doctor`.
- A press on a web link warns when the browser may still be showing the old page while it loads the new one.
- Comparing large windows takes less time, especially when an app sorts a list and gives the rows new element numbers.
- A picture of a large window comes in 0.4 s instead of 2 s, and its small text is recognized: 131 lines instead of 2 in a 3440x1410 window of Blender.
- A panel for opening or saving files is read in 0.4 s instead of 12 s when a folder it shows holds many files.
- A number is taken where a text is meant, as in `value: 75`, and `press_key` knows characters behind shift, such as `*`.
- A long table is read in 0.1 s instead of up to 18 s: it shows the rows in view and says how many there are.
- The first look at a page in a browser window that others cover takes about 3.3 s instead of up to 3.8.
- `wait_for` finds text in the app's other windows too: within about 2 s when it comes up there, and at the end it mentions an older window that may have said it all along.
- An agent that goes away in the middle of a long read frees the app at once.
- Controls that are only drawn, and commands in the menu bar, are found after 1 s instead of 3.
- An app an agent starts comes up wholly behind your front window when it has to show, and stays there, instead of beside it on a large display. Electron and Chromium apps are moved there within about 25 ms of their first window.
- An app's icon hops once in the Dock when an agent opens a dialog in it, instead of until the dialog closes.
- `launch_app` says so when an app quits right after it started. It answered as if it had worked, without a name.
- When macOS asks you before it opens an app for the first time, `launch_app` says so instead of running out of time.

**Fixed**

- When you brought up a window while an agent worked, and the agent's app lay in front of that one, the app could then stay over your other windows for as long as the agent used it.
- Backstage checks which process really draws a part of a window, so a sign-in or permission view of macOS inside an app is recognized also where Accessibility tells it as the app's own.
- The arrow keys could open the list of a pop-up button over your work, as space no longer could. So could a press of one in a web page.
- An app you brought forward with a link or notice in another app while an agent worked in it was sent back behind.
- Return after writing into a field could confirm that field although another one had the focus since. It is refused once then.
- `near` took a+b@example.com for a.b@example.com, and C++ for C.
- `set_value` with the text a field already had left all of it selected, so text typed next replaced it.
- Choosing an option in a web page could type into the next field when the page moved on.
- A control in another window was used although the front one had rows out of view that could hold it. It is asked about now.
- `open_pane` of System Settings took the pane shown at its start for the one asked for.
- A label could name a control further along its line, past another one, so a value meant for a pop-up button reached a slider.
- A slider that gives its value as text took a word for 0.
- A slider of a web page set to a fraction, such as 0.3, was reported as showing another value, which stopped a plan.
- `press` with `menu` and `window` ran the command in the app's main window, whichever was asked for. It goes to the one named now, or is refused.
- In a chat or editor in Chrome and Electron with several lines, `select_text` could select other text than it said, a letter or more away, and what was typed then replaced that. In formatted text of a page it is refused now; `set_value` replaces all of it.
- Text meant for one field of a WebKit page could land in another one, the one with the focus.
- A key sent after `select_text`, such as delete, could act in another field or window of the app, the one with the focus.
- Space could open a list of options in a WebKit page of a background app over your work.
- `scroll` with several pages moved some apps by one, and in a WebKit page it moved the page instead of the list in it.
- A click or a drag in a web page could land on what covers the element, or beside it when it was out of view. It is refused now.
- `press` on a row of a web page, as in the sidebar of a chat, could only highlight it and say it was done, when the page listens for clicks on something inside the row. The press or a click goes there now.
- Clicks in Chrome, Electron and other Chromium apps got lost once the app had been clicked in, hidden and shown again.
- A sign-in, payment or permission view that macOS puts into another app's window can no longer be operated.
- The picture of a Chromium or Electron window that others covered whole was the one from before it was covered.
- `read_text` took a field and the label beside it for two things of the same name.
- A plan stopped after writing into a password field of a Qt app, which shows dots.
- `get_window_state` with a picture left out that the picture may be old, and so did every picture of a Qt window that is hidden, in the Dock or on another Space.
- A Chromium or Electron app that was hidden before an agent first read it looked empty, and `wait_for` took that for a text being gone. The reply says now that only the window's frame is there.
- `wait_for` left out that a long list was read only in part when it did not find the text in it.
- `wait_for` with `gone` took a control for gone at once when its role was written as `AXButton` or `text field`, as every other tool takes it.
- An argument of an operation given as null counted as given: a search in Mail with a mailbox and `account: null` left the mailbox out and searched every inbox.
- `update_event` in Calendar and `update` in Reminders named a field among the changed ones that got an empty text and stayed as it was.
- On a busy Mac a running app was now and then told of as not running, mostly right after Backstage had started.
- The apps the user excluded were read in two steps, so a settings file that could not be read at just the second one could count as excluding none.
- Text put into a formatted field of a Chromium page, such as the message field of a chat, showed there and the page never heard of it, so nothing could be sent. The page hears of it now, whether it comes at once or with keys, and it goes to the cursor, over what is selected, or to the end of a field that had no focus.
- `type_text` said it was verified as soon as anything in the field changed, also when the field took only a part of the text. A plan stops there now, also at a field that did not take the text at all.
- Putting a window into the Dock ran its animation over the user's windows. It no longer shows where that is the app's only window in sight.
- Control characters in a text that goes out as keys could act as Enter or Escape. They are refused.
- A page that moved the focus on while text was typed got the rest of it into another field. The typing stops there now.
- A picture of a window with a wider sheet, or of a small window in full screen, was scaled down, so a point taken from it missed.
- The second press of a double click could reach another control that the first one had put there in a web page, or another command that the first one had made of the same control. It is not made then.
- `wait_for` could find words of Backstage's own, such as those about a long list, and could miss at the very end what an older window says.
- A password put into a field of a SwiftUI app or a WebKit page showed there and never reached the app or the page.
- A name was looked for in every row of a long table for up to 10 s before the app's other windows were asked.
- An app whose file and name differ, such as VoiceMemos.app, was started by one and then not found.
- An app in a folder of its maker, such as `/Applications/Native Instruments`, or in your own `Applications` folder was called not installed. When no app has the name, the error lists those with a similar one.
- `front_index` of `list_windows` did not follow the order of the windows on the screen. It does now, and only a window that shows there has one. While the screen was locked, the front window of an app could be mistaken for the same reason.
- Of two running copies of an app the first was taken without a word. The error lists them now, to choose by pid.
- `wait_for` with a `window` that is not open yet failed at once instead of waiting for it.
- A plan went on after a ready operation had read back something else than asked for, such as a cell of Numbers. It stops there now with `value_differs`.
- Formulas and dates written into Numbers were told as not verified.
- `open_pane` sent you back from System Settings for a few seconds also when you had gone there yourself.

## 0.7.0

Agents get further with one call, and there is no list of allowed apps to keep any more.

**What agents may use**

- Agents may use every app. The list of allowed apps is gone, with its requests, the block on the Apple, Services and Share menus, the limits on folders and the approval of other Macs. An agent with a terminal could do all of that anyway.
- Password managers, Keychain Access, authenticators, wallets, sign-in and permission prompts and Backstage itself are never operated, and secure field values are never returned, as before. Any other app can be excluded under Settings in the window.
- After the update the window asks you once. Until you agree, only what you allowed before works: the apps and Macs on your list, or every app if that was on. Others answer `not_confirmed`, and work in windows on a locked screen stays off unless you had switched it on.
- A question for you, such as this one or a missing permission, waits in the Backstage window behind your work, with one bounce in the Dock, instead of coming to the front.
- `backstage approvals` is gone. `not_approved` and `computer_not_approved` no longer occur.

**Faster work**

- Controls are found by what they say: `press` with `name: "Save"`, `set_value` with `name` of the label beside the field, with `role` or `near` when several fit. The tool waits for the control (3 s by default), then looks in the app's other windows, and for views without elements in the window's picture. Only the whole name counts, so Save never presses Don't Save; several matches and partial ones are listed with their numbers, never guessed at.
- `run_actions` takes up to 30 steps of any acting, waiting or reading tool, in one app or several, with `optional` steps. Names are looked up when a step runs, so a step can use what an earlier one opened.
- A plan stops when a field shows another value than it was given (`value_differs`), and `backstage call run_actions` then ends with an error status.
- The first action in an app reports what it changed too, without a read before it. Reports are shorter: an element with a new value is told once, under `updated`.
- Less waiting: setting a value that is already there returns at once, and plans pause less between steps. The reply to a press the app took without a visible change says so plainly, so an agent does not read the window again and again.
- `near` something that is not in the window matches nothing, where it used to be ignored when one control had the name, and never reaches a control in another row.
- `describe_app` replaces `list_operations` and `list_menu_commands`: operations, menu commands, hints and notes on one page. `press` with `menu` or `shortcut` replaces `run_menu_command`, and `set_window` with `state` replaces `set_app_state`. `press_key` with a menu command's shortcut runs that command, also in the background.
- `note` keeps a short tip about an app for later sessions; you see and remove notes in the window.
- `window` also takes a title, and `get_window_state` a `query`.
- `setup` always restarts Backstage once it has replaced the app. When only the command had changed, the old process kept running, and macOS turned it away from every app it had not used before, which showed as a missing window.
- `backstage call <tool>` runs any tool from a shell and `backstage tools` explains them, for agents without MCP and for scripts.
- When you are working in the app an agent needs, its request waits up to 10 s for a pause instead of failing at once.
- 22 tools instead of 24, in 14,400 characters instead of 30,400; the instructions take 1,600 instead of 3,400. In a benchmark of five small tasks an agent needed 2 calls instead of 3, 6.2 s instead of 7.9 s and half the tokens (medians; [bench/README.md](bench/README.md#a-real-agent)).

**While you work, and while the Mac is locked**

- Nothing comes up over your work. An app an agent starts stays hidden while it is used, until you or the agent show it (`set_window` with `state: "shown"`); browsers and other Chromium or Electron apps, which are blank while hidden, start behind your windows. When an app that is already open puts up a window of its own, such as a dialog, the window it covers is back on top at once and the focus stays yours. No other window is moved, and an app that is already open is used where it is.
- Agents work in windows while the screen is locked: `get_window_state` reads the text from the window's picture, `press`, `click_at`, `scroll` and `drag` take names, `wait_for` waits, `run_actions` runs plans, and replies say what changed. This was limited to unverified clicks by position before. *Work in windows while locked* is now on by default; turn it off under Settings.
- Text recognition is prepared once after an update, in the background. The first recognition used to take up to half a minute.

**Fixed**

- A change that ran out of time after it was sent, here or on another Mac, answers `outcome_unknown` instead of `timeout`.
- A plan cancelled after a ready operation had run says that steps ran, instead of `cancelled`.
- `press` on an item in an open menu is refused when the app does not say whether it opens a submenu.
- A settings file that cannot be read is kept as `settings.json.unreadable` instead of being replaced, and until it is corrected or deleted agents use no app, since it may exclude some.
- An update while an agent works stops its request with `restarting` or `outcome_unknown` and puts back what was changed for a while, instead of ending the app in the middle.
- When you switch to an app while a ready operation runs in it, you stay there.
- Another Mac that runs an older Backstage says so when a call there fails.

**The window**

- New: the top says what agents are doing right now, Activity shows who used what, and Settings holds everything else on one page.
- *Use the screen while I'm away* (off by default) lets agents bring apps forward after 2 minutes without input, until you are back.

**macOS 27.3**

- `setup` and the Allow button open System & App Protection Override, where macOS 27.3 gives a new Accessibility grant, and say what to press there. With a grant for chosen apps, Settings shows it and offers *Allow Every App*.
- An app with a password field no longer gets the hidden AutoFill window listed as its first window.
- An Accessibility grant that covers chosen apps only is recognized. For an app set to Ask First, or not chosen, Backstage has macOS ask you once and goes on when you agree; otherwise the agent gets `permission_missing` with the app's name. `backstage doctor` says when the grant is for chosen apps.

Running sessions move to the new version on their next request. Their client learns the new tools if it supports `tools/list_changed`; otherwise start a new session.

## 0.6.2

- `list_menu_commands` and `run_menu_command` read each menu item in one request to the app, so long menus list faster (Mail's 275 commands in about 100 to 200 ms instead of 350 to 900 ms on an M4 Pro) and reach the time limit less often. If the app fails to return a menu title, the list is marked `truncated` and `run_menu_command` returns `timeout`. An unreadable shortcut also stops a command requested by shortcut. You can still give its path.
- `get_window_state`, `wait_for` and the change reports after actions check a control's menu state from the attributes already read for its line, and acting on an element looks it up once, so reads and actions ask the app fewer times. A control whose state could not be read still offers only dismissal.
- Messages' `read_chat` reads the attachments of all shown messages in one query, WhatsApp's `read_chat` looks up only the names of the group members it shows, and long event, message and reminder listings no longer make a new date formatter for every row.

## 0.6.1

- `backstage setup --help` and invalid setup arguments show usage before installation or registration.
- `backstage uninstall --help` now shows usage and leaves the installation intact. Uninstall also rejects unexpected arguments.
- `set_window` no longer reports a verified change when the window refused it or its minimized or full-screen state cannot be read back. Such a change fails, or is `outcome_unknown`, and a partly refused move says so in `adjusted`.
- `launch_app`, ready operations and `open_pane` give the focus back the same way actions do, falling back to Accessibility when macOS ignores the request, so an app that brings itself forward no longer keeps the focus or holds `launch_app` for its full focus watch.
- A background click or drag on a window covered by another window of the same app is checked against the controls of the window it goes to, instead of the window on top.
- `press_key` with return or space reaches a focused combo box again, as `type_text` advises for submitting one; they are no longer refused as `menu_requires_user`.
- `screenshot` finds the window by its number, so two windows of an app with the same frame and title, or untitled ones, no longer fail to match or capture the wrong one.
- Reminders and Calendar operations see the user's lists and calendars right after full access is granted in System Settings, without restarting Backstage.
- Full Disk Access granted for WhatsApp or the Messages history counts for the other one too: its Setup row shows it as allowed and its operations run, without asking again.
- A press or menu command the app answered with an error is `outcome_unknown` unless a change was seen, also when there was no earlier read to compare with; it no longer comes back as an ordinary reply.
- `scroll` reports `verified` on every route: a scroll bar's value is read back, an area already at its end says so, and a page refused after earlier pages scrolled is `outcome_unknown` instead of `action_failed`.
- A `run_actions` step after a foreground step is no longer refused as `user_active` for typing in the user's own app before Backstage brought the target forward, and `run_actions` reports `focus_returned`.
- After `brew upgrade backstage`, `backstage doctor` and other hints name the upgraded command's `setup` instead of the installed app's old one, which only reported that Backstage was up to date.
- Reading calendars or reminders leaves focus where you put it. A screenshot without a window number requires a readable title, and a scroll bar must move in the requested direction to confirm a scroll.
- Background coordinate clicks in recognized JUCE windows check that the target point is exposed. Backstage can briefly reposition a covered window and restore it without requesting foreground focus. If the app quits during cleanup, the result is reported as unknown to avoid repeating the click.
- A single background click can now reach custom views that discard the first click in an inactive window.
- When Accessibility shows no change after a background pointer event, the reply suggests checking the window image before retrying.

## 0.6.0

- Buttons, checkboxes and radio buttons support ordinary background actions across native and web views, including file dialogs. A collapsed state or nested label no longer hides Press.
- Backstage recognizes a spurious menu bar hit inside a covered window after checking its owner, frame and controls. Accepted presses and posted clicks report `verified: false` until the effect can be confirmed.
- Direct commands work in named app submenus, including localized settings. Apple, Services and Share remain restricted.
- `set_value` selects an exposed pop-up item by exact title in the background. Opening a native pop-up requires explicit consent to interrupt. Backstage checks the resulting value.
- Background actions now refuse `ShowMenu`, recognizable menu controls and context clicks with `menu_requires_user` before they interrupt typing in another app. Use a menu command or press the exposed final item directly. Custom controls can still display unexpected UI. [Choosing a menu item](https://github.com/padmk/backstage/blob/v0.6.0/docs/tools.md#choosing-a-menu-item) covers dynamic menus.

## 0.5.0

- The new app icon, sidebar and menu bar share a pointer rising over the horizon.
- A resizable sidebar window follows the Mac’s light or dark appearance. Apps keeps Add App visible and offers search by name or bundle ID for lists longer than six. Setup puts permissions first.
- Activity separates first uses from access changes. Hover over a time for the full timestamp.
- The menu bar shows the active access mode when Allow every app is on.
- The documentation renderer can use sample data in either appearance.

## 0.4.1

- **Change reports stop when the app may no longer be read.** The `state` an action reports reads the app again for up to 5 s; each of those reads, and the report itself, now first checks that the app is still on the list, that its process is the same, that the screen is unlocked (or the read is of the menu bar) and that the request was not cancelled or out of time. When a check fails, `state` is `unknown` with the reason and shows nothing it read. `get_window_state` with `menu_bar: true` of an app without a menu bar answers `window_not_found` instead of reading a window.
- **Element numbers and the last read belong to one process.** When an app's process id goes to another process, the first request that reaches the new process drops the session's element numbers and last read of that id, so an old number cannot name an element of the new process and no change is reported against the old one.
- **`record_audio` takes only the app's own sound.** A process the app started from another app's bundle, such as a browser it opened, is recorded by its process alone and no longer by its bundle id, which also took other instances of that app. The recording follows new processes only while the app's process is the same, ends with `ended: "app_quit"` when the app quits, does not start muting the app when the request was cancelled while the tap was made, and checks the app list, the app and the screen lock again before its `press`. The file name is the app's name made safe as one name, so a name with `/` or `..` stays in the recording's folder.
- **Finder and attachments.** `get_tags` and `set_tags` check a link by where it leads, since macOS sets a link's tags on its target (observed on macOS 27.2), so a link in the home folder can no longer change the tags of a file outside reach. `set_tags`, and `trash` of a link, check for a cancel and the deadline right before the change. WhatsApp `save_media` and Messages `save_attachment` copy only a regular file of at most 4 GB, and leave no folder behind when the copy fails.
- **`list_windows` asks Accessibility only about allowed apps.** Windows of apps not on the list are listed from the window server alone, so such an app is never sent a request and one that hangs no longer holds up the list; for allowed apps, Accessibility is asked once per app. A list made while the screen locks is made again from the window server alone.
- **Starting an app hidden passes the effect gate.** A ready operation that starts its app, or a check of its Automation grant that does, no longer starts it after the request was cancelled or ran out of time.
- **`wait_for` keeps the element table small and its line usable.** Each look gives up the element numbers earlier looks of the same wait gave to elements that are gone, so waiting in an app that hands out new elements on every read (such as System Settings) no longer pushes out the numbers in use, and the element of the returned line can be acted on right away instead of answering `stale_element`.
- **A call that times out leaves the other calls running.** The command closes its connection to the helper on a timeout only when the timed-out call was sent and its time ran out before the reply, so a reply that arrives at the deadline, or a call that never got its turn to be sent (which now says it was not sent), no longer ends the other calls of the session.
- **Programs the command runs end within their time.** A program `setup` or the command runs that ignores SIGTERM at its time limit is killed after 2 s, and one whose output a process it started keeps open fails after 2 s instead of holding the command until that process ends.
- **Asking to add an app checks its signer.** With Allow every app on, a request to add an app whose list entry names an earlier signer answered `already` and left the old entry, so the app was refused once the switch went off; it now waits on the Apps tab like any new request.
- While the screen is locked, a window whose bounds the window server reports beyond any screen, or larger than 16,384 points on a side, is not listed or captured, so such bounds can no longer stop the helper.
- `set_window` refuses `true` or `false` as a value of `frame` instead of moving the window to 1 or 0.
- The Setup tab and the requests waiting in the window label the button of a permission macOS has already been told no as **Open Settings…**, since it opens System Settings rather than a prompt.

## 0.4.0

Sessions running an earlier version keep it after the update and ask for a new session; start new agent sessions to use 0.4.0.

- **Input reaches only the app it was meant for.** Keys, typed text, clicks, drags and scrolls check before each event that the app's process is still the one the call was decided for; the input stops with `app_changed` when nothing went out yet, and with `outcome_unknown` (saying how many characters were typed) when some did. Whether a process is still the same is decided by the kernel's process start time for the executable LaunchServices names for the app, so a stopped process or a reused process id is refused, and a moment when LaunchServices does not list a running app no longer reports `app_changed`.
- **One lifecycle for the command.** The command's start, serving, update handoff and stop are one state with one owner. A stop that begins during start handles no input; a call already on its way when the command stops answers `stopping`; a signal during a move to an updated command ends the process instead of being lost; and a session moves to an updated command only while no setup is replacing the installed app.
- **Other Macs.** A call to another Mac that gets no answer 30 s past that Mac's own deadline closes the connection, and the next call opens a new one, so a Mac that stopped answering no longer holds up every later call. Writes check their deadline before every chunk, and a reply that arrives just as a call's time runs out is returned.
- **Each tool call runs on a thread of its own**, so a busy Mac cannot start a call late while other work holds the shared pool.
- **`click_at` with `foreground: true`** clicks only when the window on top at the point is the window asked for, checks the point against the Apple, Services and Share menus after the app comes forward, and always lifts a press that went down.
- **Photos `export`** stops at a cancel or the deadline instead of holding the app for up to 120 s, and leaves no copy behind when it stops.
- **Reordered rows.** A read or a change report where the same lines came back in another order, such as a list sorted anew, shows `changed: true` with `reordered: true`, also when rows got new numbers next to an added or removed row.
- **Setup** takes a lock on the file `setup-lock`, which the system frees when its holder ends, so two runs after a killed setup no longer both go ahead.
- The update guide and the Homebrew note say when running sessions need a restart after an update.
- A script or shortcut that finishes while a process it started in its process group still runs no longer frees the app while that process goes on working: what is left of the group is stopped before the call returns, and the call answers `outcome_unknown`.
- `set_window` refuses a `frame` with a value beyond 1,000,000 points, and a window frame an app reports that far out counts as no frame.

## 0.3.0

This release makes Backstage's answers exact about what happened: an action either did nothing and says so, did what it reports, or answers `outcome_unknown` when it may have done part of its work.

- **Other Macs.** Every tool takes `computer`, the name `ssh` reaches another of the user's Macs under, and runs there through that Mac's installed Backstage, with its own app list and checks. One SSH connection per Mac stays open for the session, so element numbers keep their meaning; a Mac that cannot be reached, or has no Backstage, answers `computer_unreachable`. No entry per Mac is needed in the MCP client.
- **Names in Messages.** `list_chats` and `read_chat` find a person's chats by the name the Messages sidebar shows, taken from Contacts once Contacts is allowed on the Setup tab, and label chats and senders with it (`contact_names`, `from_name`). Backstage never asks for Contacts during a task.
- **SwiftUI apps.** A press or menu command the app answers with AX error -25200, as SwiftUI apps do when a press opens or closes a sheet, is judged by what changed: the reply carries `app_error`, `verified: false` and `state`, and is `action_failed` only when nothing changed. The MCP instructions tell agents to close the menus, popovers and palettes they open, which show on the user's screen above their work.
- **Other Macs on a list.** `computer` reaches only the Macs on a new list on the Apps tab. The first call for a Mac is refused with `computer_not_approved` and asks in the window; once the user adds it, calls go there. A Mac reached again numbers elements from a range of its own, so a number read before cannot press a different element there, and Backstage in `~/Applications` is found also when the home folder's path has a space.
- **Stops before every effect.** A cancel and the request's deadline are checked right before every effect (a press, a menu command, a value, a key, a click, a scroll, a drag, a window change, starting, hiding or quitting an app, a save to Calendar, Reminders or Contacts), also between the steps of `run_actions`. A request whose time ran out while it waited for the app is `expired` and does nothing. Once an effect may have begun, a stop answers `outcome_unknown`.
- **Scripts and shortcuts end with their call.** Each runs in a process group of its own; one that overruns or is cancelled is stopped with that group (SIGTERM, then SIGKILL after 1 s) before the call returns. A ready operation that fails after its change may have begun, or whose output a leftover process keeps open, answers `outcome_unknown` with what it concerned, such as the document and the cell.
- **The Apple, Services and Share menus.** The check refuses what it cannot read or place instead of letting it pass: an item whose way up to the menu bar breaks off, a shortcut while a menu does not answer, return or space while an open menu's selection cannot be read, and a click where Accessibility cannot tell what lies under the point while the app shows a menu.
- **The user's own work.** `user_active` also covers an app in the background: scrolling, dragging or clicking over its window in the last 2 s refuses an action there. `run_actions` checks the app list, the app, the screen lock and `user_active` again before each step.
- **Hardened runtime.** The app and the command are signed with the hardened runtime, so no program can start Backstage with its own library inside (`DYLD_INSERT_LIBRARIES`) and use its permissions. SECURITY.md lists the trade-offs of signing on each Mac until builds are signed with a Developer ID and notarized.
- **Paths.** Pages and Numbers check an open document's file by the same path rule as every other path, whatever its letter case and through links; a document whose file the app does not give is refused, and `list_documents` marks it `path_unknown`.
- **Robust replies.** A client that stops reading its replies is disconnected after 10 s instead of holding up others; a reply that cannot be encoded as JSON answers `outcome_unknown` instead of ending the helper; a window read stopped at 60 levels is reported as partial; each connection numbers elements within a range of its own.
- **Fewer wrong answers.** Finder's `trash` is verified only when the item is gone. Contacts answers `not_found` only for an id it does not have and reports any other failure with its reason. Messages reads contact names only while Contacts is on the app list. `launch_app` looks at `files` only for an app on the list.

## 0.2.0

The first release: Backstage lets AI agents use Mac apps in the background, through any MCP client.

- **An MCP server and a signed helper app.** The `backstage` command inside the app serves MCP over stdio (revisions 2024-11-05 to 2025-11-25 with `initialize`, 2026-07-28 without) and forwards each call to the helper, which holds the macOS permissions and the app list. It works through Accessibility, ScreenCaptureKit, background event posting that reaches windows behind others through private window server calls (looked up at run time, with a fallback to the public ones), Apple events, EventKit, Contacts, PhotoKit and a Core Audio tap.
- **24 tools:** `list_apps`, `launch_app` (also handing an app files to open), `list_operations`, `run_operation`, `get_window_state`, `read_text`, `screenshot` (with the text recognized in it on this Mac, for views without elements), `press`, `set_value`, `type_text`, `select_text`, `press_key`, `scroll`, `drag`, `click_at`, `run_actions` (up to 20 steps in one call), `list_windows`, `set_window`, `set_app_state`, `close`, `list_menu_commands`, `run_menu_command`, `wait_for` and `record_audio`. Nothing brings an app forward or moves the cursor, except `click_at` with `foreground: true` as a last resort, which gives the focus back ([Tools](docs/tools.md)).
- **Every action says what changed.** Each reply reports how the action was delivered, whether it was verified and what changed once the app settled; a second read of the same place returns only what changed. Requests for one app run one at a time across agents, and actions are refused with `user_active` while the user types, clicks, or moves the pointer over that app's windows.
- **Ready operations** for Notes, Reminders, Calendar, Contacts, Mail (drafts, never sending), Messages (sending, and reading chats and attachments from its history), WhatsApp (chats, messages and media from its data on the Mac), Photos (finding and copying out), Music, Finder, Pages, Numbers, Shortcuts and System Settings. Each reads its result back, starts a closed app hidden and never replaces a file. Home, Bear, Telegram, Discord and Chromium browsers get hints and pitfalls for their windows ([App knowledge](docs/app-knowledge.md)).
- **Windows and menus as objects.** `list_windows` across apps, displays and Spaces; `set_window` for frames and layouts (halves, quarters, thirds, maximize, center, on any display), minimizing and full screen; hiding and showing apps; closing windows and quitting apps, each read back. `list_menu_commands` and `run_menu_command` find and run any app's menu commands by path or shortcut without opening a menu.
- **A list of apps the user controls.** Agents may use only the apps on the list, or every app when the user allows that; nothing asks during a task. Entries are bound to the app's signer, and an app asked for over the socket waits for the user in the window. Passwords, Keychain Access, other makers' password managers, authenticators and wallets, the system's login and permission prompts, Backstage itself, the items of the Apple, Services and Share menus and a toolbar's Share button are never available. macOS grants for operations are asked for when the user adds an app, never during a task.
- **The Backstage window:** Apps, Setup and Activity tabs, requests waiting for the user above them, Open at login and a menu bar item. Screen Recording and System Audio Recording are optional and asked for only when the user presses Allow; Full Disk Access, for WhatsApp and the Messages history, comes with a panel to drag Backstage into System Settings ([The Backstage window](docs/window.md)).
- **A locked screen.** Ready operations and the menu bar keep working and window requests stop with `screen_locked`; Windows while locked, off by default, adds screenshots and input by position, unverified ([Locked screen](docs/locked-screen.md)).
- **Install, updates and removal.** `brew install padmk/tap/backstage` or `make install`, then `backstage setup`, which signs the installed app with a certificate of this Mac so permissions survive updates without a paid developer account, and swaps it in atomically, into `/Applications` or `~/Applications`. Running sessions move to a new build on their next request. `backstage doctor` checks the Mac, `backstage approvals` lists, asks for and removes apps, `backstage uninstall` removes the app, and `backstage version` prints the version ([Install](docs/install.md)).
