// Reading the macOS Accessibility API, and the numbers that let agents refer to elements.

import AppKit
import ApplicationServices
import Synchronization

let maxTextLength = 300

// Whether macOS trusts this app with Accessibility for every app, asking for it when it does not. Before 27.3 macOS shows
// a prompt that points to System Settings. Since then it shows none (its log says notEntitled: the direct question is for
// assistive apps Apple approves), but the pane's + lists the app under Recently Requested. The key is the value of
// kAXTrustedCheckOptionPrompt, a C global variable that strict concurrency checking does not let Swift read.
func isTrustedAskingForAccessibility() -> Bool {
  var options: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
  if let targetOption { options[targetOption] = allApps }
  return AXIsProcessTrustedWithOptions(options as CFDictionary)
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

// An attribute's value as the app answered: a value, nothing (the element lacks the attribute or it has no value),
// or no answer the caller can trust. Checks that refuse what they cannot see tell the last two apart. Observed on
// macOS 27.2 in Finder, Signal and Brave: elements without children answer kAXChildren with an empty list or, also
// in a batched read, noValue (-25212); an application element answers kAXParent with noValue or
// attributeUnsupported (-25205). Both are absent here, so ordinary trees and menus read in full.
enum AttributeRead {
  case value(AnyObject)
  case absent
  case unreadable(AXError)

  init(_ result: AXError, _ value: AnyObject?) {
    switch result {
    case .success: self = value.map(AttributeRead.value) ?? .absent
    case .noValue, .attributeUnsupported: self = .absent
    default: self = .unreadable(result)
    }
  }
}

func readAttribute(_ element: AXUIElement, _ name: String) -> AttributeRead {
  var value: AnyObject?
  let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
  return AttributeRead(result, value)
}

// A Core Foundation value as its type, or nil when it is of another. Swift cannot check a cast to a Core Foundation
// type, so the type ids are compared first; this is the one place that casts to one.
func cfCast<T: AnyObject>(_ value: AnyObject?, to type: T.Type, typeID: CFTypeID) -> T? {
  guard let value, CFGetTypeID(value) == typeID else { return nil }
  return (value as! T) // swiftlint:disable:this force_cast
}

// An attribute that holds an element, such as a window or a parent.
func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
  cfCast(attribute(element, name), to: AXUIElement.self, typeID: AXUIElementGetTypeID())
}

func axValue(_ value: AnyObject?) -> AXValue? { cfCast(value, to: AXValue.self, typeID: AXValueGetTypeID()) }

func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
  guard let text = attribute(element, name) as? String, !text.isEmpty else { return nil }
  return text
}

// Unlike stringAttribute, this tells an empty text from no text.
func textAttribute(_ element: AXUIElement, _ name: String) -> String? {
  attribute(element, name) as? String
}

func boolAttribute(_ element: AXUIElement, _ name: String) -> Bool {
  optionalBoolAttribute(element, name) ?? false
}

// Unlike boolAttribute, this tells a failed read from false, for a check that false would wrongly pass.
func optionalBoolAttribute(_ element: AXUIElement, _ name: String) -> Bool? {
  attribute(element, name) as? Bool
}

func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
  var settable = DarwinBoolean(false)
  return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
}

// Raising a window would bring it over the user's work, so agents neither see that action nor can run it.
private let unavailableActions: Set<String> = ["AXShowDefaultUI", "AXShowAlternateUI", kAXRaiseAction]

// An empty list permits a press to fall back to a click. A failed read cannot establish that this is safe.
func actions(of element: AXUIElement) -> [String]? {
  var names: CFArray?
  guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return nil }
  return list.filter { !unavailableActions.contains($0) }
}

private let frameAttributeNames = [kAXPositionAttribute, kAXSizeAttribute]

