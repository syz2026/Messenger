import Foundation
import Vision
import UIKit
import ReplyLocalCore

enum ScreenshotTextExtractorError: LocalizedError {
    case invalidImage
    case recognitionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "That image couldn't be read."
        case .recognitionFailed(let reason):
            return "Couldn't read text from the image: \(reason)"
        }
    }
}

/// Extracts text lines from a screenshot using Apple's Vision framework. Runs
/// entirely on-device (NFR-1/NFR-2) — no image or text leaves the phone.
struct ScreenshotTextExtractor {
    func recognizeLines(in image: UIImage) async throws -> [RecognizedLine] {
        guard let cgImage = image.cgImage else {
            throw ScreenshotTextExtractorError.invalidImage
        }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                // No completion handler: `perform` runs synchronously and invokes
                // the handler before throwing, which previously caused a
                // double-resume (success handler + thrown error) and a crash.
                // Read `request.results` after `perform` for exactly one resume.
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                // Off: language correction silently rewrites slang/names/handles in
                // chat text; the user confirms/edits the parsed result anyway.
                request.usesLanguageCorrection = false

                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    let lines = observations.compactMap { observation -> RecognizedLine? in
                        guard let candidate = observation.topCandidates(1).first else { return nil }
                        return RecognizedLine(
                            text: candidate.string,
                            boundingBox: observation.boundingBox,
                            confidence: candidate.confidence
                        )
                    }
                    continuation.resume(returning: lines)
                } catch {
                    continuation.resume(throwing: ScreenshotTextExtractorError.recognitionFailed(error.localizedDescription))
                }
            }
        }
    }
}

private extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
