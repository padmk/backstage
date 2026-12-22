// Waiting until something shows in a window, or stops showing: a dialog, a result, a progress bar going away.
// Each look reads the window under the app's lock and lets go of it between looks, so other agents working in the
// same app are not held up while one waits.

import ApplicationServices
import Foundation

private let maxWaitSeconds = 30.0
// An app that reports its changes is read again as soon as it reports one (those that arrive during a read lead to
// one more), and otherwise this often in case it changed without saying so; one that never has is read every
// pollSeconds.
private let pollSeconds = 0.25
private let notifyingPollSeconds = 1.0
// An app that never stops notifying, for example while it animates, is read at most this often.
private let minReadGapSeconds = 0.05
private let pictureSeconds = 1.0

func waitFor(app: AppIdentity, params: JSON, connection: Connection) throws -> JSON {
  let text = try nonEmptyString(params, "text")
  let role = params["role"] as? String
  let gone = params["gone"] as? Bool == true
  let timeout = min(max((params["timeout"] as? NSNumber)?.doubleValue ?? 10, 0.5), maxWaitSeconds)
  let session = connection.session
  var read = params
  for key in ["text", "role", "gone", "timeout"] { read[key] = nil }
  let started = Date()
  var lookedAtPicture = Date.distantPast
  var picture = PictureLook.unknown
  // One picture in which the text was not recognized does not show that it is gone.
  var missedBefore = false
  let watch = ChangeWatch(app: app)
  let shown = ShownWhileLocked(app)
  defer { shown.end() }
  // Numbers from here on were given out by this wait's looks.
  let mintedFrom = session.table.nextFreeNumber
  while true {
    try connection.throwIfStopped()
    shown.endIfUnlocked()
    let readAt = Date()
    // On a locked screen the text is looked for in the window's picture.
    if worksInLockedWindows(), role == nil, worksOnLockedWindows("get_window_state", params: read) {
      let line = try AppLocks.with(app.bundleId, connection: connection) {
        try AccessGate.require(app, session: session)
        try requireSameProcess(app)
        shown.begin()
        return try lockedLine(containing: text, app: app, params: read)
      }
      let waited = Int(Date().timeIntervalSince(started) * 1000)
      let isDone = gone ? line == nil && missedBefore : line != nil
      missedBefore = line == nil
      guard isDone || Date().timeIntervalSince(started) >= timeout else {
        sleep(seconds: pollSeconds)
        continue
      }
      var result: JSON = ["found": line != nil, "waited_ms": waited]
      if let line { result["line"] = line.shown }
      if !isDone { result["timed_out"] = true }
      return result
    }
    let (line, complete, opaque, saysNothing): (String?, Bool, Bool, Bool) = try AppLocks.with(app.bundleId, connection: connection) {
      try AccessGate.require(app, session: session)
      try requireSameProcess(app)
      serve(app, in: session)
      try requireScreenUnlocked("get_window_state", params: read, app: app, session: session, byPicture: false)
      let tree = try readTree(app: app, params: read, session: session, shownToAgent: false, includeHeader: false).tree
      let candidates = tree.lines.filter { line in
        line.localizedCaseInsensitiveContains(text) && (role.map { hasRole(line, $0) } ?? true)
      }
      // A title or value that is the text itself wins over one that only contains it, so OK finds the OK button
      // rather than a Look button above it.
      let exact = "\"\(text)\""
      let match = candidates.first { $0.localizedCaseInsensitiveContains(exact) } ?? candidates.first
      settleLook(tree, shownLine: gone ? nil : match, mintedFrom: mintedFrom, pid: app.pid, table: session.table)
      // Beyond the window itself and its title bar.
      let saysNothing = !tree.nodes.contains { $0.depth > 0 && $0.role != kAXStaticTextRole && $0.subrole == nil && !$0.texts.isEmpty }
        && tree.nodes.filter { $0.role == kAXStaticTextRole }.count <= 1
      return (match, tree.partialReason == nil, isOpaque(tree), saysNothing)
    }
    // A view that shows no elements can still show the text.
    if line == nil, role == nil, opaque, Date().timeIntervalSince(lookedAtPicture) >= pictureSeconds {
      lookedAtPicture = Date()
      try AccessGate.require(app, session: session)
      try requireSameProcess(app)
      picture = pictureShows(text, app: app, params: read)
      if !gone, case .text(let seen) = picture {
        return ["found": true, "waited_ms": Int(Date().timeIntervalSince(started) * 1000), "text": seen.text, "frame": seen.json["frame"] ?? []]
      }
    }
    let showsInPicture = if opaque, case .text = picture { true } else { false }
    // A canvas whose picture cannot be read leaves open whether the text is gone.
    let isUnclear = if gone, opaque, saysNothing, role == nil, case .unknown = picture { true } else { false }
    let waited = Int(Date().timeIntervalSince(started) * 1000)
    // A read cut short may have missed the text, so only a complete one shows it is gone.
    if line != nil ? !gone : (gone && complete && !showsInPicture && !isUnclear) {
      var result: JSON = ["found": !gone, "waited_ms": waited]
      if let line { result["line"] = line.trimmingCharacters(in: .whitespaces) }
      return result
    }
    if Date().timeIntervalSince(started) >= timeout {
      var result: JSON = ["found": line != nil || showsInPicture, "timed_out": true, "waited_ms": waited]
      if !complete { result["note"] = "The app answered only in part, so whether the text is there is not certain. Read a smaller area with root." }
      if isUnclear { result["note"] = "This view shows no elements and its picture could not be read, so whether the text is gone is not certain. Check with screenshot." }
      return result
    }
    guard let watch else {
      sleep(seconds: pollSeconds)
      continue
    }
    let deadline = min(Date().addingTimeInterval(watch.appNotifies ? notifyingPollSeconds : pollSeconds),
                       started.addingTimeInterval(timeout))
    let seen = watch.count
    // In steps of pollSeconds at most, so a cancel is noticed.
    while watch.count == seen, Date() < deadline {
      try connection.throwIfStopped()
      watch.wait(until: min(Date().addingTimeInterval(pollSeconds), deadline))
    }
    let earliest = min(readAt.addingTimeInterval(minReadGapSeconds), deadline)
    while Date() < earliest { watch.wait(until: earliest) }
  }
}

