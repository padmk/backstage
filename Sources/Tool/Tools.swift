// The MCP tools and their argument checks. Bad arguments stop here, before any request reaches an app.

import Foundation
import HelperLink

typealias JSON = [String: Any]

private var app: JSON { ["type": "string", "description": "App name, bundle id or pid"] }
private var window: JSON { ["type": ["integer", "string"], "minimum": 0, "description": "Window number or title; default the front one, and others only once timeout is over"] }
private var element: JSON { ["type": "integer", "minimum": 1, "description": "Element number from an earlier reply"] }

// The ways to name what an action acts on: a number, or what the control says.
private func target(_ prefix: String = "") -> [(String, JSON)] {
  [
    ("\(prefix)name", ["type": "string", "maxLength": 500, "description": "Its title, label or text, or for a field the label beside it"]),
    ("\(prefix)role", ["type": "string", "description": "Only this role, such as Button; alone for a control without a name, such as Slider"]),
    ("\(prefix)near", ["type": "string", "maxLength": 500, "description": "With name: the one closest to this text, such as its row's title"]),
    ("\(prefix)element", element),
  ]
}
private var timeout: (String, JSON) { ("timeout", ["type": "number", "minimum": 0, "maximum": 30, "description": "Seconds to wait for name to appear and be enabled; default 3"]) }

private func described(_ rule: JSON, _ description: String) -> JSON {
  var copy = rule
  copy["description"] = description
  return copy
}

// Tools that only read say so, so a client can allow or batch them. Of the tools that act on apps, those that
// only arrange, show or start them are not destructive; input can replace or delete what an app holds, so it is. Hints
// at their default (not read-only, destructive) are left out.
private var reads: JSON { ["readOnlyHint": true, "openWorldHint": false] }
private var acts: JSON { ["destructiveHint": false, "openWorldHint": false] }
private var changes: JSON { ["openWorldHint": false] }

// Unchecked: the schemas are JSON literals (strings, numbers, booleans, arrays and dictionaries, all values), and a
// definition is never changed once the tool list is built, so threads share it only for reading.
struct ToolDefinition: @unchecked Sendable {
  let name: String
  let description: String
  let properties: [(String, JSON)]
  let required: [String]
  let annotations: JSON

  // Every tool also runs on another of the user's Macs.
  var allProperties: [(String, JSON)] { properties + [(computerArgument, computerRule)] }

  // As clients get it. What press says of an argument is said once, there and in the server's instructions, and
  // limits that only matter once broken come back as errors, so the list stays short.
  var listed: JSON {
    let properties = allProperties.map { key, rule -> (String, JSON) in
      var rule = rule.filter { $0.key != "maxLength" && $0.key != "minimum" }
      if name != "press", let shared = rule["description"] as? String, shared == toolsByName["press"]?.rule(for: key)?["description"] as? String { rule["description"] = nil }
      return (key, rule)
    }
    let schema: JSON = ["type": "object", "properties": Dictionary(uniqueKeysWithValues: properties), "required": required]
    return ["name": name, "description": description, "inputSchema": schema, "annotations": annotations]
  }

  func rule(for key: String) -> JSON? { allProperties.first { $0.0 == key }?.1 }
}

