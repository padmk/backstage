# Installing and running Backstage

This page covers what Backstage needs, what `setup` does, updates and signing, uninstalling, the command line, where files live and what to do when something does not work.

## Requirements

- A Mac with Apple silicon and macOS 27. It builds and installs on macOS 26 too, but has not been tried with real apps there. The app goes into `/Applications`, or into `~/Applications` for an account that cannot write there.
- The Xcode command line tools (`xcode-select --install`) to build it. Xcode itself is needed only for the tests.
- An MCP client: setup registers with Claude Code and Codex, and prints the configuration for any other.

## Setup

Run `backstage setup --help` to see usage. Only `setup` and `setup --no-register` start installation.

With Homebrew:

```sh
brew install padmk/tap/backstage
backstage setup
```

From a checkout:

```sh
git clone https://github.com/padmk/backstage
cd backstage
make install
```

Homebrew builds the app from the release's source with `make app`, keeps it in its own prefix and puts the `backstage` command on your `PATH`. It never writes outside its prefix or asks for a permission, so its notes after `brew install` and every `brew upgrade backstage` ask you to run `backstage setup`; after an upgrade, agents keep the previous version until you do. `make install` builds `build/Backstage.app` with Swift Package Manager and runs its setup. Either way, `setup`:

1. Installs the app into `/Applications` (or `~/Applications`), signed with a certificate of this Mac (see [Signing and updates](#signing-and-updates)). An app already installed in either place is updated where it is.
2. Opens System Settings and waits up to 3 minutes for you to enable Backstage under **Accessibility**, the one permission it needs. If it is not listed, drag it there from the Finder window setup opens. On macOS 27.3 and later the steps are [different](#macos-273-and-later), and setup prints them.
3. Registers `/Applications/Backstage.app/Contents/Helpers/backstage mcp` as the `backstage` MCP server with Claude Code (at user scope) and Codex, when they are installed, and prints the configuration for other clients. Sessions started after setup see the tools.
4. On the first install, opens the Backstage window on its Settings tab. An update opens nothing.

Updating checks the permissions of Backstage itself. The Automation grants of other apps are checked by `backstage doctor`, so an unresponsive app cannot hold up installation through that check.

Setup keeps an entry that already runs the installed command with the single argument `mcp`, including custom options. It leaves a disabled Codex entry disabled. A stale command is replaced through the client's CLI. Use `--no-register` to manage both entries yourself.

| Command | Effect |
|---|---|
| `make app` | Build `build/Backstage.app` only, signed ad hoc |
| `build/Backstage.app/Contents/Helpers/backstage setup --no-register` | Install without registering with Claude Code or Codex |

For any other MCP client, use the stdio server setup prints:

```json
{
  "args" : [
    "mcp"
  ],
  "command" : "/Applications/Backstage.app/Contents/Helpers/backstage"
}
```

### Optional permissions

**Screen Recording** and **System Audio Recording** are optional. `screenshot` (and `get_window_state` with `screenshot: true`) uses Screen Recording, for web pages and apps that show no elements, and Backstage itself does to [keep a window of a hidden app from flashing up](architecture.md#acting-in-the-background); only `record_audio` uses System Audio Recording, to record what an app plays, such as a voice message that cannot be downloaded. You do not need to set them up in advance: the first time an agent needs one, the Backstage window opens with an Allow button for it under Waiting for you. Allow either at any time under Settings.

Ready operations need the macOS grants of their apps (Automation, Reminders, Calendars, Contacts, Photos). Allow them under Settings > Faster in these apps, while you are at the Mac; during a task a missing one answers `permission_missing` instead of showing a prompt. WhatsApp's operations and the Messages history need Full Disk Access, which macOS never asks for: the window opens its pane with an icon to drag into the list. See [The Backstage window](window.md).

### macOS 27.3 and later

Setup and the Allow button in the window open the right pane. There:

1. Press **+** and choose Backstage under **Recently Requested**. It stays there for a short while; later, use **Choose App…** and pick it in Applications.
2. Choose **Override System Protections**. **Choose Apps** limits Backstage to the apps you pick.
3. Press **OK** at each item, then **Allow System & App Protection Override**, and confirm with your password or Touch ID.

macOS offers no shorter way: it shows a direct Allow question only for assistive apps approved by Apple. An app that needed no steps after the update to 27.3 had its grant from before.

A new grant is given under Privacy & Security > System & App Protection Override, for the whole Mac or for apps you choose ([Apple](https://developer.apple.com/news/?id=oqng0zjk)). A grant from before the update stays and covers every app. With chosen apps, each is set to **Always** or **Ask First**. When an agent needs an app that is set to Ask First or is not on the list, Backstage has macOS ask you, once for each app while it runs, and waits up to 20 seconds for your answer. Without your agreement the agent gets `permission_missing` with the app's name.

Measured on 22 December 2026 on macOS 27.3.1 with version 0.7.0: reading, pressing, setting a value, typing, a click, a key, scrolling, dragging and a screenshot, in two test apps, checked against the apps' own logs.

| Grant | The app you chose | Another app |
|---|---|---|
| From before the update | All 9 work | All 9 work |
| Control Your Entire Mac and All Apps | All 9 work | All 9 work |
| Chosen app, Always | All 9 work, no question | Nothing gets through |
| Chosen app, Ask First, after you agree | All 9 work | Nothing gets through |

No action was reported as done that was not.

### The command

The `backstage` command lives inside the app, at `/Applications/Backstage.app/Contents/Helpers/backstage`; MCP clients run it with `mcp`. Homebrew links its own copy onto your `PATH`. From a checkout, link the installed one to use it by name, for example `ln -s /Applications/Backstage.app/Contents/Helpers/backstage ~/.local/bin/backstage`.

| Command | What it does |
|---|---|
| `backstage setup [--no-register]` | Install or update the app, ask for Accessibility, register with Claude Code and Codex |
| `backstage doctor` | Check this Mac (see [Troubleshooting](#troubleshooting)) |
| `backstage tools [tool]` | What agents can do, and how to call it from a shell |
| `backstage call <tool> [name=value …]` | Run one tool ([From a shell](tools.md#from-a-shell)) |
| `backstage uninstall [--reset]` | Remove the app, its login item and its MCP registrations; `--reset` also its data |
| `backstage mcp` | Serve MCP over stdio (MCP clients run this) |
| `backstage version` | Print the version |

## Signing and updates

macOS ties permissions to the app's signature. The first setup creates a certificate of this Mac in a keychain of its own and signs the installed app with it, so the permissions survive updates without a paid Apple developer account, as long as the certificate stays. Any process running as you can use that certificate; [SECURITY.md](../SECURITY.md#signing) explains what that means.

To update, run `brew upgrade backstage` (or pull and `make install`), then `backstage setup`. Setup copies the new bundle next to the installed one, signs the copy and swaps the two in one step, so the registered path never disappears. Running client sessions move to the new version on their next request, without a restart, when both versions hand sessions over the same way; element numbers from before then need a new read. When an update changes that (the CHANGELOG says so), running sessions keep the earlier version and agents need a new session to use the new one. Nothing changes the installed app but an explicit setup. How the handoff works is in [Builds and updates](architecture.md#builds-and-updates).

## Uninstall

Run `backstage uninstall --help` to see usage. Extra or unknown arguments stop the command before it changes anything.

`backstage uninstall` quits the app, turns off its login item and menu bar item, removes its MCP registrations from Claude Code and Codex and moves the app to the Trash; the settings, notes and certificate stay for a later install. `backstage uninstall --reset` removes those too, after you type `yes`, and resets the app's macOS permissions and the defaults macOS keeps for it. With Homebrew, run it before `brew uninstall backstage`, which does not touch the copy in Applications.

## Files

Backstage keeps its files at the XDG defaults, in `0700` directories. The `XDG_*` variables are not read, because the app also starts from launchd, at login or from the Finder, without the shell's environment.

| Path | Holds |
|---|---|
| `/Applications/Backstage.app` (or `~/Applications`) | The app, and the command in `Contents/Helpers/backstage` |
| `~/.config/backstage/app-notes.json` | Notes agents left about apps (`0600`) |
| `~/.config/backstage/approvals.json` | The app list of 0.6 and earlier, read only until you agree that agents may use every app (`0600`) |
| `~/.config/backstage/settings.json` | The window's switches, the apps you excluded, and which apps' data macOS has been asked about (`0600`). One that cannot be read is kept as `settings.json.unreadable` when new settings are written |
| `~/.local/share/backstage/` | The signing keychain `signing.keychain-db`, the certificate's hash in `signing.identity`, and the setup lock `setup-lock` |
| `~/.local/state/backstage/` | The socket `helper.sock`, the start lock, the activity log `decisions.jsonl`, the count `element-range` and `recognition-build`, the build text recognition was prepared for (`0600`) |

Copies an agent asked for and recordings live in private folders in the system's temporary folder; [PRIVACY.md](../PRIVACY.md#what-stays-on-disk) lists them. Outside these places, macOS keeps what it owns: the permissions, the login item (Open at login) and the app's defaults.

## Troubleshooting

`backstage doctor` checks macOS, the installed app and its signature, Accessibility, Screen Recording, System Audio Recording, the grants ready operations use and the private macOS calls background delivery uses. It exits with 1 when a required check fails; optional ones are marked `--`. A fix it names, such as `setup` after `brew upgrade backstage`, runs the build you ran `doctor` from: by its name when the first `backstage` on your PATH leads to that build, through a link or Homebrew's wrapper script, otherwise by its full path.

| Symptom | Fix |
|---|---|
| A permission shows as enabled but `doctor` says missing | Remove the entry with `-` in Settings, then run `backstage setup` |
| `setup` opens no prompt | macOS asks once per service. Enable the app in the pane `setup` opens |
| `not_confirmed` | You updated from a version with a list of allowed apps. Open Backstage and answer the question in the window |
| `stale_element` or `unknown_element` | Read the window again |
| `screen_locked` | The agent can act by name or point instead of element number, or use menu commands and operations; check **Work in windows while locked** under Settings. See [Working while the screen is locked](locked-screen.md) |
| `Backstage is not installed. Run: backstage setup` | The command had to start the app, but none is installed in Applications, as with Homebrew's copy before the first `backstage setup` or after `backstage uninstall`: run `backstage setup` |
| `This backstage command belongs to another build` | The session runs a command from another build that could not hand its session to the installed one (a build that declares another handoff revision): restart the session |
| The tools do not show in a client after the first setup | Start a new session: clients load MCP servers when a session starts |
