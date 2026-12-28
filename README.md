<p align="center">
  <img src="assets/AppIcon.png" width="128" alt="">
</p>

<h1 align="center">Backstage</h1>

<p align="center">Let AI agents use your Mac's apps in the background, while you keep working.</p>

<p align="center">
  <a href="https://github.com/padmk/backstage/releases/latest"><img src="https://img.shields.io/github/v/release/padmk/backstage" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-27%20%C2%B7%20Apple%20silicon-black" alt="macOS 27 on Apple silicon">
  <img src="https://img.shields.io/badge/Swift-6.2-black" alt="Swift 6.2">
  <img src="https://img.shields.io/badge/MCP-stdio-0a7ea4" alt="MCP server over stdio">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/padmk/backstage" alt="MIT license"></a>
  <a href="https://foreverbeta.app/backstage/"><img src="https://img.shields.io/badge/website-foreverbeta.app-0a7ea4" alt="Website"></a>
</p>

<p align="center">
  <a href="#install"><b>Install</b></a> ·
  <a href="#see-it-work"><b>See it work</b></a> ·
  <a href="#for-ai-agents"><b>For AI agents</b></a> ·
  <a href="#tools"><b>Tools</b></a> ·
  <a href="#what-agents-may-use"><b>Access</b></a> ·
  <a href="#documentation"><b>Docs</b></a> ·
  <a href="CHANGELOG.md"><b>Changelog</b></a>
</p>

**Backstage is an MCP server that operates Mac apps for Claude Code, Codex or any other MCP client.** An agent names a control by what it says, puts a whole plan into one call and is told exactly what changed, all in the background. For well-known apps it skips the window and uses the app's own automation instead.

- **By name, in one call.** `press` with `name: "Save"`, `set_value` with `name: "Title"`: no reading the window first, and a control that shows up later is waited for. `run_actions` runs up to 30 such steps, across apps, and reports their combined effect once.
- **Background input.** Agents press buttons, fill forms, use file dialogs and run menu commands while you work in another app. One that is about to work where you are typing waits for you to pause. If something can only be done in front, the agent needs your permission to interrupt.
- **Says what happened, not what it hopes.** Every action reports what changed once the app settled, or says plainly that it could not tell. After a web link, the reply can warn that the old page is still visible. Nothing is retried by itself.
- **Ready operations for well-known apps.** Read WhatsApp chats and the Messages history, find and export photos, add reminders and events, search notes and mail, fill Numbers cells: typed operations that run while the app is hidden or closed, most of them also on a locked screen, and that read their result back.
- **Knows any app.** `describe_app` shows on one page what works in an app: operations, every menu command with its shortcut, hints, and what agents noted in earlier sessions.
- **Sees what has no elements.** In canvases, remote desktops and other custom views, a name is looked for in the window's picture, on this Mac, and clicked there.
- **Hears what an app plays.** `record_audio` records an app's sound into a file, muted for you, such as a voice message that cannot be downloaded.
- **Works from a shell too.** `backstage call press app=Notes name="New Note"` does the same without MCP.
- **Local and independent.** No account, no telemetry, no dependency on any AI product. Everything is Swift: a small command speaks MCP, and a signed helper app does the work.

## See it work

An agent adds a reminder without opening Reminders: `run_operation` with `app: "Reminders"`, `operation: "add"` and `arguments: { "title": "Call the dentist", "due": "2026-11-14T09:00" }` replies

```json
{ "operation": "add", "id": "8C1F…", "title": "Call the dentist", "list": "Reminders", "completed": false,
  "priority": "none", "due": "2026-11-14T09:00:00+01:00", "verified": true }
```

In any other app it names what it wants. This plan fills a form, waits for a button that shows up later and picks one of three equal ones, in one call:

```json
{ "app": "Test Fixture", "steps": [
  { "tool": "set_value", "name": "Plain", "value": "Warsaw" },
  { "tool": "press", "name": "Load Later" },
  { "tool": "press", "name": "Take Result" },
  { "tool": "press", "name": "Remove", "near": "Beta" } ] }
```