func frame(of element: AXUIElement) -> CGRect? {
  let attrs = ElementAttributes(of: element, names: frameAttributeNames)
  guard let positionValue = attrs.value(kAXPositionAttribute),
    let sizeValue = attrs.value(kAXSizeAttribute)
  else { return nil }
  var position = CGPoint.zero
  var size = CGSize.zero
  guard let positionValue = axValue(positionValue), let sizeValue = axValue(sizeValue),
    AXValueGetValue(positionValue, .cgPoint, &position),
    AXValueGetValue(sizeValue, .cgSize, &size)
  else { return nil }
  // The app reports these itself; a frame that is not a number or lies beyond any screen counts as none.
  let frame = CGRect(origin: position, size: size)
  return isPlausibleGeometry(frame) ? frame : nil
}

private func flattened(_ text: String) -> String {
  text.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\"", with: "\\\"")
}

func clamped(_ text: String) -> String {
  let flat = flattened(text)
  return flat.count > maxTextLength ? String(flat.prefix(maxTextLength)) + "…" : flat
}

func isClamped(_ text: String) -> Bool { flattened(text).count > maxTextLength }

func describeValue(_ value: AnyObject?) -> String? {
  switch value {
  case let text as String: return text.isEmpty ? nil : clamped(text)
  case let number as NSNumber: return number.stringValue
  case let date as Date: return localTime(date, "yyyy-MM-dd HH:mm:ss")
  default: return nil
  }
}

// A date picker's value, in this Mac's time zone, as set_value takes it back.
private func localTime(_ date: Date, _ format: String) -> String { dateFormatter(format).string(from: date) }

private func dateFormatter(_ format: String) -> DateFormatter {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.dateFormat = format
  return formatter
}

// A date with a time, or one of them alone, which leaves the other as it is in `current`. Nil for any other text.
func date(from text: String, keeping current: Date) -> Date? {
  let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "T", with: " ")
  let day = localTime(current, "yyyy-MM-dd"), time = localTime(current, "HH:mm:ss")
  for whole in [text, "\(text) \(time)", "\(day) \(text)"] {
    for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
      if let date = dateFormatter(format).date(from: whole) { return date }
    }
  }
  return nil
}

func axFailure(_ result: AXError, _ doing: String) -> HelperError {
  switch result {
  case .invalidUIElement:
    return HelperError(code: "stale_element", message: "The element is gone. Read the window state again.")
  case .apiDisabled:
    return HelperError(code: "permission_missing", message: "Accessibility is not granted to Backstage. Ask the user to open Backstage and allow it under Settings.")
  case .cannotComplete:
    return HelperError(code: "outcome_unknown", message: "The app did not answer while \(doing). The action may have worked, for example if it opened a dialog. Read the state before trying again.")
  default:
    return HelperError(code: "action_failed", message: "\(doing) failed (AX error \(result.rawValue)).")
  }
}

// Where a press reply carries the error the app answered with although the press may have worked.
let appErrorKey = "app_error"

// The reply to a press. Apps built with SwiftUI answer a press that opens or closes a sheet with a plain failure
// although it took effect, so that failure is reported with the press and the change report settles it: `acting`
// turns it into outcome_unknown unless a change was seen, and run_actions stops at it.
func pressReply(_ result: AXError, _ doing: String, _ reply: JSON) throws -> JSON {
  var reply = reply
  reply["verified"] = false
  if result == .success { return reply }
  guard result == .failure else { throw axFailure(result, doing) }
  reply[appErrorKey] = "The app reported an error while \(doing) (AX error \(result.rawValue)). Some apps, such as those built with SwiftUI, report one for a press that worked."
  return reply
}

// Since macOS 27.3 the user can grant Accessibility for chosen apps only, and then every general check still says yes. The
// option that asks about one app is looked up at run time; before 27.3 there is none, and a grant covers every app.
private let targetOption: String? = {
  guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "kAXTrustedCheckOptionTargetBundleIdentifier") else { return nil }
  return symbol.assumingMemoryBound(to: CFString.self).pointee as String
}()

