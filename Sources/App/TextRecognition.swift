// Text recognized in a screenshot, on this Mac with Vision, for views that show no elements. A press by name can click
// where the picture says the name; a recognized change does not prove that an action worked.

import CoreGraphics
import CoreText
import Foundation
import Vision

private let maxRecognizedLines = 200
// A warm recognition takes a fraction of a second; the first one after a boot or an update loads Vision's models,
// which took about 15 seconds when measured.
private let recognitionTimeoutSeconds: TimeInterval = 30
// Left of the request's deadline for encoding and sending the reply.
private let recognitionReserveSeconds: TimeInterval = 1
private let minRecognitionSeconds: TimeInterval = 0.5

let warmRecognitionArgument = "--warm-recognition"
// Nobody waits for the preparation, and on a busy Mac it takes longer than a request may.
private let warmRecognitionSeconds: TimeInterval = 300

// The first recognition of a new build has Vision compile its models, which takes up to half a minute; macOS keeps the
// result for that executable. So a short-lived copy of the app does one ahead of time, once per build and at low
// priority, and the agent that needs it first does not wait.
func prepareRecognition() {
  guard Preferences.isInstalledCopy, let executable = Bundle.main.executableURL else { return }
  let marker = Configuration.stateHome + "/recognition-build"
  let build = Configuration.build
  // try?: without a readable marker it is only done once more.
  guard (try? String(contentsOfFile: marker, encoding: .utf8)) != build else { return }
  let process = Process()
  process.executableURL = executable
  process.arguments = [warmRecognitionArgument]
  process.qualityOfService = .utility
  process.terminationHandler = { ended in
    guard ended.terminationStatus == 0 else { return }
    // try?: see above.
    try? writePrivateFile(Data(build.utf8), to: marker)
  }
  do {
    try process.run()
  } catch {
    appLog.error("Text recognition could not be prepared: \(error.localizedDescription, privacy: .public)")
  }
}

// Recognizes a drawn word, and ends with a failure when that fails.
func warmRecognition() {
  guard let context = CGContext(data: nil, width: 240, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
  context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 240, height: 60))
  context.textPosition = CGPoint(x: 20, y: 20)
  CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Backstage", attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 28, nil)])), context)
  // try?: any failure only leaves the preparation for the next start.
  guard let image = context.makeImage(), let lines = try? recognizedLines(in: image, within: warmRecognitionSeconds), !lines.isEmpty else { exit(1) }
}

struct RecognizedLine: Equatable {
  let text: String
  let confidence: Double
  // In image pixels from the top left, which are window points in a screenshot.
  let frame: CGRect

  var json: JSON {
    ["text": text, "confidence": (confidence * 100).rounded() / 100,
     "frame": [wholePoints(frame.minX), wholePoints(frame.minY), wholePoints(frame.width), wholePoints(frame.height)]]
  }
}

// Vision makes a large image smaller before it reads it, and small text is lost then: of a 3440x1410 window of Blender it
// found 2 lines, and 131 when the same picture was read in parts of this size, which took 0.45 s instead of 0.17 s.
private let largestWhole = 1400
private let partSize = CGSize(width: 1300, height: 1000)
private let partOverlap = 120.0

// The lines in the image, top to bottom and left to right within a row, without empty ones.
func recognizeText(in image: CGImage) async throws -> [RecognizedLine] {
  let parts = recognitionParts(width: image.width, height: image.height)
  guard parts.count > 1 else { return readingOrder(try await linesInPart(image)) }
  let found = try await withThrowingTaskGroup(of: [RecognizedLine].self) { group in
    // The whole too, for lines longer than a part.
    group.addTask { try await linesInPart(image) }
    for part in parts {
      guard let cut = image.cropping(to: part) else { continue }
      group.addTask {
        try await linesInPart(cut).map { RecognizedLine(text: $0.text, confidence: $0.confidence, frame: $0.frame.offsetBy(dx: part.minX, dy: part.minY)) }
      }
    }
    return try await group.reduce(into: []) { $0 += $1 }
  }
  return readingOrder(withoutRepeats(found))
}

