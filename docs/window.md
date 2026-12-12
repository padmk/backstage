# The Backstage window

Open **Backstage** from `/Applications`. Choose Apps, Setup or Activity in the sidebar. The window follows the appearance of your Mac and resizes in both directions. The bottom of the sidebar shows the current access mode. Only this window can add an app to the list. The pictures below use sample data.

<p align="center">
  <img src="images/window-apps.png" width="720" alt="The Apps tab: Allow every app is off, and Finder, Notes, Preview, Reminders and TextEdit are on the list of apps agents may use">
</p>

<p align="center">
  <img src="images/window-setup.png" width="720" alt="The Setup tab: Open at login, Show in menu bar and Windows while locked under Background; Accessibility and Screen Recording allowed and System Audio Recording with an Allow button; the grants of the listed apps, with Add in Settings buttons for the Messages history and WhatsApp, which need Full Disk Access">
  <img src="images/window-activity.png" width="720" alt="The Activity tab: which agent first used which app, and changes to the list and the switches, with relative times">
</p>

- **Waiting for you**, above every tab while something waits: apps asked for from the command line or by an agent, with Add and Decline, and permissions an agent needed, with Allow and Not Now. Nothing changes until you choose. When a request arrives, the window comes forward once and takes the first click, so one click on Add or Allow acts.
- **Apps:** Allow every app (any app except password managers, authenticators, wallets, login and permission windows, and Backstage), and otherwise the list of apps agents may use, with Add App… and Remove. Far-reaching apps carry their warning. While Allow every app is on, the list folds away and is kept for when it goes off. While an app's ready operations wait for a macOS grant, a line here leads to Setup, and Setup shows a warning symbol. When you have more than six apps, search by name or bundle ID. Searching changes only the view.
- **Setup:**
  - Under macOS permissions: Accessibility, which Backstage needs; Screen Recording, which is optional and used for screenshots, for web pages and apps that show no elements; and System Audio Recording, which is optional and used only by `record_audio`. Each has one button: Allow shows macOS's prompt; once macOS has been told no, or while the user is in System Settings for it, Open Settings… opens the right pane there and the row says what to turn on. Backstage notices the change by itself; for a grant that macOS gives only to a new process, it turns new requests away with `restarting`, restarts itself once the running ones have finished and opens the window again.
  - Under App access: an Allow button for each macOS grant that the listed apps' ready operations use (Calendars, Reminders, Contacts, Photos, and Automation of Notes, Mail, Messages, Finder, Pages, Numbers, Music and System Events); all of them while Allow every app is on. Once macOS has answered, only System Settings can change the answer, so a declined grant offers Open Settings… instead. The WhatsApp and Messages history rows offer Add in Settings…, which opens Full Disk Access with a panel holding a large Backstage icon to drag into the list; the panel closes once the grant is on.
  - Under Background: Open at login and Show in menu bar (off by default; its menu shows whether Backstage is ready, which agents are connected and either the selected apps or the all-apps setting), both available in the copy in `/Applications`; and Windows while locked (off by default, see [Working while the screen is locked](locked-screen.md#windows-while-locked)).
  - The window opens here while Accessibility is missing.
- **Activity:** which agent first used which app in each session, changes to the list, and changes to Allow every app and Windows while locked, from the log [SECURITY.md](../SECURITY.md#design) describes. The agent's name is the one its MCP client reports, kept to one line of at most 40 characters. Choose All, App use or Changes to filter the latest 50 entries. Hover over a relative time for the date and time.

The app has a Dock icon only while this window is open. Otherwise it runs unseen and stops 2 minutes after the last client disconnects, unless Open at login or the menu bar item is on. A launch at login stays unseen.