// macOS's own name for every app, the value of kAXTrustedCheckTargetAllApplications.
private let allApps = "*"

func accessibilityCovers(_ bundleId: String) -> Bool {
  accessibilityCovers(bundleId, isTrusted: AXIsProcessTrusted(), targetOption: targetOption) { AXIsProcessTrustedWithOptions($0 as CFDictionary) }
}

// Whether the user limited Backstage to chosen apps.
var accessibilityIsForChosenApps: Bool { AXIsProcessTrusted() && !accessibilityCovers(allApps) }

// What Accessibility lets agents reach at all, asked once for a list of apps.
enum AccessibilityReach: String {
  case missing
  case chosenApps = "chosen_apps"
  case everyApp

  static func now() -> AccessibilityReach { !AXIsProcessTrusted() ? .missing : accessibilityCovers(allApps) ? .everyApp : .chosenApps }

  // How list_apps marks an app, nil for one agents can use. What the user or Backstage decided comes first. A missing grant
  // is said once for all apps, and one that was not chosen is asked about at its first use.
  func mark(_ access: AppAccess, covers: @autoclosure () -> Bool) -> String? {
    if access != .allowed { return access.rawValue }
    return self == .chosenApps && !covers() ? "not_granted" : nil
  }
}

// An app without a bundle id cannot be chosen, so only a grant for every app covers it.
func accessibilityCovers(_ bundleId: String, isTrusted: Bool, targetOption: String?, check: ([String: String]) -> Bool) -> Bool {
  guard isTrusted else { return false }
  guard let targetOption else { return true }
  return check([targetOption: bundleId.isEmpty ? allApps : bundleId])
}

private let askedAbout = Mutex(Set<String>())
// Long enough to read macOS's question and answer it, short enough for an agent nobody is there to answer.
private let answerSeconds: TimeInterval = 20

// With a grant for chosen apps, macOS lets the user keep the last word on one ("Ask First"), but it asks only when the
// app that wants access has it ask. So that happens here, once for each app while this process runs, and the request
// goes on when the user agrees. Nobody is asked on a locked screen.
private func userAgrees(to app: AppIdentity) throws -> Bool {
  guard let targetOption, !app.bundleId.isEmpty, !isScreenLocked(), askedAbout.withLock({ $0.insert(app.bundleId).inserted }) else { return false }
  _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true, targetOption: app.bundleId] as CFDictionary)
  let deadline = Date().addingTimeInterval(min(answerSeconds, currentConnection()?.timeLeftForWork ?? answerSeconds))
  while !accessibilityCovers(app.bundleId) {
    guard Date() < deadline else { return false }
    try currentConnection()?.throwIfStopped()
    sleep(seconds: 0.25)
  }
  return true
}

func requireAccessibility(for app: AppIdentity) throws {
  try requireAccessibility()
  guard try accessibilityCovers(app.bundleId) || userAgrees(to: app) else {
    throw HelperError(code: "permission_missing", message: "The user lets Backstage control chosen apps only, and has not allowed \(app.name). macOS asks them about an app once while Backstage runs, so do not keep trying. They can allow it in System Settings > Privacy & Security > System & App Protection Override > Backstage. Ready operations (describe_app) may work without it.")
  }
}

func requireAccessibility() throws {
  guard AXIsProcessTrusted() else {
    throw HelperError(code: "permission_missing", message: "Accessibility is not granted to Backstage. Ask the user to open Backstage and allow it under Settings.")
  }
}

// macOS can turn a process away from an app although it counts as trusted. Seen on 27.2.1 once the app's bundle had been
// replaced while this process ran: apps it had used before went on answering, all others did not. That is neither an
// app without windows nor a missing grant, and only a new process helps.
func requireNotTurnedAway(_ read: AttributeRead, isTrusted: Bool) throws {
  guard case .unreadable(.apiDisabled) = read else { return }
  guard isTrusted else { throw axFailure(.apiDisabled, "reading the app") }
  throw HelperError(code: "permission_missing", message: "macOS does not let Backstage into this app, although Accessibility is granted. Ask the user to quit Backstage and open it again.")
}

