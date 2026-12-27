// A plan of several calls as one request, so an agent that knows the next steps saves a round trip for each. A step is
// any tool with its own arguments; targets given by name are looked for when their turn comes, so a step can act on what
// the one before it made. The plan stops at the first step that fails or may have worked, since later ones would act on a
// state nobody has seen. Nothing is retried. Actions in one app are reported together, once.

import AppKit
import HelperLink

// Gives the app a moment to take each action in before the next one arrives.
private let stepPauseSeconds = 0.1
// After one whose effect was read back.
private let verifiedStepPauseSeconds = 0.04

private struct Step {
  let index: Int
  let tool: String
  let app: String?
  let arguments: JSON
  let optional: Bool

  var isAction: Bool { actionMethods.contains(tool) }
}

private func steps(of params: JSON) throws -> [Step] {
  guard let given = params["steps"] as? [JSON], !given.isEmpty, given.count <= maxSteps else {
    throw HelperError(code: "invalid_request", message: "steps must list 1 to \(maxSteps) actions.")
  }
  // Every step is named right before any runs, so a typo late in the list changes nothing.
  return try given.enumerated().map { index, step in
    let tool = try string(step, "tool")
    guard planToolNames.contains(tool) else {
      throw HelperError(code: "invalid_request", message: "Step \(index + 1): \(tool) is not a tool a plan can use.")
    }
    var arguments = step
    arguments["tool"] = nil
    arguments["optional"] = nil
    if arguments["app"] == nil { arguments["app"] = params["app"] }
    let app = arguments["app"] as? String
    guard app != nil || tool == "list_windows" else {
      throw HelperError(code: "invalid_request", message: "Step \(index + 1): give app, in the step or for the whole plan.")
    }
    do {
      try requireSound(tool, arguments)
    } catch let error as HelperError {
      throw HelperError(code: error.code, message: "Step \(index + 1) (\(tool)): \(error.message) No step ran.")
    }
    return Step(index: index, tool: tool, app: app, arguments: arguments, optional: step["optional"] as? Bool == true)
  }
}

// What the arguments alone show to be wrong, beyond what the command checks.
private func requireSound(_ tool: String, _ arguments: JSON) throws {
  if actionMethods.contains(tool) || tool == "read_text" {
    for prefix in tool == "drag" ? ["from_", "to_"] : [""] { try requireSaidTarget(arguments, prefix: prefix) }
  }
  switch tool {
  case "get_window_state" where arguments["screenshot"] as? Bool == true:
    throw HelperError(code: "invalid_request", message: "A plan returns no pictures. Call screenshot after it.")
  case "set_window":
    if try windowChange(arguments) == "frame" { _ = try requestedFrame(arguments["frame"]) }
  case "close": try requireOneThingToClose(arguments)
  case "press_key":
    let key = try KeyCombination.parse(try string(arguments, "key")).key
    guard physicalKey(named: key) != nil else { throw HelperError(code: "invalid_key", message: "Unknown key \(key).") }
  case "press":
    if let shortcut = arguments["shortcut"] as? String { _ = try KeyCombination.parse(shortcut) }
  case "type_text":
    let text = try nonEmptyString(arguments, "text")
    if ["element", "name", "role"].allSatisfy({ arguments[$0] == nil }) { try requireTextForKeys(text) }
  case "run_operation":
    let (_, operation) = try knownOperation(arguments)
    _ = try validated(arguments["arguments"], for: operation)
  default: break
  }
}

private struct PlanStop: Error {
  private let shared: SharedJSON<JSON>
  var failure: JSON { shared.value }

  init(failure: JSON) { shared = SharedJSON(failure) }
}

// Why a step that ran ends the plan all the same: a later one would build on what is wrong or in doubt, or send it off.
func planFailure(of tool: String, outcome: JSON) -> JSON? {
  // An action the app answered with an error may have worked or not.
  if let appError = outcome[appErrorKey] as? String { return ["code": "outcome_unknown", "message": appError] }
  let isRefuted = outcome["verified"] as? Bool == false
  if isRefuted, let value = outcome["value"] as? String {
    return ["code": "value_differs", "message": "The element now shows \"\(value)\" instead of the value given, so the plan stopped. Set a value the app takes, or go on if this one is right."]
  }
  // An operation read back something else than asked for. One that could not tell says so in `check`.
  if tool == "run_operation", isRefuted, outcome["check"] == nil {
    return ["code": "value_differs", "message": "The app holds something else than asked for, as `result` shows, so the plan stopped. Correct it, or go on if this is right.", "result": outcome]
  }
  // The same goes for a doubt, such as about which field took the text.
  if ["set_value", "type_text", "set_window"].contains(tool) && isRefuted || tool == "select_text", let doubt = outcome["note"] as? String {
    return ["code": "outcome_unknown", "message": doubt]
  }
  return nil
}

