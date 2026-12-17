import Foundation

/// Only accept an export trained with this app's exact prompt and student.
public struct QwenModelInfo: Sendable {
    public let examples: Int
    public let bestStep: Int?
    public let epochs: Int

    public static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "trained", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? Self(data: data)
    }()

    public init(data: Data) throws {
        struct Report: Decodable {
            let student: String
            let teacher: String
            let system: String
            let examples: Int
            let epochs: Int
            let bestStep: Int?
            let stopReason: String?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let report = try decoder.decode(Report.self, from: data)
        guard report.student == "Qwen/Qwen3.5-0.8B",
              report.teacher == "Qwen/Qwen4-35B-A3B",
              report.system == QwenPrompt.system, report.examples > 0, report.epochs >= 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        switch (report.stopReason, report.bestStep) {
        case (nil, nil) where report.epochs == 2: break
        case (.some(let reason), .some(let step)) where ["plateau", "epoch_limit"].contains(reason) && step >= 0: break
        default: throw CocoaError(.fileReadCorruptFile)
        }
        examples = report.examples
        bestStep = report.bestStep
        epochs = report.epochs
    }
}
