// Run from the repository root. See docs/development.md for the Icon Composer build.
import SwiftUI

@main struct RenderIcon {
  @MainActor static func main() throws {
    let artwork = Horizon().frame(width: 1024, height: 1024)
    try render(artwork, to: "assets/AppIcon.icon/Assets/art.png")
    try render(artwork.clipShape(RoundedRectangle(cornerRadius: 230, style: .continuous)), to: "assets/AppIcon.png")
  }

  @MainActor static func render(_ view: some View, to file: String) throws {
    guard let image = ImageRenderer(content: view).cgImage,
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: URL(fileURLWithPath: file), options: .atomic)
  }
}
