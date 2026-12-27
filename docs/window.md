# The Backstage window

Open **Backstage** from `/Applications`. The window follows the appearance of your Mac. Everything that widens or narrows what agents may do changes only here, never over the socket. The pictures use sample data.

<p align="center">
  <img src="images/window-settings.png" width="420" alt="Settings: opening at login and the menu bar, permissions, switches for when you are away, the apps agents are kept out of, app data, and notes agents left">
  <img src="images/window-activity.png" width="420" alt="Activity: Claude Code is working in Reminders, above a list of which agent used which app and when">
</p>

**The top** says what is going on in one line: which agent is working in which app, which agents are connected, or what is missing. The sun rises while an agent works.

**Waiting for you** shows above both tabs while something waits: the question about every app after an update from 0.6 or earlier, and permissions an agent needed, with Allow and Not Now. When a request arrives, the window opens behind your windows and its icon in the Dock bounces once; it never takes the focus from what you are doing.

**Settings**, where the window opens:

- **General.** Open at login and Show in menu bar, both off by default. The menu bar item shows what agents are doing.
- **Permissions.** Accessibility, which Backstage needs; Screen Recording, for screenshots; and System Audio Recording, for `record_audio`. Allow shows macOS's prompt; once macOS has been told no, Open Settings… opens the right pane and the row says what to turn on. Backstage notices the change by itself. For a grant that macOS gives only to a new process, it restarts once the running requests have finished and opens the window again.
- **When you are not at the Mac.** *Use the screen while I'm away* lets agents bring apps forward and use the pointer after 2 minutes without input, until you are back. It is off by default. *Work in windows while locked*, on by default, is explained in [Working while the screen is locked](locked-screen.md#windows-while-locked).
- **Keep agents out of.** Exclude any app, or allow it again. Password managers, wallets, sign-in and permission windows are always out.
- **Faster in these apps.** The macOS grants that ready operations use (Calendars, Reminders, Contacts, Photos, and Automation of Notes, Mail, Messages, Finder, Pages, Numbers, Music and System Events) for the apps on this Mac. WhatsApp and the Messages history need Full Disk Access, which macOS does not ask for: Add in Settings… opens its pane with a large Backstage icon to drag into the list.
- **What agents noted.** The short tips agents left about apps for later sessions, each with Remove.

**Activity** lists the first use of each app in each session, and your own changes, from the log [SECURITY.md](../SECURITY.md#the-activity-log) describes. The agent's name is the one it reports. Hover over a relative time for the date and time.

The app has a Dock icon only while this window is open. Otherwise it runs unseen and stops 2 minutes after the last client disconnects, unless Open at login or the menu bar item is on.
