// The scene keeps the ink and cobalt of the app icon. The rest follows the Mac's appearance on a softly tinted ground.
// System text and symbols use the same contrast in the live window and the offscreen renderer.
import AppKit
import SwiftUI

enum Palette {
  static let rail = Color(red: 0.095, green: 0.115, blue: 0.25)
  static let action = Color(red: 0.22, green: 0.32, blue: 0.80)
  static let canvas = adaptive(light: 0xF1F2F9, dark: 0x1B1D2B)
  static let surface = adaptive(light: 0xFCFCFF, dark: 0x262939)
  static let text = Color.primary
  static let secondary = Color.primary.opacity(0.69)
  static let line = Color.primary.opacity(0.13)
  static let sky = adaptive(light: 0x304ABB, dark: 0xA6BCFF)
  static let amber = adaptive(light: 0x905000, dark: 0xFFD188)
  static let coral = adaptive(light: 0xAD2E3F, dark: 0xFF9D9F)
  static let success = adaptive(light: 0x126647, dark: 0x78E0B4)

  private static func adaptive(light: Int, dark: Int) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                     blue: CGFloat(rgb & 255) / 255, alpha: 1)
    })
  }
}

struct ChoiceStyle: ButtonStyle {
  enum Kind { case plain, primary, onScene }
  let kind: Kind
  var compact = false
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .fixedSize()
      .foregroundStyle(kind == .primary ? Color.white : kind == .onScene ? Palette.rail : Palette.text)
      .padding(.horizontal, compact ? 11 : 15)
      .frame(minHeight: compact ? 28 : 35)
      .background(kind == .primary ? Palette.action : kind == .onScene ? Color.white : Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 8))
      .contentShape(Rectangle())
      .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.72 : 1)
  }
}

func appIcon(path: String?, bundleIdentifier: String) -> NSImage? {
  if let path, FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
  return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    .map { NSWorkspace.shared.icon(forFile: $0.path) }
}