// Every agent reads all of this at the start of every session, so each sentence has to earn its place.
let tools: [ToolDefinition] = [
  ToolDefinition(
    name: "list_apps",
    description: "List running apps, whether the screen is locked, and `screen_free` when the user is away and lets you use the screen. `access` marks apps you cannot use. With app: that one, also when it is not running.",
    properties: [("app", ["type": "string", "description": "App name or bundle id"])],
    required: [], annotations: reads),
  ToolDefinition(
    name: "describe_app",
    description: "What you can do in an app: ready operations with their arguments, menu commands with shortcuts, hints, and notes from earlier sessions. For an app or a task you do not know; a control you can name needs none of it. Operations exist for \(appsWithOperations.joined(separator: ", ")).",
    properties: [("app", app), ("query", ["type": "string", "description": "Only what contains this"])],
    required: ["app"], annotations: reads),
  ToolDefinition(
    name: "launch_app",
    description: "Start an app out of sight, or open files or folders in it. `hidden` apps work but show nothing: use set_window state: shown when the user wants to see it.",
    properties: [
      ("app", ["type": "string", "description": "App name or bundle id"]),
      ("files", ["type": "array", "minItems": 1, "maxItems": 20, "items": ["type": "string"] as JSON, "description": "Absolute paths"]),
    ],
    required: ["app"], annotations: acts),
  ToolDefinition(
    name: "run_operation",
    description: "Run a ready operation from describe_app. Faster than the window, and it checks its own result (`verified`).",
    properties: [
      ("app", ["type": "string", "description": "App name or bundle id"]),
      ("operation", ["type": "string", "description": "Such as create"]),
      ("arguments", ["type": "object", "description": "As describe_app lists them"]),
    ],
    required: ["app", "operation"], annotations: changes),
  ToolDefinition(
    name: "get_window_state",
    description: "Read a window as lines of numbered elements; starts the app if needed. Numbers last for the session. Reading the same place again returns only what changed.",
    properties: [
      ("app", app),
      ("window", window),
      ("query", ["type": "string", "maxLength": 500, "description": "Only lines that contain this, wherever they are in the window"]),
      ("full", ["type": "boolean", "description": "Everything, not only changes"]),
      ("screenshot", ["type": "boolean", "description": "Also a picture"]),
      ("root", described(element, "Only inside this element")),
      ("menu_extras", ["type": "boolean", "description": "The app's items on the right of the menu bar instead of a window"]),
      ("menu_bar", ["type": "boolean", "description": "The menu bar instead of a window"]),
      ("max_elements", ["type": "integer", "minimum": 1, "maximum": 5000, "description": "Default 800"]),
    ],
    required: ["app"], annotations: reads),
  ToolDefinition(
    name: "read_text",
    description: "Read an element's whole text where get_window_state cut it (length= shows how long it is), or a link's address.",
    properties: [("app", app)] + target() + [("window", window), timeout, ("start", ["type": "integer", "minimum": 0]), ("length", ["type": "integer", "minimum": 1, "maximum": 50000])],
    required: ["app"], annotations: reads),
  ToolDefinition(
    name: "screenshot",
    description: "Picture of a window; its pixels are click_at's coordinates. text: true adds the text recognized in it with frames [x, y, width, height], for views without elements.",
    properties: [("app", app), ("window", window), ("text", ["type": "boolean"])],
    required: ["app"], annotations: reads),
  ToolDefinition(
    name: "press",
    description: "Press a control, select a row, or run a menu command, in the background. Give name (with near or role when several fit), element, menu or shortcut. When no element has the name, text in the window's picture is clicked. `state` in the reply shows what changed.",
    properties: [("app", app)] + target() + [
      ("menu", ["type": "string", "maxLength": 500, "description": "Menu path such as File > Export\u{2026}; the last title alone when unique"]),
      ("shortcut", ["type": "string", "maxLength": 64, "description": "A menu command's shortcut, such as cmd+shift+s"]),
      ("action", ["type": "string", "description": "Another action the element lists"]),
      ("window", window), timeout,
      ("foreground", ["type": "boolean", "description": "Open a MenuButton, or the app's item from menu_extras, in front of the user; press it again without this to close"]),
    ],
    required: ["app"], annotations: changes),
  ToolDefinition(
    name: "set_value",
    description: "Replace a field's value, move a slider, set a date (2026-01-31 14:30), or choose a pop-up button's item by its title.",
    properties: [("app", app)] + target() + [
      ("value", ["type": "string"]), ("window", window), timeout,
      ("foreground", ["type": "boolean", "description": "Open a pop-up in front of the user when it cannot be set otherwise"]),
    ],
    required: ["app", "value"], annotations: changes),
  ToolDefinition(
    name: "type_text",
    description: "Insert text at a field's cursor or over its selection, or without a target as keys into the app's focused element.",
    properties: [("app", app), ("text", ["type": "string", "maxLength": 100000])] + target() + [("window", window), timeout],
    required: ["app", "text"], annotations: changes),
  ToolDefinition(
    name: "select_text",
    description: "Select text in a field, or put the cursor before or after it, for type_text to replace or insert there.",
    properties: [("app", app)] + target() + [
      ("text", ["type": "string", "maxLength": 10000]),
      ("prefix", ["type": "string", "maxLength": 1000, "description": "Text right before it, when it occurs more than once"]),
      ("suffix", ["type": "string", "maxLength": 1000, "description": "Text right after it"]),
      ("place", ["type": "string", "enum": ["select", "before", "after"]]),
      ("window", window), timeout,
    ],
    required: ["app", "text"], annotations: acts),
  ToolDefinition(
    name: "press_key",
    description: "Send a key or shortcut, such as return or cmd+s. A menu command's shortcut runs that command.",
    properties: [("app", app), ("key", ["type": "string", "maxLength": 64])],
    required: ["app", "key"], annotations: changes),
  ToolDefinition(
    name: "scroll",
    description: "Scroll the area an element is in.",
    properties: [("app", app)] + target() + [
      ("direction", ["type": "string", "enum": ["up", "down", "left", "right"]]),
      ("pages", ["type": "integer", "minimum": 1, "maximum": 20]),
      ("window", window), timeout,
    ],
    required: ["app", "direction"], annotations: acts),
  ToolDefinition(
    name: "drag",
    description: "Drag between two places in a window: elements, names or points.",
    properties: [("app", app), ("window", window), timeout] + ["from_", "to_"].flatMap { end in
      target(end).filter { !$0.0.hasSuffix("role") && !$0.0.hasSuffix("near") }.map { ($0.0, $0.0.hasSuffix("name") ? ["type": "string", "maxLength": 500] : ["type": "integer", "minimum": 1]) }
        + [("\(end)x", ["type": "number", "minimum": 0]), ("\(end)y", ["type": "number", "minimum": 0])]
    },
    required: ["app"], annotations: changes),
  ToolDefinition(
    name: "click_at",
    description: "Click a point in a window, or an element's center, without moving the user's pointer. For views without elements; press is surer.",
    properties: [("app", app), ("x", ["type": "number", "minimum": 0]), ("y", ["type": "number", "minimum": 0])] + target() + [
      ("window", window), timeout,
      ("count", ["type": "integer", "minimum": 1, "maximum": 3]),
      ("button", ["type": "string", "enum": ["left", "right", "middle"]]),
      ("modifiers", ["type": "array", "maxItems": 4, "items": ["type": "string", "enum": ["cmd", "shift", "alt", "ctrl"]] as JSON]),
      ("foreground", ["type": "boolean", "description": "Bring the window forward and use the real pointer"]),
    ],
    required: ["app"], annotations: changes),
  ToolDefinition(
    name: "wait_for",
    description: "Wait until text shows in a window, or with gone until it does not, for timeout seconds (default 10).",
    properties: [
      ("app", app),
      ("text", ["type": "string", "maxLength": 1000]),
      ("role", ["type": "string", "description": "Only in elements of this role"]),
      ("gone", ["type": "boolean"]),
      ("timeout", ["type": "number", "minimum": 0.5, "maximum": 30]),
      ("window", window),
      ("menu_bar", ["type": "boolean"]),
      ("root", described(element, "Only inside this element")),
    ],
    required: ["app", "text"], annotations: reads),
  ToolDefinition(
    name: "run_actions",
    description: "Run steps you already know in one call; much faster than one by one. A step is {\"tool\": \u{2026}} plus that tool's arguments; app can be given once for all. Names are looked up when the step runs, so a step can use what an earlier one opens: [{\"tool\":\"press\",\"name\":\"New\"},{\"tool\":\"set_value\",\"name\":\"Title\",\"value\":\"Trip\"},{\"tool\":\"press\",\"name\":\"Save\"}]. It stops at the first failure (`failed`); optional: true skips a step whose target is not there. `state` shows the combined change.",
    properties: [
      ("app", app),
      ("steps", ["type": "array", "minItems": 1, "maxItems": maxSteps, "items": ["type": "object", "properties": ["tool": ["type": "string", "enum": planToolNames]] as JSON, "required": ["tool"]] as JSON]),
    ],
    required: ["steps"], annotations: changes),
  ToolDefinition(
    name: "list_windows",
    description: "List windows of all apps with title, frame, display and Space, and the displays. Windows on other Spaces can be used too.",
    properties: [("app", ["type": "string", "description": "Only this app's"])],
    required: [], annotations: reads),
  ToolDefinition(
    name: "set_window",
    description: "Change a window's frame, layout, minimized or fullscreen, or hide and show the whole app with state. One change a call.",
    properties: [
      ("app", app),
      ("id", ["type": "integer", "minimum": 1, "description": "Window id from list_windows"]),
      ("window", window),
      ("frame", ["type": "object", "description": "{x, y, width, height} in global points"]),
      ("layout", ["type": "string", "enum": ["maximize", "center", "left_half", "right_half", "top_half", "bottom_half", "top_left", "top_right", "bottom_left", "bottom_right", "left_third", "center_third", "right_third", "left_two_thirds", "right_two_thirds"]]),
      ("display", ["type": ["integer", "string"], "description": "With layout: a display id, next or previous"]),
      ("minimized", ["type": "boolean"]),
      ("fullscreen", ["type": "boolean"]),
      ("state", ["type": "string", "enum": ["hidden", "shown"]]),
      ("foreground", ["type": "boolean", "description": "Needed for what puts the window in front: minimized: false, fullscreen"]),
    ],
    required: ["app"], annotations: acts),
  ToolDefinition(
    name: "close",
    description: "Close a window, or with quit the app. Nothing is forced: a question about unsaved work comes back as outcome_unknown.",
    properties: [
      ("app", app),
      ("id", ["type": "integer", "minimum": 1, "description": "Window id from list_windows"]),
      ("window", window),
      ("quit", ["type": "boolean"]),
    ],
    required: ["app"], annotations: changes),
  ToolDefinition(
    name: "record_audio",
    description: "Record what an app plays into an .m4a, muted for the user, such as a voice message. press or name starts the playback once recording runs. Ends after silence or at seconds.",
    properties: [
      ("app", app),
      ("press", described(element, "Element that starts the playback")),
      ("name", ["type": "string", "maxLength": 500, "description": "Instead of press: what that control says"]),
      ("near", ["type": "string", "maxLength": 500, "description": "With name: the one closest to this text"]),
      ("seconds", ["type": "number", "minimum": 1, "maximum": 180, "description": "Default 60"]),
      ("until_silent", ["type": "number", "minimum": 0.5, "maximum": 30, "description": "Default 3"]),
    ],
    required: ["app"], annotations: acts),
  ToolDefinition(
    name: "note",
    description: "Leave a short tip about an app for later sessions, after finding out something that was not obvious: what works, what to avoid. Nothing private.",
    properties: [("app", app), ("text", ["type": "string", "maxLength": 300])],
    required: ["app", "text"], annotations: acts),
]

