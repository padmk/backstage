// `backstage call` and `backstage tools`, for agents that work from a shell.

import Foundation
import Testing
@testable import Tool

@Suite struct CallTests {
  @Test func typesNameValuePairsByTheToolsSchema() throws {
    let home = TemporaryHome()
    let helper = try FakeHelper(home: home) { _ in ["result": ["pressed": true] as Object] }
    let result = try cli(home, "call", "press", "app=Notes", "name=1=1", "timeout=2")
    #expect(result.status == 0)
    #expect(parseLine(result.output)?["pressed"] as? Bool == true)
    let params = helper.first("press")?["params"] as? Object
    #expect(params?["name"] as? String == "1=1")
    #expect(params?["timeout"] as? Double == 2)
  }

  @Test func takesOneJSONObjectAlsoFromStdin() throws {
    let home = TemporaryHome()
    let helper = try FakeHelper(home: home)
    let plan = #"{"app":"Notes","steps":[{"tool":"press","name":"New"},{"tool":"type_text","text":"a"}]}"#
    #expect(try cli(home, input: plan, "call", "run_actions", "-").status == 0)
    #expect(try cli(home, "call", "run_actions", plan).status == 0)
    #expect(helper.all("run_actions").count == 2)
  }

  // Two commands from the same shell go on with one session, where the numbers of the first still count.
  @Test func callsFromOneCallerShareASession() throws {
    let home = TemporaryHome()
    let helper = try FakeHelper(home: home) { _ in ["result": ["tree": "1 Window"] as Object] }
    for _ in 0..<2 { #expect(try cli(home, "call", "get_window_state", "app=Notes").output == "1 Window\n") }
    _ = try cli(home, "call", "get_window_state", "app=Notes", "full=false", "--session", "other")
    let sessions = helper.all("hello").compactMap { ($0["params"] as? Object)?["session_id"] as? String }
    #expect(sessions.count == 3 && sessions[0] == sessions[1])
    #expect(sessions.last == "shell-other")
    // A read that went through grep would hide that it lists only the changes, so it is whole unless asked otherwise.
    #expect(helper.all("get_window_state").map { ($0["params"] as? Object)?["full"] as? Bool } == [true, true, false])
  }

  // An agent reads in one command and acts in a script it wrote, so both have to be the same caller.
  @Test func anAgentsScriptIsTheAgent() {
    func chain(_ names: String...) -> [CallingProcess] { names.enumerated().map { CallingProcess(name: $1, id: "\(names.count - $0)-\($1)") } }
    let agent = caller(among: chain("zsh", "claude", "node", "T3 Code"))
    #expect(agent.name == "claude")
    #expect(caller(among: chain("Python", "zsh", "claude", "node", "T3 Code")) == agent)
    #expect(caller(among: chain("bash", "python3.15", "zsh", "claude", "node", "T3 Code")) == agent)
    // An agent written in a script language, in a terminal: one session per tab, under its own name.
    let inTab = caller(among: chain("sh", "node", "fish", "login", "Terminal"))
    #expect(inTab.name == "node" && inTab.id == "2-login")
    #expect(caller(among: chain("sh", "python3", "sh", "node")).id == "1-node")
    #expect(caller(among: chain("sh")).name == "shell")
  }

  @Test func aPlanThatStoppedGoesToTheExitStatus() throws {
    let home = TemporaryHome()
    let helper = try FakeHelper(home: home) { _ in ["result": ["completed": 1, "steps": [], "failed": ["step": 2, "code": "not_found"]] as Object] }
    let result = try cli(home, "call", "run_actions", #"{"app":"Notes","steps":[{"tool":"press","name":"New"}]}"#)
    #expect(result.status == 1)
    #expect(result.output.contains("not_found"))
    withExtendedLifetime(helper) {}
  }

  @Test func anErrorGoesToTheExitStatus() throws {
    let home = TemporaryHome()
    let helper = try FakeHelper(home: home) { _ in ["error": ["code": "not_found", "message": "No such control."] as Object] }
    let failed = try cli(home, "call", "press", "app=Notes", "name=Nope")
    #expect(failed.status == 1)
    #expect(failed.output.contains("not_found: No such control."))
    let unsent = try cli(home, "call", "press", "app=Notes", "element=five")
    #expect(unsent.status == 2)
    #expect(unsent.output.contains("whole number"))
    #expect(try cli(home, "call", "press", "{not json").status == 2)
    #expect(try cli(home, "call", "press", "Notes").status == 2)
    #expect(try cli(home, "call", "run_menu_command").output.contains("press"))
    #expect(helper.all("press").count == 1)
  }

  @Test func aScreenshotGoesIntoAFile() throws {
    let home = TemporaryHome()
    let helper = try FakeHelper(home: home) { _ in ["result": ["png_base64": Data("png".utf8).base64EncodedString(), "width": 1] as Object] }
    let path = home.path + "/shot.png"
    let result = try cli(home, "call", "screenshot", "app=Notes", "--out", path)
    #expect(result.output.contains(path))
    #expect(FileManager.default.contents(atPath: path) == Data("png".utf8))
    #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
    withExtendedLifetime(helper) {}
  }

  @Test func explainsTheTools() throws {
    let home = TemporaryHome()
    #expect(try cli(home, "tools").output.contains("run_actions"))
    #expect(try cli(home, "tools", "press").output.contains("near: string"))
    #expect(try cli(home, "tools", "nonsense").status == 2)
  }
}
