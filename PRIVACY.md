# Privacy

Backstage sends nothing over the network itself, apart from calls an agent makes with `computer`: those go over SSH, with their arguments (such as a message's text, a search or a path), to another of your Macs that `ssh` reaches with a key, and its reply comes back the same way; that Mac handles them as described here. It has no telemetry. macOS may: Photos' `export` asks PhotoKit for an item that is only in iCloud and lets it download the item (the reply says `downloaded`), and the apps an agent operates use the network as they would for you, as when Messages sends a message.

## What leaves the Mac

Window contents, screenshots, recordings of what an app plays (`record_audio`) and the results of ready operations (notes, reminders, events, contacts, mail, chats, Messages and WhatsApp messages and attachments, photos and videos, tables) of the apps agents use go to the MCP client that asked for them, and that client may send them to its model provider. Secure field values are never returned in a read, but other text and any screenshot can contain sensitive data. Text recognized in a screenshot (`text: true`) is recognized on this Mac with Apple's Vision framework and, like the image, is neither stored nor sent anywhere except in the reply to the agent that asked. With Work in windows while locked on, screenshots can be taken while the screen is locked and you are not watching. Exclude the apps agents should not see, under Settings in the window. While Contacts is not excluded and macOS allows Backstage to read it, Messages' `list_chats` and `read_chat` read contact names, only to label chats and senders by the names Messages shows; they never ask for Contacts access. Backstage checks the window’s Accessibility children locally to choose how to send a background click. For a plain coordinate click in an inactive window that exposes only its frame, the helper can also look for JUCE class names in the app’s executable on this Mac. It keeps only the detection result in memory. When a control asked for by name is not among a window's elements, the helper takes a picture of the window and looks for the text in it, on this Mac; the picture is not kept or sent.

Backstage reads the target app's Accessibility attributes to recognize menus and check the selected value. For a click it can also compare the target window's position and owner with the window server's list. These checks run locally and require no keystroke recording or additional permissions.

With Screen Recording allowed, Backstage takes a picture of a part of the screen when it shows a hidden app, and lays it over that place for up to 0.6 s so the app's windows do not flash up. The picture stays in memory, goes to nobody and is dropped right after.

During registration, `setup` reads the user configuration in `~/.claude.json` (or in `CLAUDE_CONFIG_DIR`) locally. If the older `~/.claude/.config.json` or `$CLAUDE_CONFIG_DIR/.config.json` has content, Claude Code uses that file instead. Setup also asks Codex for its Backstage entry. It checks the command and arguments without printing or storing either client's settings. Use `setup --no-register` to skip this step.

## What stays on disk

| File | Holds |
|---|---|
| `~/.config/backstage/app-notes.json` | Notes agents left about apps: the text, the client and the time. You see and remove them under Settings |
| `~/.config/backstage/approvals.json` | Only after an update from 0.6 or earlier: the list of allowed apps kept then, used until you agree that agents may use every app |
| `~/.local/state/backstage/recognition-build` | The build of Backstage that text recognition was last prepared for |
| `~/.local/state/backstage/decisions.jsonl` | Time, client (the name the MCP client reports, as one line of at most 40 characters) and app of each first use in a session, and each exclusion and change to a switch; past 200 KB it keeps the newest records that fit in 100 KB |
| `~/.local/state/backstage/element-range` | A number that tells the helper where to start counting elements for `backstage call` |
| `~/.local/share/backstage/signing.keychain-db` | The local signing certificate and its key |
| `~/.config/backstage/settings.json` | The window's switches, the apps you excluded, and which apps' data macOS has been asked about |
| `~/.config/backstage/settings.json.unreadable` | Only after the settings could not be read and new ones were written: the old file as it was, so no exclusion is lost |
| `whatsapp-media`, `messages-attachments`, `photos-export` and `audio-recordings` in the system's temporary folder | Copies an agent asked for with WhatsApp's `save_media`, Messages' `save_attachment` or Photos' `export`, and recordings made with `record_audio`, each in a private folder of its own; macOS clears them over time |
| `backstage-<id>.png` in your temporary folder, or the file given with `--out` | A picture taken with `backstage call screenshot` or `get_window_state` with `screenshot`, readable only by you; macOS clears the temporary folder over time |
| The macOS unified log (subsystem `app.foreverbeta.backstage`) | Failures no request hears about: a record of the activity log or a setting that could not be written (with the setting's name), and a reply that could not be encoded, each with the system's error message; never an app's data or an operation's result |
| `shortcut-<id>` in the system's temporary folder | While Shortcuts' `run` runs: the shortcut's input (`input.txt`) and output (`output.txt`), in a private folder removed when the shortcut ends |

To tell when you are working in an app, the helper watches your clicks, scrolling and dragging in every app as they happen and keeps, in memory only and until Backstage quits at the latest, when you last clicked in each app and when you last scrolled or dragged there; it does not watch typing, keeps no positions, and writes or sends none of it. Apart from those copies, recordings, pictures and a running shortcut's input and output, none of the files above holds window contents or operation results. The arguments of ready operations, such as a message's text or a search, reach their `osascript` children on standard input, so they show neither on disk nor in the list of processes. Delete `decisions.jsonl` to clear the history and `app-notes.json` to remove every note.
