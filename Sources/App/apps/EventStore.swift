// The event store behind Reminders and Calendar, and the time format their operations share. EventKit
// reaches the data directly, so these operations touch no app.

import EventKit

private let accessRequestSeconds = 170

// The store operations use, and one of its own for reading back what they saved.
private struct EventStores {
  // The kinds of data these stores were made with full access to. A store made before a grant does not see the
  // accounts, also when the user grants it later in System Settings rather than through Backstage's prompt.
  let granted: Set<EKEntityType>
  let main: EKEventStore
  let checking: EKEventStore

  init() {
    // Read before the stores are made, so a grant in between counts as missing and makes them again.
    granted = Set([EKEntityType.event, .reminder].filter { EKEventStore.authorizationStatus(for: $0) == .fullAccess })
    main = EKEventStore()
    checking = EKEventStore()
  }
}

// One operation at a time, because the store is shared and saving is not safe to interleave.
private let stores = Exclusive(EventStores())

// `confirming` gives the checking store emptied of cached objects, so a read-back sees what was saved rather than the
// object still in memory.
func withEventStore<T>(_ type: EKEntityType, _ work: (_ store: EKEventStore, _ confirming: () -> EKEventStore) throws -> T) throws -> T {
  try stores.withLock { stores in
    // The wait for the lock can outlast a cancel; nothing has changed yet.
    try currentConnection()?.throwIfStopped()
    do {
      try requireAccess(to: type)
    } catch {
      // Access was taken away since the stores were made: the next grant must find them made without it.
      if stores.granted.contains(type) { stores = EventStores() }
      throw error
    }
    if !stores.granted.contains(type) { stores = EventStores() }
    let checking = stores.checking
    return try work(stores.main) {
      checking.reset()
      return checking
    }
  }
}

// Only the user's choice in Backstage asks (requestEventAccess); an operation that finds no answer yet fails
// with what to do.
private func requireAccess(to type: EKEntityType) throws {
  let pane = type == .reminder ? "Reminders" : "Calendars"
  switch EKEventStore.authorizationStatus(for: type) {
  case .fullAccess: return
  case .notDetermined: throw grantMissing(pane)
  default: throw accessDenied(pane)
  }
}

private func accessDenied(_ pane: String) -> HelperError {
  HelperError(code: "access_denied", message: "macOS does not let Backstage use \(pane). Allow full access in System Settings > Privacy & Security > \(pane) > Backstage, then try again.")
}

// Finds a list or calendar by identifier or by an exact title that only one has.
func calendar(_ query: String, among calendars: [EKCalendar], kind: String) throws -> EKCalendar {
  if let match = calendars.first(where: { $0.calendarIdentifier == query }) { return match }
  let named = calendars.filter { $0.title == query }
  guard !named.isEmpty else { throw HelperError(code: "not_found", message: "There is no \(kind) \(query). Use the list operation for ids.") }
  guard named.count == 1 else { throw HelperError(code: "ambiguous", message: "Several \(kind)s are named \(query). Give its id.") }
  return named[0]
}

func requireWritable(_ calendar: EKCalendar, kind: String) throws {
  guard calendar.allowsContentModifications else {
    throw HelperError(code: "not_allowed", message: "The \(kind) \(calendar.title) is read-only.")
  }
}

func describe(_ calendar: EKCalendar, isDefault: Bool) -> JSON {
  ["id": calendar.calendarIdentifier, "title": calendar.title, "account": calendar.source?.title ?? "", "writable": calendar.allowsContentModifications, "default": isDefault]
}

// MARK: Times

// ISO dates are Gregorian whatever calendar the user prefers, in this Mac's time zone.
var isoCalendar: Calendar { gregorian(in: .current) }

private func gregorian(in zone: TimeZone) -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = zone
  return calendar
}

struct Moment {
  let date: Date
  // A date with no time of day, such as 2026-11-05.
  let isDay: Bool
}

// Formatters are slow to make and a long listing formats every row, so each one is made once per format and time
// zone, and used under the lock, since a formatter holds state.
private let formatters = Exclusive<[String: DateFormatter]>([:])
private let isoFormatters = Exclusive<[String: ISO8601DateFormatter]>([:])

private func withFormatter<T>(_ format: String, in zone: TimeZone, _ body: (DateFormatter) -> T) -> T {
  formatters.withLock { cache in
    let key = format + "|" + zone.identifier
    if let formatter = cache[key] { return body(formatter) }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.dateFormat = format
    cache[key] = formatter
    return body(formatter)
  }
}

private func withISOFormatter<T>(_ options: ISO8601DateFormatter.Options, in zone: TimeZone, _ body: (ISO8601DateFormatter) -> T) -> T {
  isoFormatters.withLock { cache in
    let key = "\(options.rawValue)|" + zone.identifier
    if let formatter = cache[key] { return body(formatter) }
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = zone
    formatter.formatOptions = options
    cache[key] = formatter
    return body(formatter)
  }
}

// ISO 8601: a date, or a date and time with or without an offset; without one it is local time.
func moment(_ text: String, key: String, in zone: TimeZone = .current) throws -> Moment {
  // From the date's parts, because where the clock changes at midnight, that midnight does not exist and a
  // formatter refuses the day; the calendar gives its first moment instead.
  if text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil {
    let parts = text.split(separator: "-").compactMap { Int($0) }
    let calendar = gregorian(in: zone)
    if parts.count == 3 {
      let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
      if components.isValidDate(in: calendar), let day = calendar.date(from: components) { return Moment(date: day, isDay: true) }
    }
  }
  // A time with an offset names its own zone, so the zone these parse in does not matter; GMT is ISO8601DateFormatter's own.
  for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
    if let date = withISOFormatter(options, in: TimeZone(secondsFromGMT: 0)!, { $0.date(from: text) }) { return Moment(date: date, isDay: false) }
  }
  for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
    if let date = withFormatter(format, in: zone, { $0.date(from: text) }) { return Moment(date: date, isDay: false) }
  }
  throw HelperError(code: "invalid_arguments", message: "\(key) must be an ISO 8601 date or time, such as 2026-11-05 or 2026-11-05T14:30.")
}

func timeText(_ date: Date) -> String {
  withISOFormatter([.withInternetDateTime], in: .current) { $0.string(from: date) }
}

func dayText(_ date: Date) -> String { withFormatter("yyyy-MM-dd", in: .current) { $0.string(from: date) } }

// MARK: Access, for the App Access list

func eventAccessState(_ type: EKEntityType) -> GrantState {
  switch EKEventStore.authorizationStatus(for: type) {
  case .fullAccess: .granted
  case .notDetermined: .notAsked
  default: .denied
  }
}

// Shows macOS's prompt when it has not asked yet. The wait for the user's answer holds no lock, so operations
// do not queue behind the prompt; the stores are replaced afterwards, since one made before the grant does
// not see the accounts.
func requestEventAccess(_ type: EKEntityType) {
  guard EKEventStore.authorizationStatus(for: type) == .notDetermined else { return }
  let answered = DispatchSemaphore(value: 0)
  let asking = EKEventStore()
  let completion: @Sendable (Bool, Error?) -> Void = { _, _ in answered.signal() }
  if type == .reminder { asking.requestFullAccessToReminders(completion: completion) } else { asking.requestFullAccessToEvents(completion: completion) }
  _ = answered.wait(timeout: .now() + .seconds(accessRequestSeconds))
  stores.withLock { $0 = EventStores() }
}
