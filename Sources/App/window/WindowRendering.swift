// The documentation renderer uses the same workspace as the window, with the whole list visible.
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

// Published illustrations use sample records only, without reading the user's list or requesting grants.
@MainActor private func sampleModel() -> ControlModel {
  let model = ControlModel(live: false)
  let ids = ["com.apple.finder", "com.apple.Notes", "com.apple.Preview", "com.apple.reminders", "com.apple.TextEdit"]
  model.rows = ids.map(AppRow.init)
  model.accessibility = true
  model.permissions = [.screenRecording: .granted, .audioRecording: .notAsked]
  model.relevantGrants = appGrants(forListed: Set(ids), everyApp: false)
  model.grants = Dictionary(uniqueKeysWithValues: model.relevantGrants.map { ($0.id, GrantState.granted) })
  model.login = .off
  model.appNames = Dictionary(uniqueKeysWithValues: model.rows.map { ($0.bundleId, $0.name) })
  let examples = [(1, "used", "claude-code"), (3, "used", "codex"), (2, "added", settingsClient),
                  (0, "used", "codex"), (4, "used", "claude-code"), (1, "added", settingsClient)]
  model.recent = examples.enumerated().map { index, event in
    DecisionRecord(id: index, time: Date().addingTimeInterval(-Double(60 + 300 * index)), bundleId: ids[event.0],
                   decision: event.1, client: event.2)
  }
  return model
}

// Writes window-apps.png, window-setup.png and window-activity.png into the folder; false when one failed.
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