func runActions(params: JSON, session: AgentSession, connection: Connection) throws -> JSON {
  let all = try steps(of: params)
  return try session.table.guardingNumbers { try run(all, session: session, connection: connection) }
}

private func run(_ all: [Step], session: AgentSession, connection: Connection) throws -> JSON {
  var done: [JSON] = []
  var failure: JSON?
  // What changed in each app, in the order of the plan.
  var states: [(app: String, state: JSON)] = []
  var focusReturned = false

  // Steps that already ran may have changed something, so a stop must not read as nothing done.
  func stopped(_ error: HelperError) -> HelperError {
    guard !done.isEmpty else { return error }
    let why = ["expired": "Out of time", "restarting": "Backstage restarted"][connection.stopCause?.code ?? ""] ?? "Cancelled"
    return HelperError(code: "outcome_unknown", message: "\(why) after \(done.count) of \(all.count) steps had run. Read the state before trying again.")
  }

  // Runs one step and records its reply. An error ends the plan, except where the step is optional and found nothing.
  func run(_ step: Step, _ body: () throws -> JSON) throws {
    do {
      try connection.throwIfStopped()
      var outcome = try body()
      outcome["tool"] = step.tool
      if let failure = planFailure(of: step.tool, outcome: outcome) {
        throw PlanStop(failure: ["step": step.index + 1, "tool": step.tool].merging(failure) { $1 })
      }
      // What a step says beyond its own evidence is in the plan's `state`.
      outcome["action"] = nil
      if outcome["delivery"] as? String == "accessibility" { outcome["delivery"] = nil }
      // For an action the plan's `state` tells; what checked itself and failed says so.
      if step.isAction, outcome["verified"] as? Bool == false { outcome["verified"] = nil }
      done.append(outcome)
    } catch let error as HelperError {
      // A cancel or the deadline ends the plan, whatever error it surfaced as.
      if connection.stopCause != nil || error.code == "interrupted" || error.code == "cancelled" { throw stopped(error) }
      if step.optional, ["not_found", "disabled", "window_not_found"].contains(error.code) || (step.tool == "wait_for" && error.code == "timeout") {
        done.append(["tool": step.tool, "skipped": error.code])
        return
      }
      throw PlanStop(failure: ["step": step.index + 1, "tool": step.tool, "code": error.code, "message": error.message])
    } catch where !(error is PlanStop) {
      // An error of the system's own, which does not say whether the step had acted. The steps before it still count.
      throw PlanStop(failure: ["step": step.index + 1, "tool": step.tool, "code": connection.effectBegan ? "outcome_unknown" : "failed", "message": error.localizedDescription])
    }
  }

  var next = 0
  while next < all.count, failure == nil {
    let step = all[next]
    do {
      if step.isAction, let query = step.app {
        // The actions that follow in the same app, with the waits and reads between them, hold its lock together.
        var last = next
        while last + 1 < all.count, all[last + 1].app == query, all[last + 1].isAction || inAppReads.contains(all[last + 1].tool) { last += 1 }
        let group = Array(all[next...last])
        next = last + 1
        let report = try runGroup(group, query: query, session: session, connection: connection, run: run)
        if let state = report.state { states.append((report.app, state)) }
        focusReturned = focusReturned || report.focusReturned
        failure = report.failure
      } else {
        next += 1
        try run(step) { try reply(of: step, connection: connection) }
      }
    } catch let stop as PlanStop {
      failure = stop.failure
    } catch let error as HelperError where connection.stopCause != nil && error.code != "outcome_unknown" {
      // While it waited for the app of the next step.
      throw stopped(error)
    }
  }
  var result: JSON = ["completed": done.count, "steps": done]
  if focusReturned { result["focus_returned"] = true }
  if let failure {
    result["failed"] = failure
    if done.count < all.count - 1 { result["note"] = "Steps after the failed one did not run." }
  }
  if states.count == 1 {
    result["state"] = states[0].state
  } else if !states.isEmpty {
    result["states"] = states.map { $0.state.merging(["app": $0.app]) { current, _ in current } }
  }
  return result
}

// Steps that only look, which can sit between actions without giving up the app.
private let inAppReads: Set<String> = ["wait_for", "get_window_state", "read_text"]

private func reply(of step: Step, pinnedApp: AppIdentity? = nil, connection: Connection) throws -> JSON {
  let result = if let pinnedApp {
    try handlePinnedRead(method: step.tool, app: pinnedApp, params: step.arguments, session: connection.session, connection: connection)
  } else {
    try handle(method: step.tool, params: step.arguments, connection: connection)
  }
  var fields = result as? JSON ?? ["result": result]
  if step.tool == "wait_for", fields["timed_out"] != nil {
    throw HelperError(code: "timeout", message: fields["note"] as? String
      ?? "\(step.arguments["gone"] as? Bool == true ? "Still there" : "Not there") after waiting: \"\(step.arguments["text"] as? String ?? "")\".")
  }
  // A picture has no place among the steps of a text reply.
  fields["png_base64"] = nil
  return fields
}