// Tools of versions through 0.6 and what does their work now, for an agent that still asks for one.
let replacedTools = [
  "list_operations": "describe_app", "list_menu_commands": "describe_app", "run_menu_command": "press with menu or shortcut", "set_app_state": "set_window with state",
]

let toolsByName = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })

// MARK: Argument checks

// JSON from Foundation keeps true and false as numbers, so they are told apart by their Core Foundation type.
private func isBoolean(_ value: Any) -> Bool {
  guard let number = value as? NSNumber else { return false }
  return CFGetTypeID(number) == CFBooleanGetTypeID()
}

private func numberValue(_ value: Any) -> Double? {
  guard !isBoolean(value), let number = value as? NSNumber else { return nil }
  return number.doubleValue
}

// The same rule as JavaScript's Number.isSafeInteger, which the tool schemas are written for.
// A request that is no tool, such as status, changes no app either.
func isReadOnly(_ name: String) -> Bool { toolsByName[name].map { $0.annotations["readOnlyHint"] as? Bool == true } ?? true }

private let maxSafeInteger = 9_007_199_254_740_991.0
private func isWholeNumber(_ number: Double) -> Bool { number.isFinite && number == number.rounded() && abs(number) <= maxSafeInteger }

// Lengths count UTF-16 units, as the schemas' maxLength does in JavaScript.
private func length(_ value: Any) -> Int? {
  if let text = value as? String { return (text as NSString).length }
  if let list = value as? [Any] { return list.count }
  return nil
}

