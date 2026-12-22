// What waits for the user's answer, above both tabs: the one question after an update from a version with an app list,
// and permissions an agent needed. Nothing here changes until the user chooses.

import SwiftUI

struct WaitingSection: View {
  @ObservedObject var model: ControlModel

  var body: some View {
    if model.needsConfirmation {
      VStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 5) {
          Text(ControlTexts.confirmTitle).font(.system(size: 16, weight: .semibold))
          Text(ControlTexts.confirmDetail).font(.system(size: 13)).foregroundStyle(Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Button(ControlTexts.confirm, action: model.confirmEveryApp).buttonStyle(ChoiceStyle(kind: .primary))
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Palette.sky.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
    if !model.permissionRequests.isEmpty {
      ListSection(heading: ControlTexts.requestsHeading) {
        ForEach(Array(model.permissionRequests.enumerated()), id: \.element.id) { index, request in
          if index > 0 { RowDivider() }
          row(request)
        }
      }
    }
  }

  private func row(_ request: PermissionRequest) -> some View {
    let permission = request.permission
    let opened = model.inSettings.contains(permission.rawValue)
    let client = readableClientName(request.client) ?? ControlTexts.anAgent
    return ControlRow(icon: .symbol(permissionSymbol(permission)), title: permission.name,
                      detail: opened ? ControlTexts.turnOnInSettings : ControlTexts.askedFor(client, permission.purpose),
                      detailColor: opened ? Palette.sky : Palette.secondary) {
      if model.prompting.contains(permission) {
        Text(ControlTexts.waitingForMacOS).font(.system(size: 13)).foregroundStyle(Palette.secondary)
      } else {
        HStack(spacing: 6) {
          Button(ControlTexts.notNow) { model.notNow(request) }.buttonStyle(ChoiceStyle(kind: .plain, compact: true))
          Button(model.allowLabel(for: permission)) {
            if opened { model.openSettings(for: permission) } else { model.allow(permission) }
          }.buttonStyle(ChoiceStyle(kind: .primary, compact: true))
        }
      }
    }
  }
}

func permissionSymbol(_ permission: SystemPermission) -> String {
  switch permission {
  case .screenRecording: "camera.viewfinder"
  case .audioRecording: "waveform"
  }
}
