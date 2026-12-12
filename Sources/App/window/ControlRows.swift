import SwiftUI

// MARK: Pieces the tabs share

// One row geometry on every tab: a shared inset, icon size and gap, so text always starts in the same
// column and nothing moves sideways when the tab changes.
let rowInset: CGFloat = 15
let rowIconSide: CGFloat = 34
let rowIconGap: CGFloat = 12

enum RowIcon {
  case app(String)
  case symbol(String)
}

private struct RowIconView: View {
  let icon: RowIcon

  var body: some View {
    switch icon {
    case .app(let bundleId):
      appImage(bundleId: bundleId).resizable().frame(width: rowIconSide, height: rowIconSide)
    case .symbol(let name):
      // A tile, so a symbol has the weight of the app icons beside it.
      Image(systemName: name)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(Palette.sky)
        .frame(width: rowIconSide, height: rowIconSide)
        .background(RoundedRectangle(cornerRadius: 7).fill(Palette.sky.opacity(0.10)))
    }
  }
}

// A row inside a list: an icon, a title with a detail line under it, and a control on the right.
struct ControlRow<Accessory: View>: View {
  let icon: RowIcon
  let title: String
  var detail: String? = nil
  var detailColor: Color = Palette.secondary
  var identifier: String?
  @ViewBuilder let accessory: Accessory

  var body: some View {
    HStack(spacing: rowIconGap) {
      RowIconView(icon: icon).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
          Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
            .layoutPriority(1)
          if let identifier, identifier != title {
            Text(identifier).font(.system(size: 12)).foregroundStyle(Palette.secondary)
              .textSelection(.enabled)
          }
        }.fixedSize(horizontal: false, vertical: true)
        if let detail {
          Text(detail).font(.system(size: 13))
            .foregroundStyle(detailColor).fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 2)
      accessory.fixedSize(horizontal: true, vertical: false)
    }
    .padding(.vertical, 7)
    .frame(minHeight: detail == nil ? 52 : 62)
  }
}

// Starts at the text column, as native grouped lists do.
struct RowDivider: View {
  var body: some View {
    Rectangle().fill(Palette.line).frame(height: 0.5).padding(.leading, rowIconSide + rowIconGap)
  }
}

// The heading and optional note stay outside the grouped rows.
struct ListSection<Content: View>: View {
  let heading: String
  var note: String? = nil
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(heading).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
      if let note {
        Text(note).font(.system(size: 13)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
      }
      VStack(alignment: .leading, spacing: 0) { content }
        .padding(.horizontal, rowInset)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Palette.line, lineWidth: 0.65))
    }
  }
}

// A centered icon and two lines, for a list with nothing in it yet.
struct EmptyState: View {
  let symbol: String
  let title: String
  let detail: String

  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(Palette.sky)
      Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
      Text(detail).font(.system(size: 13)).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 18)
  }
}

func appImage(bundleId: String) -> Image {
  appIcon(path: nil, bundleIdentifier: bundleId).map { Image(nsImage: $0) } ?? Image(systemName: "app.dashed")
}