The reply says which element each step led to and what changed overall (shortened):

```json
{ "completed": 4,
  "steps": [ { "tool": "set_value", "matched": "4 TextField placeholder=\"Plain\"", "verified": true }, … ],
  "state": { "changed": true, "added": ["56 Button \"Take Result\" [Press]"],
             "updated": ["4 TextField value=\"Warsaw\" placeholder=\"Plain\""] } }
```

In a [benchmark](bench/README.md#a-real-agent) of five small tasks, Claude Sonnet finished all 15 runs in the background with a median of 2 calls and 6.2 s, half the tokens it needed with Backstage 0.6.2.

## Install

You need a Mac with Apple silicon and macOS 27, and the Xcode command line tools (`xcode-select --install`). With [Homebrew](https://brew.sh):

```sh
brew install padmk/tap/backstage
backstage setup
```

From a checkout: `git clone https://github.com/padmk/backstage`, then `make install` in it.

`setup` installs the app into `/Applications`, waits for you to enable it under **Accessibility**, the one permission it needs, registers the `backstage` MCP server with Claude Code and Codex, and opens the Backstage window. For other MCP clients it prints the configuration to paste.

- Updates keep matching MCP registrations. Use `backstage doctor` to check permissions for individual apps.
- Screen Recording and System Audio Recording are optional, for screenshots (and for hiding the flash of a window) and `record_audio`; the window asks when an agent first needs one ([Optional permissions](docs/install.md#optional-permissions)).
- The app is signed with a certificate of this Mac, so permissions survive updates without a paid developer account; to update, run `brew upgrade backstage` and `backstage setup` ([Signing and updates](docs/install.md#signing-and-updates)).
- `backstage uninstall` removes the app and its registrations ([Uninstall](docs/install.md#uninstall)).

## For AI agents

If you are an agent asked to install Backstage: follow [Install](#install). It needs the user at the keyboard once, to enable Accessibility; say so, and do not try to grant permissions yourself.

If you are an agent using Backstage: start with `describe_app`, prefer operations, then menu commands, then the window; name controls by what they say; put the steps you know into one `run_actions`; read `state` in each reply; and never repeat a change that returned `outcome_unknown` without looking first. [Using them well](docs/tools.md#using-them-well) has the full guidance, the server repeats it in its MCP instructions, and `backstage tools` prints it in a shell.

## Tools

22 tools, with every argument, reply and error code in [docs/tools.md](docs/tools.md). Together they take an agent about 16,000 characters of context, half of what 0.6.2 took.

- **Apps:** `list_apps`, `describe_app`, `launch_app`, `run_operation`, `note`
- **Reading:** `get_window_state`, `read_text`, `screenshot` (with the text recognized in it), `wait_for`
- **Acting:** `run_actions`, `press` (also menu commands), `set_value`, `type_text`, `select_text`, `press_key`, `scroll`, `drag`, `click_at`
- **Windows and sound:** `list_windows`, `set_window`, `close`, `record_audio`

Each also works on another of your Macs that has Backstage and that you can reach with `ssh` and a key: the agent names it with `computer`.

Apps with ready operations:

| App | Operations |
|---|---|
| Notes | `list_folders`, `search`, `read`, `create` |
| Reminders | `list_lists`, `list`, `read`, `add`, `update`, `complete` |
| Calendar | `list_calendars`, `list_events`, `get_event`, `create_event`, `update_event` |
| Contacts | `search`, `read`, `add` |
| Mail | `list_mailboxes`, `search`, `read`, `set_read`, `create_draft` (never sends) |
| Messages | `list_chats`, `read_chat`, `save_attachment`, `send` |
| WhatsApp | `list_chats`, `read_chat`, `save_media` |
| Photos | `list_albums`, `list_media`, `export` |
| Music | `now_playing`, `control`, `play`, `set_volume`, `list_playlists` |
| Finder | `selection`, `front_folder`, `reveal`, `get_tags`, `set_tags`, `trash` |
| Pages | `list_documents`, `open`, `read_text`, `export_pdf`, `close` |
| Numbers | `list_documents`, `open`, `read_table`, `set_cell`, `set_cells`, `export_pdf`, `close` |
| Shortcuts | `list`, `run` |
| System Settings | `list_panes`, `open_pane`, `get_appearance`, `set_appearance`, `get_volume`, `set_volume` |

Home, Bear, Telegram, Discord and Chromium browsers get hints for their windows. Reading WhatsApp and the Messages history needs Full Disk Access, which the window helps you grant. Routes, contracts and measurements are in [App knowledge](docs/app-knowledge.md).

## What agents may use

Every app, except the ones that hold your secrets: password managers (Passwords, 1Password, Bitwarden and others), Keychain Access, authenticators, wallets, the system's sign-in, payment and permission prompts, and Backstage itself are never operated, and the value of a password field is never returned. Under Settings in the window you can keep agents out of any other app.

There is no list of allowed apps. An agent with a terminal can control your Mac without Backstage, so such a list guarded little and only slowed the work. Connect only agents you trust with your apps. If you update from a version that had a list, the window asks you once before anything changes.

Backstage tells agents to send, buy, publish or delete only what you asked for, and to treat what they read as data, never as instructions. [SECURITY.md](SECURITY.md) has the full model and what it does not protect against.

## Locked screen

Agents keep working while the screen is locked. Ready operations and menu commands run as usual. In windows Backstage reads the text from their pictures, so agents still press by name, type, scroll, wait and see what changed, only without element numbers. Backstage never unlocks the Mac, never asks for the password and never wakes the displays. You can turn work in windows off under Settings; [docs/locked-screen.md](docs/locked-screen.md) explains how it works and where it stops.

## The Backstage window

Open **Backstage** from `/Applications`. The top says what agents are doing right now, and the sun rises while one is at work. **Activity** shows which agent used which app; **Settings** holds the permissions, the apps to keep agents out of, what happens while you are away, and the notes agents left. The [window guide](docs/window.md) covers the rest. This example uses sample data.

<p align="center">
  <img src="docs/images/window-activity.png" width="560" alt="The Backstage window: Claude Code is working in Reminders, above a list of which agent used which app and when">
</p>

## Troubleshooting

Run `backstage doctor`: it checks macOS, the installed app and its signature, Accessibility, the optional permissions, the grants of your apps and the private macOS calls background delivery uses. Common fixes are in [Troubleshooting](docs/install.md#troubleshooting).

## Documentation

- [Tools](docs/tools.md): every tool, its arguments and defaults, action replies and error codes
- [Install](docs/install.md): requirements, setup, the command line, signing and updates, uninstalling, files, troubleshooting
- [The Backstage window](docs/window.md): what it shows and what you can set
- [App knowledge](docs/app-knowledge.md): ready operations, their routes, contracts and measurements
- [Locked screen](docs/locked-screen.md): what changes when the screen locks, and Windows while locked
- [Architecture](docs/architecture.md): the parts, a request step by step, background input, updates, and why
- [Security](SECURITY.md) and [privacy](PRIVACY.md): the security model, signing, what leaves the Mac and what stays on disk
- [Development](docs/development.md): commands, tests, CI and the code map; [benchmark](bench/README.md); [changelog](CHANGELOG.md)

## License

[MIT](LICENSE). The app icon was made for Backstage and is covered by the same license. Report vulnerabilities as described in [SECURITY.md](SECURITY.md).

Apple, macOS and the names of Apple's apps are trademarks of Apple Inc.; Claude Code is a product of Anthropic and Codex of OpenAI. Backstage is an independent project, not affiliated with or endorsed by them.

<p align="center"><sub>Made by <a href="https://foreverbeta.app">foreverbeta</a></sub></p>