// While the screen is locked the app answers with itself in place of each window, which is no window.
func windows(of application: AXUIElement, otherSpaces: OtherSpaces.Snapshot? = nil) -> [AXUIElement] {
  windowList(of: application, otherSpaces: otherSpaces) ?? []
}

// Without those on other Spaces, which take up to a quarter of a second to find.
func listedWindows(of application: AXUIElement) -> [AXUIElement] {
  (attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { !CFEqual($0, application) && !isPasswordSuggestions($0) }
}

// macOS 27.3 gives an app with a password field a window for AutoFill's suggestions, unseen until there are some and often
// first in the list, where it would pass for the window the user has in front.
private func isPasswordSuggestions(_ window: AXUIElement) -> Bool {
  stringAttribute(window, "AXIdentifier") == "SafariPlatformSupportAutoCompleteWindow"
}

// Nil when the app did not answer, which is not the same as having no window. Those on other Spaces come last.
func windowList(of application: AXUIElement, otherSpaces: OtherSpaces.Snapshot? = nil) -> [AXUIElement]? {
  let listed: [AXUIElement]
  switch readAttribute(application, kAXWindowsAttribute) {
  case .value(let list): listed = (list as? [AXUIElement] ?? []).filter { !CFEqual($0, application) && !isPasswordSuggestions($0) }
  case .absent: listed = []
  case .unreadable: return nil
  }
  let all = listed + OtherSpaces.windows(of: application, besides: listed, snapshot: otherSpaces)
  guard all.count > 1, stringAttribute(all[0], kAXTitleAttribute)?.isEmpty != false, let full = all.first(where: { boolAttribute($0, "AXFullScreen") }).flatMap(frame(of:)) else { return all }
  let isStrip = all.map { window in stringAttribute(window, kAXTitleAttribute)?.isEmpty != false && frame(of: window).map { isFullScreenStrip($0, over: full) } == true }
  return zip(all, isStrip).filter { !$1 }.map(\.0) + zip(all, isStrip).filter(\.1).map(\.0)
}

// Chrome lays its tabs and toolbar over a window in full screen, or right above it, as windows of their own, without a title and
// first in the list, where one would pass for the window in front.
func isFullScreenStrip(_ box: CGRect, over full: CGRect) -> Bool {
  box.minX == full.minX && box.width == full.width && box.height < full.height / 4 && box.minY >= full.minY - full.height / 4 && box.maxY <= full.maxY
}

private let rowSearchDepth = 4

// The element when it can be selected, else the row it sits in when that can.
func selectableSelfOrRow(_ element: AXUIElement) -> AXUIElement? {
  if isSettable(element, kAXSelectedAttribute) { return element }
  var current = element
  for _ in 0..<rowSearchDepth {
    guard let parent = elementAttribute(current, kAXParentAttribute) else { return nil }
    if stringAttribute(parent, kAXRoleAttribute) == kAXRowRole { return isSettable(parent, kAXSelectedAttribute) ? parent : nil }
    current = parent
  }
  return nil
}

private let maxRememberedElements = 40000
private let rolesIdentifiedByValue: Set<String> = [kAXStaticTextRole, kAXCellRole, kAXRowRole]

// The attributes a tree line, its actions' menu check and a fingerprint need, asked for in one call: each separate
// call is a round trip to the app, and an app such as Notes answers slowly.
let lineAttributeNames = [
  kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
  kAXPlaceholderValueAttribute, kAXIdentifierAttribute, kAXEnabledAttribute, kAXFocusedAttribute,
  kAXSelectedAttribute, kAXExpandedAttribute, kAXChildrenAttribute, "AXPopupValue", "AXHasPopup",
]

// What a fingerprint needs, without the children, which can be a long list of elements.
private let fingerprintAttributeNames = [
  kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXValueAttribute,
]

struct ElementAttributes {
  private var values: [String: AnyObject] = [:]
  // What was asked for, and of that what the app answered with an error other than lacking it.
  private var asked: Set<String> = []
  private var unreadable: [String: AXError] = [:]
  // The app did not answer, so the element's children are unknown.
  private(set) var appStoppedAnswering = false

  init(of element: AXUIElement, names: [String] = lineAttributeNames) {
    var answer: CFArray?
    let outcome = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &answer)
    if outcome == .cannotComplete {
      appStoppedAnswering = true
      return
    }
    asked = Set(names)
    guard outcome == .success, let list = answer as? [AnyObject], list.count == names.count else {
      // Some elements refuse a batch; asking one by one still works for them.
      for name in names {
        switch readAttribute(element, name) {
        case .value(let value): values[name] = value
        case .absent: break
        case .unreadable(let error): unreadable[name] = error
        }
      }
      return
    }
    for (name, value) in zip(names, list) {
      // An attribute the element lacks comes back as an error value, and so does one the app could not give.
      if let errorValue = axValue(value), AXValueGetType(errorValue) == .axError {
        var error = AXError.success
        _ = AXValueGetValue(errorValue, .axError, &error)
        if case .unreadable = AttributeRead(error, nil) { unreadable[name] = error }
        continue
      }
      values[name] = value
    }
  }

  // Attributes as given, for the tests of what reads them.
  init(values: [String: AnyObject], childrenUnreadable: Bool = false, unreadable: [String: AXError] = [:]) {
    self.values = values
    self.unreadable = unreadable
    if childrenUnreadable { self.unreadable[kAXChildrenAttribute] = .failure }
    asked = Set(values.keys).union(self.unreadable.keys)
  }

  // The app answered the element's children with an error other than having none, so they are unknown.
  var childrenUnreadable: Bool { unreadable[kAXChildrenAttribute] != nil }

  // An attribute as the app answered it, or nil when it was not asked for, so a reader asks the app instead.
  func read(_ name: String) -> AttributeRead? {
    guard asked.contains(name) else { return nil }
    if let error = unreadable[name] { return .unreadable(error) }
    return values[name].map(AttributeRead.value) ?? .absent
  }

  func value(_ name: String) -> AnyObject? { values[name] }
  func string(_ name: String) -> String? {
    guard let text = values[name] as? String, !text.isEmpty else { return nil }
    return text
  }
  func bool(_ name: String) -> Bool? { values[name] as? Bool }
  var children: [AXUIElement] { (values[kAXChildrenAttribute] as? [AXUIElement]) ?? [] }
}