// Each look numbers the elements it meets, and apps such as System Settings hand out new ones on every read. A look
// keeps the numbers of what it saw, so the next look of an unchanged window gives out none, and gives up those that
// earlier looks of the same wait (from `mintedFrom` on) gave to elements no longer there, so looks neither push out
// the numbers the agent holds nor use up the session's range. The line the reply shows counts as read as the look saw
// it, so acting on its element right after is not refused as stale.
func settleLook(_ tree: RenderedTree, shownLine: String?, mintedFrom: Int, pid: pid_t, table: ElementTable) {
  if let shown = shownLine.flatMap(number(ofLine:)), let fingerprint = tree.fingerprints[shown] {
    table.acknowledge([shown: fingerprint])
  }
  table.forget(numbersFrom: mintedFrom, pid: pid, keeping: Set(tree.lines.compactMap(number(ofLine:))))
}

// Whether a tree line's element has this role or subrole: Button matches "Button" and "Row(Button)", not
// "PopUpButton" or a title that mentions buttons.
private func hasRole(_ line: String, _ role: String) -> Bool {
  let words = line.split(separator: " ", maxSplits: 2)
  guard words.count >= 2 else { return false }
  return words[1].split(whereSeparator: { $0 == "(" || $0 == ")" }).contains { $0.caseInsensitiveCompare(role) == .orderedSame }
}

private enum PictureLook {
  case text(RecognizedLine), nothing
  // No picture, or none that could be read.
  case unknown
}

private func pictureShows(_ text: String, app: AppIdentity, params: JSON) -> PictureLook {
  guard permissionState(.screenRecording) == .granted, params["menu_bar"] == nil, params["root"] == nil,
        // try?: a picture that cannot be taken or read says nothing, and the wait goes on.
        let lines = try? recognizedLines(in: captureImage(pid: app.pid, window: selectWindow(applicationElement(app), params: params)).image)
  else { return .unknown }
  return lines.first { plain($0.text).contains(plain(text)) }.map(PictureLook.text) ?? .nothing
}