private func describeLimit(_ value: Any) -> String {
  if let number = numberValue(value), number == number.rounded() { return String(Int(number)) }
  return "\(value)"
}

private func problem(_ key: String, _ value: Any, _ rule: JSON) -> String? {
  let type = rule["type"] as? String
  if type == "string", !(value is String) { return "\(key) must be a string" }
  if type == "boolean", !isBoolean(value) { return "\(key) must be true or false" }
  if type == "object", !(value is [String: Any]) { return "\(key) must be an object" }
  if type == "array", !(value is [Any]) { return "\(key) must be a list" }
  if let minimum = rule["minItems"] as? Int, let count = length(value), count < minimum { return "\(key) needs at least \(minimum) items" }
  if let maximum = rule["maxItems"] as? Int, let count = length(value), count > maximum { return "\(key) takes at most \(maximum) items" }
  if type == "array", let items = rule["items"] as? JSON, let allowed = items["enum"] as? [String], let list = value as? [Any],
     !list.allSatisfy({ ($0 as? String).map(allowed.contains) ?? false }) {
    return "\(key) items must be among \(allowed.joined(separator: ", "))"
  }
  if type == "array", let items = rule["items"] as? JSON, items["type"] as? String == "string", let list = value as? [Any],
     !list.allSatisfy({ $0 is String }) {
    return "\(key) items must be strings"
  }
  if rule["type"] as? [String] == ["integer", "string"], !(value is String), numberValue(value).map(isWholeNumber) != true {
    return "\(key) must be a whole number or a text"
  }
  if type == "integer" {
    guard let number = numberValue(value), isWholeNumber(number) else { return "\(key) must be a whole number" }
  }
  if type == "number" {
    guard let number = numberValue(value), number.isFinite else { return "\(key) must be a number" }
  }
  if let minimum = rule["minimum"], let number = numberValue(value), let limit = numberValue(minimum), number < limit { return "\(key) must be at least \(describeLimit(minimum))" }
  if let maximum = rule["maximum"], let number = numberValue(value), let limit = numberValue(maximum), number > limit { return "\(key) must be at most \(describeLimit(maximum))" }
  if let maximum = rule["maxLength"] as? Int, let count = length(value), count > maximum { return "\(key) is too long" }
  if let allowed = rule["enum"] as? [String], !((value as? String).map(allowed.contains) ?? false) { return "\(key) must be one of \(allowed.joined(separator: ", "))" }
  return nil
}