// macOS puts views of other processes into an app's window, such as an open panel or a sign-in. One of a process that is
// never operated stays the user's there too.
func requireNoSecretOwner(_ element: AXUIElement, in host: pid_t) throws {
  guard let owner = drawingProcess(of: element), owner != host, let path = executablePath(of: owner), let bundle = bundleAround(path),
        isNeverAvailable(bundle) else { return }
  throw HelperError(code: "not_allowed", message: "This part of the window belongs to macOS (\(bundle)), which asks for a sign-in, a payment or a permission here. Leave it to the user.")
}

private func bundleAround(_ executable: String) -> String? {
  var folder = URL(fileURLWithPath: executable).deletingLastPathComponent()
  for _ in 0..<4 {
    if ["app", "xpc", "appex", "bundle"].contains(folder.pathExtension) { return Bundle(url: folder)?.bundleIdentifier }
    folder.deleteLastPathComponent()
  }
  return nil
}

// What an element is, without its value. A list may reuse an element for another row, and a number must not
// silently come to mean something else than what the agent read.
func fingerprint(of element: AXUIElement) -> [String?] {
  fingerprint(from: ElementAttributes(of: element, names: fingerprintAttributeNames))
}

func fingerprint(from attributes: ElementAttributes) -> [String?] {
  let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute]
  var parts = names.map { attributes.string($0) }
  // These show their content only as a value, which counts in full, so a change past what the tree shows counts too.
  if rolesIdentifiedByValue.contains(parts[0] ?? "") {
    switch attributes.value(kAXValueAttribute) {
    case let text as String where !text.isEmpty: parts.append("\(text.utf16.count):\(text.hashValue)")
    case let number as NSNumber: parts.append(number.stringValue)
    default: parts.append(nil)
    }
  }
  return parts
}