// How long a press the app answered with an error may take to show its effect.
private let pressEffectSeconds = 1.5

// A plan's latest action that did something: when it returned, whether its effect was read back, and what the window
// showed when it found its element.
private struct LatestAction {
  var endedAt = Date()
  var isVerified = false
  var read: LastRead?

  // Lets the app take it up before the next; reads and waits in between count. The app's notifications cannot shorten
  // this, since they do not say what they are about.
  func pause() {
    let seconds = endedAt.addingTimeInterval(isVerified ? verifiedStepPauseSeconds : stepPauseSeconds).timeIntervalSinceNow
    if seconds > 0 { sleep(seconds: seconds) }
  }
}

private func runGroup(_ group: [Step], query: String, session: AgentSession, connection: Connection,
                      run: (Step, () throws -> JSON) throws -> Void) throws -> (app: String, state: JSON?, focusReturned: Bool, failure: JSON?) {
  let app: AppIdentity
  do {
    app = try group[0].tool == "get_window_state" ? resolveStarting(query, session: session, connection: connection).app : resolve(query)
    try AccessGate.require(app, session: session)
    try requireAccessibility(for: app)
    try waitForUser(in: app, connection: connection)
  } catch let error as HelperError where connection.stopCause == nil {
    throw PlanStop(failure: ["step": group[0].index + 1, "tool": group[0].tool, "code": error.code, "message": error.message])
  }
  return try AppLocks.with(app.bundleId, connection: connection) { try session.table.holdingNumbers(of: app.pid) {
    let view = UsersView.now()
    let watch = ChangeWatch(app: app)
    let shown = ShownForRequest(app)
    defer { shown.end() }
    var focusReturned = false
    return try view.keptClear(of: { app.pid }) {
      var before: Baseline?
      var lockedBefore: LockedLook?
      var actedLocked = false
      var acted = false
      var failure: JSON?
      var latest: LatestAction?
      var link: AXUIElement?
      do {
        for step in group {
          if step.isAction { latest?.pause() }
          try run(step) {
            session.table.beginStep()
            shown.endIfUnlocked()
            guard step.isAction else { return try reply(of: step, pinnedApp: app, connection: connection) }
            // Checked before each action: the user may exclude the app or start working in it, the app may quit and the
            // screen may lock while the plan runs.
            try AccessGate.require(app, session: session)
            try requireSameProcess(app)
            serve(app, in: session)
            try requireScreenUnlocked(step.tool, params: step.arguments, app: app, session: session)
            try waitForUser(in: app, connection: connection)
            // Right after the action, so the waits and reads that follow leave the user their focus.
            defer {
              latest?.endedAt = Date()
              focusReturned = view.restore(from: app.pid) || focusReturned
            }
            let previous = latest
            latest = LatestAction()
            if worksInLockedWindows(), worksOnLockedWindows(step.tool, params: step.arguments) {
              shown.begin()
              if !actedLocked { lockedBefore = LockedLook(app: app, params: step.arguments) }
              (acted, actedLocked) = (true, true)
              return try lockedAction(step.tool, app: app, params: step.arguments, session: session)
            }
            let prepared = try prepareAction(step.tool, app: app, params: step.arguments, session: session)
            if !acted { before = baseline(app: app, params: prepared.params, session: session, given: prepared.baseline) }
            acted = true
            latest?.read = prepared.baseline
            let press = PressEvidence(prepared, app: app, session: session)
            var reply = try performAction(prepared, app: app, session: session, link: &link) { shown.beginForAction(prepared.tool, app: app) }
            // An error the app answered a press with is settled by what only this press explains. Any other change may come
            // from an earlier step or the app itself, and the next step would act on a guess.
            if reply[appErrorKey] != nil, let press, press.showsEffect(waiting: pressEffectSeconds) { reply[appErrorKey] = nil }
            latest?.isVerified = reply["verified"] as? Bool == true
            // What came before it may still be taking effect.
            if reply["delivery"] as? String == "unchanged" { latest = previous }
            return reply
          }
        }
      } catch let stop as PlanStop {
        failure = stop.failure
      }
      focusReturned = view.restore(from: app.pid) || focusReturned
      // Without an effect there is nothing to report but the failure.
      let state = !connection.effectBegan ? nil : actedLocked ? lockedChange(app: app, session: session, since: lockedBefore) : acted ? observeChange(app: app, session: session, watch: watch, before: before, didNothing: latest == nil, latest: latest?.read, link: link) : nil
      return (app.name, state, focusReturned, failure)
    }
  } }
}