// Parts that overlap, so a word at the edge of one is whole in the next.
func recognitionParts(width: Int, height: Int) -> [CGRect] {
  let all = CGRect(x: 0, y: 0, width: width, height: height)
  guard max(width, height) > largestWhole else { return [all] }
  let columns = Int((all.width / partSize.width).rounded(.up)), rows = Int((all.height / partSize.height).rounded(.up))
  let size = CGSize(width: all.width / CGFloat(columns), height: all.height / CGFloat(rows))
  return (0..<rows).flatMap { row in
    (0..<columns).map { column in
      CGRect(x: CGFloat(column) * size.width, y: CGFloat(row) * size.height, width: size.width, height: size.height)
        .insetBy(dx: -partOverlap, dy: -partOverlap / 4).intersection(all).integral
    }
  }
}

// Of lines read twice, the longer one, since the other was cut off at the edge of its part.
func withoutRepeats(_ lines: [RecognizedLine]) -> [RecognizedLine] {
  var kept: [RecognizedLine] = []
  for line in lines.sorted(by: { ($0.frame.width, $0.confidence) > ($1.frame.width, $1.confidence) }) {
    let isRepeat = kept.contains { other in
      let shared = other.frame.intersection(line.frame)
      return !shared.isNull && shared.width * shared.height > line.frame.width * line.frame.height / 2
    }
    if !isRepeat { kept.append(line) }
  }
  return kept
}

private func linesInPart(_ image: CGImage) async throws -> [RecognizedLine] {
  var request = RecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.automaticallyDetectsLanguage = true
  let size = CGSize(width: image.width, height: image.height)
  let observations = try await request.perform(on: image)
  return observations.compactMap { observation -> RecognizedLine? in
    guard let best = observation.topCandidates(1).first else { return nil }
    let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    let corners = [observation.topLeft, observation.topRight, observation.bottomRight, observation.bottomLeft]
      .map { $0.toImageCoordinates(size, origin: .upperLeft) }
    let xs = corners.map(\.x)
    let ys = corners.map(\.y)
    let frame = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    return RecognizedLine(text: text, confidence: Double(min(max(best.confidence, 0), 1)), frame: frame)
  }
}

// Lines whose middles lie within half a line's height of a row's first line share that row.
func readingOrder(_ lines: [RecognizedLine]) -> [RecognizedLine] {
  var rows: [[RecognizedLine]] = []
  for line in lines.sorted(by: { $0.frame.midY < $1.frame.midY }) {
    if let first = rows.last?.first, line.frame.midY - first.frame.midY < min(first.frame.height, line.frame.height) / 2 {
      rows[rows.count - 1].append(line)
    } else {
      rows.append([line])
    }
  }
  return rows.flatMap { $0.sorted { $0.frame.minX < $1.frame.minX } }
}

// Adds the recognized lines to a screenshot reply; when recognition fails or runs out of time, the image still comes
// back, with text_error.
func addingRecognizedText(to reply: JSON, image: CGImage) -> JSON {
  var reply = reply
  do {
    let lines = try recognizedLines(in: image)
    reply["text"] = lines.prefix(maxRecognizedLines).map(\.json)
    if lines.count > maxRecognizedLines { reply["text_truncated"] = true }
  } catch let error as HelperError {
    reply["text_error"] = "\(error.code): \(error.message)"
  } catch {
    reply["text_error"] = "action_failed: Text recognition failed: \(error.localizedDescription)"
  }
  return reply
}

// Recognition runs off the request's thread and within its deadline.
func recognizedLines(in image: CGImage, within seconds: TimeInterval = recognitionTimeoutSeconds) throws -> [RecognizedLine] {
  let timeLeft = currentConnection()?.deadline.map { $0.timeIntervalSinceNow - recognitionReserveSeconds }
  let limit = min(seconds, timeLeft ?? seconds)
  guard limit >= minRecognitionSeconds else { throw HelperError(code: "timeout", message: "No time was left to recognize text.") }
  let outcome = AsyncOutcome<[RecognizedLine]>()
  let task = Task.detached {
    do {
      outcome.set(.success(try await recognizeText(in: image)))
    } catch {
      outcome.set(.failure(error))
    }
  }
  // A cancelled request stops waiting at once, so it does not hold the app's lock while recognition runs on.
  let stopWatching = currentConnection()?.onCancel {
    outcome.set(.failure(HelperError(code: "cancelled", message: "The request was cancelled.")))
    task.cancel()
  }
  defer { stopWatching?() }
  guard let result = outcome.wait(until: .now() + limit) else {
    task.cancel()
    throw HelperError(code: "timeout", message: "Text recognition did not finish in time.")
  }
  return try result.get()
}