// Numbers stay the same for the same element across reads, so an agent can compare states. They belong
// to one session and one app, so a number cannot reach another app.
final class ElementTable {
  private struct Entry {
    let pid: pid_t
    let element: AXUIElement
    var fingerprint: [String?]
    // When a read last met the element, so eviction keeps the ones still in use, such as a window's frame.
    var seenAt: Int
    // Whether any agent has been shown this number (directly or via acknowledge), so background waits never evict it.
    var shownToAgent: Bool
  }

  private let lock = NSLock()
  private var numbersByHash: [CFHashCode: [(element: AXUIElement, number: Int)]] = [:]
  private var entries: [Int: Entry] = [:]
  private var nextNumber = 1
  // Where the session's range ends; nil for a command that gives none, which numbers without end.
  private var limit: Int?
  private var moreNumbers: (() -> Range<Int>)?
  private var reads = 0
  // Grows past the usual size only by what running actions hold, so they do not make every new number search them all.
  private var evictionSize = maxRememberedElements
  // While an action runs: the first number given out since it began, and those to keep once it is over.
  private var held: [pid_t: (first: Int, kept: Set<Int>)] = [:]

  // While plans run: for each, the first number no agent had when it began, and what the numbers from before stood for
  // then. An agent wrote the plan with those meanings, so a read inside it must not pass a number on to something else.
  // A session can run several at once, in different apps; each runs on a thread of its own, which tells them apart.
  private struct Plan {
    let first: Int
    var meant: [Int: [String?]] = [:]
    // Numbers the current step found by name, which stand for what it found.
    var found: Set<Int> = []
  }
  private var plans: [ObjectIdentifier: Plan] = [:]
  private var ownPlan: ObjectIdentifier { ObjectIdentifier(Thread.current) }

  func guardingNumbers<T>(_ body: () throws -> T) rethrows -> T {
    let plan = ownPlan
    lock.withLock { plans[plan] = Plan(first: nextNumber) }
    defer { lock.withLock { plans[plan] = nil } }
    return try body()
  }

  func beginStep() { lock.withLock { plans[ownPlan]?.found = [] } }
  func markFound(_ number: Int) { lock.withLock { _ = plans[ownPlan]?.found.insert(number) } }

  // Called holding the lock.
  private func setFingerprint(_ seen: [String?], of number: Int) {
    guard let known = entries[number]?.fingerprint, known != seen else { return }
    for (plan, state) in plans where number < state.first && state.meant[number] == nil { plans[plan]?.meant[number] = known }
    entries[number]?.fingerprint = seen
  }

  // The number the next new element gets, so a read can tell the numbers it gave out.
  var nextFreeNumber: Int { lock.withLock { nextNumber } }

