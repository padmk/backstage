// The documentation renderer uses the same workspace as the window, with all of its content visible.
import AppKit
import SwiftUI

private let renderScale: CGFloat = 2

private struct RenderedWindow: View {
  let model: ControlModel
  let selection: ControlSelection

  var body: some View {
    Workspace(model: model, selection: selection, expanded: true)
      .frame(width: controlWindowWidth)
      .frame(minHeight: controlWindowHeight, alignment: .top)
      .fixedSize(horizontal: false, vertical: true)
      .overlay(alignment: .topLeading) {
        HStack(spacing: 8) {
          ForEach([Color.red, .yellow, .green], id: \.self) { color in
            Circle().fill(color).frame(width: 13, height: 13)
          }
        }.padding(16)
      }
      .clipShape(RoundedRectangle(cornerRadius: 18))
      .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.line))
      .shadow(color: .black.opacity(0.25), radius: 14)
      .padding(32)
  }
}

// An NSHostingView in a borderless window that is never ordered in draws AppKit-backed controls such as the
// switches, which ImageRenderer leaves out.
@MainActor private func renderPNG(of view: some View, dark: Bool) -> Data? {
  let hosting = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
  hosting.frame.size = hosting.fittingSize
  let window = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: false)
  window.isOpaque = false
  window.backgroundColor = .clear
  window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
  window.contentView = hosting
  hosting.layoutSubtreeIfNeeded()
  // Lets SwiftUI finish its first update before the drawing.
  RunLoop.main.run(until: Date().addingTimeInterval(0.3))

  let size = hosting.bounds.size
  guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size.width * renderScale), pixelsHigh: Int(size.height * renderScale),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)
  else { return nil }
  bitmap.size = size
  hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
  return bitmap.representation(using: .png, properties: [:])
}

// Published illustrations use sample records only, without reading the user's settings or requesting grants.
@MainActor private func sampleModel() -> ControlModel {
  let model = ControlModel(live: false)
  let ids = ["com.apple.reminders", "com.apple.Notes", "com.apple.finder", "com.apple.iCal", "com.apple.TextEdit", "com.apple.Preview"]
  model.accessibility = true
  model.permissions = [.screenRecording: .granted, .audioRecording: .notAsked]
  model.relevantGrants = namedApart(appGrants.filter { !Set(ids + ["com.apple.mail"]).isDisjoint(with: $0.apps) })
  model.grants = Dictionary(uniqueKeysWithValues: model.relevantGrants.map { ($0.id, $0.id == "mail" ? GrantState.notAsked : .granted) })
  model.excluded = [AppRow(bundleId: "com.apple.Photos")]
  model.login = .off
  model.worksInWindowsWhileLocked = true
  model.notes = [NoteRow(app: AppRow(bundleId: "com.apple.TextEdit"), note: AppNote(text: "Format > Make Plain Text before pasting code.", client: "codex", time: Date()))]
  model.appNames = Dictionary(uniqueKeysWithValues: (ids + ["com.apple.Photos"]).map { ($0, AppRow(bundleId: $0).name) })
  let examples = [("com.apple.reminders", "used", "claude-code"), ("com.apple.iCal", "used", "claude-code"), ("com.apple.Notes", "used", "codex"),
                  ("com.apple.Photos", "excluded", settingsClient), ("com.apple.finder", "used", "codex"), ("com.apple.TextEdit", "used", "codex"),
                  ("com.apple.Preview", "used", "claude-code")]
  model.recent = examples.enumerated().map { index, event in
    ActivityRecord(id: index, time: Date().addingTimeInterval(-Double(20 + 300 * index * index)), bundleId: event.0, event: event.1, client: event.2)
  }
  let use = AgentUse(client: "claude-code", bundleId: "com.apple.reminders", appName: model.appNames["com.apple.reminders"] ?? "", time: Date())
  model.headline = Headline(accessibility: true, needsConfirmation: false, use: use, clients: [])
  return model
}

// Writes window-activity.png and window-settings.png into the folder; false when one failed.
@MainActor func renderControlWindow(into folder: String) -> Bool {
  let application = NSApplication.shared
  application.setActivationPolicy(.prohibited)
  var mode: String?
  if let index = CommandLine.arguments.firstIndex(of: "--sample") {
    guard let theme = CommandLine.arguments.dropFirst(index + 1).first, ["light", "dark"].contains(theme) else { return false }
    mode = theme
  }
  let dark = mode != "light"
  let model = mode == nil ? ControlModel() : sampleModel()
  var succeeded = true
  for tab in ControlTab.allCases {
    let path = (folder as NSString).appendingPathComponent("window-\(tab.rawValue).png")
    guard let data = renderPNG(of: RenderedWindow(model: model, selection: ControlSelection(tab)), dark: dark),
      // Reported below with the path.
      (try? data.write(to: URL(fileURLWithPath: path))) != nil
    else {
      FileHandle.standardError.write(Data("Could not write \(path)\n".utf8))
      succeeded = false
      continue
    }
    print(path)
  }
  return succeeded
}
