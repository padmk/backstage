// Every string of the Backstage window and its menu bar item, in one place.

enum ControlTexts {
  static let activityTab = "Activity", settingsTab = "Settings"

  // MARK: The headline

  static let ready = "Ready"
  static func working(_ client: String, in app: String) -> String { "\(client) is working in \(app)" }
  static let needsAccessibility = "Backstage needs Accessibility"
  static let needsAccessibilityDetail = "It lets agents read windows, click and type."
  static let waitingForAnswer = "One question before agents go on"
  static func connected(_ names: [String]) -> String {
    names.isEmpty ? "No agent is connected." : names.formatted(.list(type: .and)) + (names.count == 1 ? " is connected." : " are connected.")
  }

  // MARK: Waiting for the user

  static let confirmTitle = "Agents may now use every app"
  static let confirmDetail = "Backstage no longer keeps a list of allowed apps. Password managers, sign-in and permission windows stay out of reach, and you can exclude any app in Settings. Agents can also reach your other Macs that ssh reaches without a password, and work in windows while the screen is locked. Until you agree, only what you allowed before works."
  static let confirm = "Agree"
  static let requestsHeading = "Waiting for you"
  static func askedFor(_ client: String, _ purpose: String) -> String { "\(client) asked for this. \(purpose)" }
  static let notNow = "Not Now"

  // MARK: Activity

  static let noActivity = "Nothing yet"
  static let noActivityDetail = "Ask your agent to do something in an app, such as\n“Add milk to my Reminders”."
  static let activityNote = "First use of each app in a session. Stays on this Mac."
  static func event(_ event: String, by client: String, target: String) -> String {
    switch event {
    case "used": "\(client) used \(target)"
    case "excluded": "You excluded \(target)"
    case "included": "You allowed \(target) again"
    case "every_app_confirmed": "You let agents use every app"
    case "locked_windows_on": "You turned on “\(windowsWhileLocked)”"
    case "locked_windows_off": "You turned off “\(windowsWhileLocked)”"
    case "away_on": "You turned on “\(screenWhenAway)”"
    case "away_off": "You turned off “\(screenWhenAway)”"
    // Written by versions through 0.6, which kept a list of allowed apps.
    case "added", "computer_added": "\(client) added \(target)"
    case "removed", "computer_removed": "\(client) removed \(target)"
    case "every_app_on": "\(client) allowed every app"
    case "every_app_off": "\(client) allowed only the listed apps"
    default: "\(target) (\(event), \(client))"
    }
  }
  static let you = "You", anAgent = "An agent"

  // MARK: Settings

  static let permissions = "Permissions"
  static let accessibility = "Accessibility", accessibilityPurpose = "Read windows, click and type. Required."
  static let accessibilityForChosenApps = "Only for the apps you chose in System Settings"
  static let allowEveryApp = "Allow Every App"
  // The names are macOS 27.3's own.
  static let overrideInSettings = "In System Settings, press +, choose Backstage, then Override System Protections. This updates by itself."
  static let everyAppInSettings = "In System Settings, open Backstage and turn on Control Your Entire Mac and All Apps."
  static let allow = "Allow", allowed = "Allowed", asking = "Waiting…", openSettings = "Open Settings…"
  static let waitingForMacOS = "Waiting for macOS…"
  static let turnOnInSettings = "In System Settings, turn on Backstage. This updates by itself."

  static let appData = "Faster in these apps"
  static let appDataNote = "Allow one, and agents read and change its data directly, without its window."
  static func allowedApps(_ names: [String]) -> String { "Allowed: " + names.formatted(.list(type: .and)) }
  static let unknownUntilOpen = "Unknown until the app is open"
  static let needsFullDiskAccess = "Needs Full Disk Access, which macOS does not ask for"
  static let addInSettings = "Add in Settings…"
  static let dragIntoList = "Drag into the Full Disk Access list in System Settings"
  static func dragTitle(_ name: String) -> String { "Let Backstage read \(name)" }
  static let dragSteps = "Drag this icon into the Full Disk Access list in System Settings, then turn it on. Or click + there and choose Backstage."
  static let done = "Done"

  static let keptOut = "Keep agents out of"
  static let keptOutNote = "Password managers, wallets, sign-in and permission windows are always out. An agent with a terminal can get around this list."
  static let nothingKeptOut = "No other apps"
  static let exclude = "Exclude App…", allowAgain = "Allow Again"
  static let cannotExclude = "This app has no identifier, so it cannot be excluded.", saveFailed = "The change could not be saved."

  static let whenAway = "When you are not at the Mac"
  static let screenWhenAway = "Use the screen while I’m away"
  static let screenWhenAwayDetail = "After 2 minutes without input, agents may bring apps forward and use the pointer. They stop when you are back."
  static let windowsWhileLocked = "Work in windows while locked"
  static let windowsWhileLockedDetail = "Agents read windows from their pictures and act in them. The Mac stays locked and the displays stay asleep."

  static let notes = "What agents noted"
  static let notesNote = "Agents keep short tips about apps for the next session."
  static let remove = "Remove"

  static let background = "Backstage itself"
  static let openAtLogin = "Open at login", openAtLoginDetail = "Starts unseen, so the first request is faster."
  static let loginNeedsApproval = "Waiting for your approval in Login Items.", openLoginItems = "Open Login Items…"
  static let loginUnavailable = "Available when Backstage is in Applications."
  static func loginFailed(_ reason: String) -> String { "Could not change this: \(reason)." }
  static let showInMenuBar = "Show in menu bar", showInMenuBarDetail = "What agents are doing, one click away."
  static func version(_ name: String, _ number: String) -> String { "\(name) \(number)" }

  static let openBackstage = "Open Backstage"
}
