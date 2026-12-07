// The button of a permission that is off says where it leads.

@testable import App
import Testing

@Suite struct PermissionLabelTests {
  @MainActor @Test func aDeniedPermissionLeadsToSystemSettings() {
    let model = ControlModel(live: false)
    model.permissions[.screenRecording] = .notAsked
    #expect(model.allowLabel(for: .screenRecording) == ControlTexts.allow)
    model.permissions[.screenRecording] = .denied
    #expect(model.allowLabel(for: .screenRecording) == ControlTexts.openSettings)
    model.permissions[.audioRecording] = .notAsked
    model.inSettings.insert(SystemPermission.audioRecording.rawValue)
    #expect(model.allowLabel(for: .audioRecording) == ControlTexts.openSettings)
  }
}