  // Gives an element the number another one had, for an app that handed out a new element for an unchanged one.
  // Only when the old element no longer answers, and keeping what the agent was shown of it, so an element whose
  // content changed is still refused as stale.
  func carryNumber(_ old: Int, over new: Int, pid: pid_t) -> Bool {
    lock.withLock {
      // The whole of what the element is must match, not only its line, which can hide part of a label.
      guard old != new, let previous = entries[old], let current = entries[new], previous.pid == pid, current.pid == pid,
        previous.fingerprint == current.fingerprint else { return false }
      var role: CFTypeRef?
      guard AXUIElementCopyAttributeValue(previous.element, kAXRoleAttribute as CFString, &role) == .invalidUIElement else { return false }
      entries[new] = nil
      entries[old] = Entry(pid: pid, element: current.element, fingerprint: previous.fingerprint, seenAt: current.seenAt,
                           shownToAgent: previous.shownToAgent || current.shownToAgent)
      for (hash, number) in [(CFHash(previous.element), old), (CFHash(current.element), new)] {
        numbersByHash[hash]?.removeAll { $0.number == number }
        if numbersByHash[hash]?.isEmpty == true { numbersByHash[hash] = nil }
      }
      numbersByHash[CFHash(current.element), default: []].append((current.element, old))
      return true
    }
  }

  // The range a connection numbers from, which the command picked above every range this session used before, so
  // numbers go on from its start at the lowest and stop at its end. Numbers already given keep their meaning.
  func startNumbering(at first: Int, limit end: Int?) {
    lock.withLock {
      if first > nextNumber { nextNumber = first }
      if let end, end > first, moreNumbers == nil { limit = end }
    }
  }

  // For a session that has given out no number yet: it numbers in ranges `more` hands out, one after another.
  func startNew(_ more: @escaping () -> Range<Int>) {
    lock.withLock {
      guard nextNumber == 1, moreNumbers == nil else { return }
      moreNumbers = more
      takeRange(more())
    }
  }

  // Called holding the lock.
  private func takeRange(_ range: Range<Int>) { (nextNumber, limit) = (range.lowerBound, range.upperBound) }

  // What an element is counts from what the agent saw, so a read it did not see never updates that. Nil once the
  // session's range is used up, since a number past its end may belong to another connection's range.
  func number(for element: AXUIElement, pid: pid_t, shownToAgent: Bool, attributes: ElementAttributes? = nil) -> Int? {
    let seen = attributes.map(fingerprint(from:)) ?? fingerprint(of: element)
    let hash = CFHash(element)
    return lock.withLock {
      reads += 1
      if let known = numbersByHash[hash]?.first(where: { CFEqual($0.element, element) }) {
        if shownToAgent {
          setFingerprint(seen, of: known.number)
          entries[known.number]?.shownToAgent = true
        }
        entries[known.number]?.seenAt = reads
        if shownToAgent { held[pid]?.kept.insert(known.number) }
        return known.number
      }
      if let limit, nextNumber >= limit {
        guard let moreNumbers else { return nil }
        takeRange(moreNumbers())
      }
      if entries.count >= evictionSize { forgetOldest() }
      let number = nextNumber
      nextNumber += 1
      numbersByHash[hash, default: []].append((element, number))
      entries[number] = Entry(pid: pid, element: element, fingerprint: seen, seenAt: reads, shownToAgent: shownToAgent)
      if shownToAgent { held[pid]?.kept.insert(number) }
      return number
    }
  }

  // Keeps the half met most recently, not the newest numbers: apps that hand out new elements for unchanged ones
  // mint numbers on every read, which would otherwise push out the window and its lasting parts.
  private func forgetOldest() {
    // What a running action or plan showed is still on its way to the agent.
    let shown = held.values.reduce(into: Set<Int>()) { $0.formUnion($1.kept) }.filter { entries[$0] != nil }
    let kept = shown.union(entries.sorted { $0.value.seenAt < $1.value.seenAt }.suffix(maxRememberedElements / 2).map(\.key))
    entries = Dictionary(uniqueKeysWithValues: kept.map { ($0, entries[$0]!) })
    evictionSize = max(maxRememberedElements, kept.count + maxRememberedElements / 2)
    numbersByHash = [:]
    for (number, entry) in entries {
      numbersByHash[CFHash(entry.element), default: []].append((entry.element, number))
    }
  }

