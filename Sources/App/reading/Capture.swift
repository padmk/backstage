// Captures one window, at one image pixel per window point so its coordinates work with click_at, and with
// recognizeText also the text in the image.

import AppKit
import ApplicationServices
import ScreenCaptureKit

private let captureTimeoutSeconds = 15

struct CapturedWindow: Sendable {
  let image: CGImage
  let title: String
  // The app draws only while its window can be seen, and this one could not.
  var mayBeOld = false
}
private let maxFrameDifference: CGFloat = 24

private typealias AssociatedWindows = @convention(c) (Int32, CGWindowID) -> Unmanaged<CFArray>?
private let associatedWindows = lookUp("SLSCopyAssociatedWindows", as: AssociatedWindows.self, in: skyLight)
let attachedWindowsAreKnown = mainConnection != nil && associatedWindows != nil

// The windows macOS keeps together with this one, such as its sheet, a popover or the toolbar in full screen. Nil when it does not say.
private func attachedWindows(of number: CGWindowID) -> [CGWindowID]? {
  guard let mainConnection, let associatedWindows else { return nil }
  return associatedWindows(mainConnection(), number)?.takeRetainedValue() as? [CGWindowID]
}

// One of the app's ordinary windows, or the one asked for on any layer, such as a panel of the menu bar, as ScreenCaptureKit lists it.
struct CaptureCandidate {
  let number: CGWindowID
  let frame: CGRect
  // An empty title is evidence. A missing title is not.
  let title: String?
}

// Which candidate is the window asked for, by its window number when that can be read. Without one, windows at
// the same place need a unique matching title. Visibility cannot identify the requested window.
func captureMatch(_ candidates: [CaptureCandidate], number: CGWindowID?, frame target: CGRect, title: String?) -> Result<Int, HelperError> {
  if let number {
    guard let index = candidates.firstIndex(where: { $0.number == number }) else {
      return .failure(HelperError(code: "window_not_found", message: "The window could not be found for capture. Read the state again."))
    }
    return .success(index)
  }
  let difference = { (candidate: CaptureCandidate) -> CGFloat in
    abs(candidate.frame.minX - target.minX) + abs(candidate.frame.minY - target.minY)
      + abs(candidate.frame.width - target.width) + abs(candidate.frame.height - target.height)
  }
  let matches = candidates.indices.filter { difference(candidates[$0]) <= maxFrameDifference }
  // An unreadable title could also belong to the requested window.
  let possible = matches.filter { candidates[$0].title == nil || candidates[$0].title == title }
  guard let title, possible.count == 1, let picked = possible.first, candidates[picked].title == title else {
    return .failure(HelperError(code: "window_not_found", message: "The window could not be matched for capture (\(matches.count) candidates)."))
  }
  return .success(picked)
}

func captureWindow(app: AppIdentity, window: AXUIElement, recognizeText: Bool = false) throws -> JSON {
  let captured = try captureImage(app: app, window: window)
  let image = captured.image
  guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
    throw HelperError(code: "action_failed", message: "The image could not be encoded.")
  }
  var reply: JSON = ["png_base64": png.base64EncodedString(), "width": image.width, "height": image.height, "title": captured.title]
  if captured.mayBeOld { reply["note"] = "This app draws only while its window can be seen, and this window is in the Dock, hidden or on another Space, so the picture may be older than what get_window_state tells." + (NSRunningApplication(processIdentifier: app.pid)?.isHidden == true ? " set_window with state shown has it draw, behind the user's windows." : "") }
  return recognizeText ? addingRecognizedText(to: reply, image: image) : reply
}

func captureImage(app: AppIdentity, window: AXUIElement) throws -> CapturedWindow {
  try requirePermission(.screenRecording, for: "A screenshot")
  let pid = app.pid, isFresh = bringPictureUpToDate(of: window, app: app)
  guard let target = frame(of: window) else {
    throw HelperError(code: "action_failed", message: "The window has no position.")
  }
  let number = windowNumber(of: window) ?? (stringAttribute(window, kAXRoleAttribute) == kAXMenuRole ? MenuBarItems.windowNumber(ofPart: window, pid: pid) : nil)
  let title = textAttribute(window, kAXTitleAttribute)
  let outcome = AsyncOutcome<CapturedWindow>()
  Task.detached {
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
      let windows = content.windows.filter { $0.owningApplication?.processID == pid && ($0.windowLayer == 0 || $0.windowID == number) }
      let candidates = windows.map {
        CaptureCandidate(number: $0.windowID, frame: $0.frame, title: $0.title)
      }
      let match = windows[try captureMatch(candidates, number: number, frame: target, title: title).get()]
      // macOS pictures what is attached to a window along with it and scales the whole down when that reaches beyond the window. So
      // the picture is made as large as all of it and cut to the window; its points must be those of the window.
      let attached = attachedWindows(of: match.windowID)
      let area = content.windows.filter { window in
        window.owningApplication?.processID == pid && window.isOnScreen == match.isOnScreen && attached?.contains(window.windowID) == true
      }.reduce(match.frame) { $0.union($1.frame) }
      let configuration = SCStreamConfiguration()
      configuration.width = Int(area.width)
      configuration.height = Int(area.height)
      configuration.includeChildWindows = attached != nil
      configuration.showsCursor = false
      let filter = SCContentFilter(desktopIndependentWindow: match)
      var image: CGImage
      do {
        image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
      } catch {
        // For some seconds after Spaces change, macOS refuses to begin (27.3.1). The route for a locked screen still works.
        // try?: one more try is left.
        if let picture = try? lockedImage(of: LockedWindow(number: match.windowID, title: match.title ?? "", bounds: match.frame)) {
          return outcome.set(.success(CapturedWindow(image: picture, title: match.title ?? "")))
        }
        try await Task.sleep(for: .seconds(0.5))
        image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
      }
      if area != match.frame {
        guard let own = image.cropping(to: match.frame.offsetBy(dx: -area.minX, dy: -area.minY)) else {
          throw HelperError(code: "action_failed", message: "The window could not be cut out of its picture.")
        }
        image = own
      }
      outcome.set(.success(CapturedWindow(image: image, title: match.title ?? "")))
    } catch {
      outcome.set(.failure(error))
    }
  }
  guard let result = outcome.wait(until: .now() + .seconds(captureTimeoutSeconds)) else {
    throw HelperError(code: "timeout", message: "The capture did not finish in time.")
  }
  var captured = try result.get()
  captured.mayBeOld = !isFresh
  return captured
}