// Agents give a number where a text is meant, such as 75 for a slider's value or a pid for an app: it is taken as written.
func readingNumbersAsText(_ name: String, _ arguments: JSON) -> JSON {
  guard let tool = toolsByName[name] else { return arguments }
  var read = arguments
  for (key, value) in arguments {
    if tool.rule(for: key)?["type"] as? String == "string", !isBoolean(value), let number = value as? NSNumber { read[key] = number.stringValue }
  }
  if name == "run_actions", let steps = arguments["steps"] as? [Any] {
    read["steps"] = steps.map { step -> Any in
      guard let step = step as? JSON, let tool = step["tool"] as? String else { return step }
      return readingNumbersAsText(tool, step)
    }
  }
  return read
}

// A description of what is wrong with the arguments of a call, or nil. `keys` gives the order the client sent
// them in, so the first problem reported is the first in the request.
func validateArguments(_ name: String, _ arguments: Any, keys: [String]? = nil) -> String? {
  guard let arguments = arguments as? JSON, let tool = toolsByName[name] else { return "arguments must be an object" }
  for key in tool.required where arguments[key] == nil { return "\(key) is required" }
  for key in keys ?? arguments.keys.sorted() {
    guard let value = arguments[key] else { continue }
    guard let rule = tool.rule(for: key) else { return "unknown argument \(key)" }
    if let found = problem(key, value, rule) { return found }
    if key == computerArgument, let text = value as? String, let found = ComputerName.problem(with: text) { return found }
  }
  if name == "run_actions", let steps = arguments["steps"] as? [Any] { return problemWithSteps(steps, app: arguments["app"]) }
  return missingPlace(name, arguments)
}

// Places the schema cannot require, since any of several will do.
private func missingPlace(_ name: String, _ arguments: JSON) -> String? {
  func named(_ prefix: String = "") -> Bool { arguments["\(prefix)element"] != nil || arguments["\(prefix)name"] != nil || arguments["\(prefix)role"] != nil }
  func placed(_ prefix: String = "") -> Bool { named(prefix) || (arguments["\(prefix)x"] != nil && arguments["\(prefix)y"] != nil) }
  switch name {
  case "press" where !named() && arguments["menu"] == nil && arguments["shortcut"] == nil: return "give element, name, menu or shortcut"
  case "set_value", "select_text", "scroll", "read_text":
    return named() ? nil : "give element or name"
  case "record_audio" where arguments["near"] != nil && arguments["name"] == nil: return "near goes with name"
  case "click_at" where !placed(): return "give element, name, or x and y"
  case "drag" where !(placed("from_") && placed("to_")): return "give from_element, from_name or from_x and from_y, and the same for to_"
  default: return nil
  }
}

// Each step is checked as a call of its own tool, so a bad step is refused before any step runs.
private func problemWithSteps(_ steps: [Any], app: Any?) -> String? {
  for (index, step) in steps.enumerated() {
    guard var rest = step as? JSON else { return "step \(index + 1) must be an object" }
    let stepTool = rest.removeValue(forKey: "tool")
    guard let name = stepTool as? String, planToolNames.contains(name) else { return "step \(index + 1): tool must be one of \(planToolNames.joined(separator: ", "))" }
    if let optional = rest.removeValue(forKey: "optional"), !isBoolean(optional) { return "step \(index + 1): optional must be true or false" }
    if rest[computerArgument] != nil { return "step \(index + 1): computer is given once, outside the steps" }
    if rest["app"] == nil { rest["app"] = app }
    if let found = validateArguments(name, rest) { return "step \(index + 1) (\(name)): \(found)" }
  }
  return nil
}