  // Forgets the numbers from `first` on that this app's elements got and `kept` does not hold: numbers no agent was
  // shown, or every number of a pid that went to another process. A forgotten number is never given out again, and
  // its element gets a new one when met again.
  func forget(numbersFrom first: Int, pid: pid_t, keeping kept: Set<Int>) {
    lock.withLock {
      if let hold = held[pid], first >= hold.first {
        held[pid]?.kept.formUnion(kept)
        return
      }
      let gone = entries.filter { $0.key >= first && $0.value.pid == pid && !kept.contains($0.key) }
      for (number, entry) in gone {
        entries[number] = nil
        let hash = CFHash(entry.element)
        numbersByHash[hash]?.removeAll { $0.number == number }
        if numbersByHash[hash]?.isEmpty == true { numbersByHash[hash] = nil }
      }
    }
  }

  // Runs an action and its report on one set of numbers: those of the read before it last until the report is made, so an
  // element whose value changed is told as the same one. What the agent was not shown is forgotten at the end.
  func holdingNumbers<T>(of pid: pid_t, _ body: () throws -> T) rethrows -> T {
    let isOuter = lock.withLock { () -> Bool in
      guard held[pid] == nil else { return false }
      held[pid] = (nextNumber, [])
      return true
    }
    defer {
      if isOuter, let hold = lock.withLock({ held.removeValue(forKey: pid) }) { forget(numbersFrom: hold.first, pid: pid, keeping: hold.kept) }
    }
    return try body()
  }

  // Numbers minted in `first..<end` for `pid` that no agent has been shown yet.
  func unshownNumbers(from first: Int, to end: Int, pid: pid_t) -> Set<Int> {
    guard end > first else { return [] }
    return lock.withLock {
      var result = Set<Int>()
      for number in first..<end {
        if let entry = entries[number], entry.pid == pid, !entry.shownToAgent { result.insert(number) }
      }
      return result
    }
  }

  // Forgets only specific candidate numbers that were never shown to an agent and are not in `kept`.
  // Unlike `forget(numbersFrom:)`, this never removes numbers minted or viewed by another concurrent connection
  // sharing the same session.
  func forgetUnshown(_ candidates: Set<Int>, pid: pid_t, keeping kept: Set<Int>) {
    guard !candidates.isEmpty else { return }
    lock.withLock {
      if held[pid] != nil {
        held[pid]?.kept.formUnion(kept)
        return
      }
      for number in candidates where !kept.contains(number) {
        guard let entry = entries[number], entry.pid == pid, !entry.shownToAgent else { continue }
        entries[number] = nil
        let hash = CFHash(entry.element)
        numbersByHash[hash]?.removeAll { $0.number == number }
        if numbersByHash[hash]?.isEmpty == true { numbersByHash[hash] = nil }
      }
    }
  }

  // Elements a change report showed the agent, as that report's read saw them, so acting on them right after is not
  // refused as stale, while an element that changed again since then still is.
  func acknowledge(_ seen: [Int: [String?]]) {
    lock.withLock {
      for (number, fingerprint) in seen {
        setFingerprint(fingerprint, of: number)
        entries[number]?.shownToAgent = true
      }
    }
  }

  func element(_ number: Int, pid: pid_t) throws -> AXUIElement {
    let (known, meant) = lock.withLock { () -> (Entry?, [String?]?) in
      let plan = plans[ownPlan]
      return (entries[number], plan?.found.contains(number) == true ? nil : plan?.meant[number])
    }
    guard let entry = known, entry.pid == pid else {
      throw HelperError(code: "unknown_element", message: "Element \(number) does not belong to this app in this session. Read the window state.")
    }
    try requireNoSecretOwner(entry.element, in: pid)
    guard fingerprint(of: entry.element) == meant ?? entry.fingerprint else {
      throw HelperError(code: "stale_element", message: "Element \(number) is no longer what was read. Read the window state again.")
    }
    return entry.element
  }
}
