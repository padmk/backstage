import SwiftUI

// A folded pointer above the ridges. The Dock artwork and the sidebar share this 100-unit drawing.
struct Horizon: View {
  var landscapeOnly = false

  static var pointer: Path {
    Path { p in
      p.move(to: CGPoint(x: 24, y: 19))
      p.addQuadCurve(to: CGPoint(x: 28, y: 17), control: CGPoint(x: 24, y: 15))
      p.addLine(to: CGPoint(x: 80, y: 54))
      p.addQuadCurve(to: CGPoint(x: 79, y: 59), control: CGPoint(x: 83, y: 57))
      p.addLine(to: CGPoint(x: 51, y: 59))
      p.addLine(to: CGPoint(x: 33, y: 79))
      p.addQuadCurve(to: CGPoint(x: 28, y: 77), control: CGPoint(x: 28, y: 83))
      p.closeSubpath()
    }
  }

  var body: some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 100, y: size.height / 100)
      let top = CGPoint(x: 50, y: 0), bottom = CGPoint(x: 50, y: 100)
      let sky = landscapeOnly ? [Color.clear, rgb(0x3E458B), rgb(0xFFAB86)] : [rgb(0x292377), rgb(0x626BEC), rgb(0xED97AA), rgb(0xFFCB85)]
      let frame = Path(CGRect(x: 0, y: 0, width: 100, height: 100))
      context.fill(frame, with: .linearGradient(Gradient(colors: sky), startPoint: top, endPoint: CGPoint(x: 50, y: 70)))
      let sun = landscapeOnly ? CGRect(x: 57, y: 45, width: 21, height: 21) : CGRect(x: 58, y: 20, width: 26, height: 26)
      context.fill(Path(ellipseIn: sun), with: .linearGradient(Gradient(colors: [rgb(0xFFF9C9), rgb(0xFFB05D)]),
        startPoint: sun.origin, endPoint: CGPoint(x: sun.midX, y: sun.maxY)))

      func ridge(_ start: CGFloat, _ end: CGFloat, _ right: Bool, _ color: Int, _ shade: Int) {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: start))
        p.addCurve(to: CGPoint(x: 100, y: end), control1: CGPoint(x: right ? 68 : 31, y: start),
                   control2: CGPoint(x: right ? 70 : 43, y: end))
        p.addLine(to: CGPoint(x: 100, y: 100))
        p.addLine(to: CGPoint(x: 0, y: 100))
        context.fill(p, with: .linearGradient(Gradient(colors: [rgb(color), rgb(shade)]),
          startPoint: CGPoint(x: 50, y: min(start, end)), endPoint: bottom))
      }
      ridge(74, 42, true, 0xAC79D4, 0x564ED5)
      ridge(41, 79, false, 0x7277FF, 0x3D39B4)
      ridge(84, 55, true, 0x424FE1, 0x241F86)
      ridge(61, 93, false, 0x303CBB, 0x171550)
      ridge(96, 73, true, 0x24277E, 0x111039)

      guard !landscapeOnly else { return }
      context.drawLayer { layer in
        layer.addFilter(.shadow(color: .black.opacity(0.35), radius: size.width * 0.035, y: size.height * 0.03))
        layer.fill(Self.pointer, with: .color(rgb(0xFFFAED)))
        var fold = Path()
        fold.move(to: CGPoint(x: 25, y: 18))
        fold.addLine(to: CGPoint(x: 51, y: 59))
        fold.addLine(to: CGPoint(x: 33, y: 79))
        fold.addQuadCurve(to: CGPoint(x: 28, y: 77), control: CGPoint(x: 28, y: 83))
        layer.clip(to: Self.pointer)
        layer.fill(fold, with: .linearGradient(Gradient(colors: [.white, rgb(0xBBCCFF)]), startPoint: top, endPoint: bottom))
      }
    }
  }

  nonisolated private func rgb(_ value: Int) -> Color {
    Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
  }
}
