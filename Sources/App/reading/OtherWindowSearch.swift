// The app's windows behind the front one, searched when that one does not have what a name asks for.

import AppKit
import ApplicationServices

struct OtherWindow {
  let window: Int
  let title: String
  let read: WindowRead
  let match: TargetMatch
}

struct OtherWindows {
  let found: [OtherWindow]
  let complete: Bool
  // How many have it outside their lists.
  let outside: Int
}

// What the front window does not have may be in other ones of the app. `complete` tells whether all of them were read in
// full; the search ends once two have it. Without `rowsToo` it does not look for rows out of view.
func findInOtherWindows(_ query: TargetQuery, for use: TargetUse, app: AppIdentity, session: AgentSession, until deadline: Date,
                                rowsToo: Bool = true) throws -> OtherWindows {
  let count = windows(of: AXUIElementCreateApplication(app.pid)).count
  let end = max(deadline, Date().addingTimeInterval(minOtherWindowsSeconds))
  var found: [OtherWindow] = []
  var complete = count <= maxOtherWindows + 1 && !OtherSpaces.missesWindow(of: app.pid)
  // Those with more rows than were read. Such a list takes long to read in full, so it waits until every window was looked at.
  var unread: [(index: Int, seen: OtherWindow?, isPartial: Bool)] = []
  func look(at index: Int, allRows: Bool) throws {
    try currentConnection()?.throwIfStopped()
    guard end.timeIntervalSinceNow > 0,
          // try?: a window that closed meanwhile, or does not answer, leaves the search incomplete.
          let read = try? readTree(app: app, params: ["window": index, "max_elements": deepSearchElements], session: session,
                                   shownToAgent: false, seconds: max(end.timeIntervalSinceNow, 0), includeHeader: false, allRows: allRows)
    else {
      complete = false
      return
    }
    let finder = TargetFinder(nodes: read.tree.nodes), match = finder.find(query, for: use)
    let window = match.indices.isEmpty ? nil : OtherWindow(window: index, title: read.root.flatMap { stringAttribute($0, kAXTitleAttribute) } ?? "", read: read, match: match)
    if !allRows, !match.isSeveral, finder.mayBeInUnreadRow(match, lists: read.tree.shortLists) {
      unread.append((index, window, read.tree.partialReason != nil))
      return
    }
    if read.tree.partialReason != nil { complete = false }
    if let window { found.append(window) }
  }
  for index in 1..<max(1, min(count, maxOtherWindows + 1)) where found.count < 2 { try look(at: index, allRows: false) }
  let outside = found.count
  // As in the front window, a control outside a list is the one meant, whatever the rows out of view say. One in view counts.
  if outside == 0, rowsToo {
    for window in unread where found.count < 2 { try look(at: window.index, allRows: true) }
  } else if outside > 0 {
    found += unread.compactMap(\.seen)
    if unread.contains(where: \.isPartial) { complete = false }
  }
  return OtherWindows(found: found, complete: complete, outside: outside)
}
