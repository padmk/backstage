// Captures one window, at one image pixel per window point so its coordinates work with click_at, and with
// recognizeText also the text in the image.

import AppKit
import ApplicationServices
import ScreenCaptureKit

private let captureTimeoutSeconds = 15

struct CapturedWindow: Sendable {
  let image: CGImage
  let title: String
}
private let maxFrameDifference: CGFloat = 24

// One of the app's ordinary windows as ScreenCaptureKit lists it.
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

func captureWindow(pid: pid_t, window: AXUIElement, recognizeText: Bool = false) throws -> JSON {
  let captured = try captureImage(pid: pid, window: window)
  let image = captured.image
  guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
    throw HelperError(code: "action_failed", message: "The image could not be encoded.")
  }
  let reply: JSON = ["png_base64": png.base64EncodedString(), "width": image.width, "height": image.height, "title": captured.title]
  return recognizeText ? addingRecognizedText(to: reply, image: image) : reply
}

func captureImage(pid: pid_t, window: AXUIElement) throws -> CapturedWindow {
  try requirePermission(.screenRecording, for: "A screenshot")
  guard let target = frame(of: window) else {
    throw HelperError(code: "action_failed", message: "The window has no position.")
  }
  let number = windowNumber(of: window)
  let title = textAttribute(window, kAXTitleAttribute)
  let outcome = AsyncOutcome<CapturedWindow>()
  Task.detached {
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
      let windows = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
      let candidates = windows.map {
        CaptureCandidate(number: $0.windowID, frame: $0.frame, title: $0.title)
      }
      let match = windows[try captureMatch(candidates, number: number, frame: target, title: title).get()]
      let configuration = SCStreamConfiguration()
      configuration.width = Int(match.frame.width)
      configuration.height = Int(match.frame.height)
      configuration.showsCursor = false
      let filter = SCContentFilter(desktopIndependentWindow: match)
      let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
      outcome.set(.success(CapturedWindow(image: image, title: match.title ?? "")))
    } catch {
      outcome.set(.failure(error))
    }
  }
  guard let result = outcome.wait(until: .now() + .seconds(captureTimeoutSeconds)) else {
    throw HelperError(code: "timeout", message: "The capture did not finish in time.")
  }
  return try result.get()
}
