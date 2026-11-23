import CoachCore
import Foundation
import Observation
import os

/// A moment the player flagged on the headset, such as advice that didn't make sense, kept until it is synced to
/// GitHub from the Mac.
struct CoachReport: Codable, Identifiable, Hashable {
    var id: String
    var date: Date
    var fen: String
    var playerSide: Side
    /// The game so far in SAN.
    var moves: [String]
    var coachLine: String?
    var lessonTitle: String?
    /// The player's own words about the problem, when they gave any.
    var note: String?
}

/// Reports saved in Application Support as JSON.
@MainActor
@Observable
final class ReportStore {
    private(set) var reports: [CoachReport] = []

    @ObservationIgnored private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "Reports")
    @ObservationIgnored private let url: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("RealChess", isDirectory: true)
        .appendingPathComponent("reports.json")

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let url, let data = try? Data(contentsOf: url), let stored = try? decoder.decode([CoachReport].self, from: data) {
            reports = stored
        }
    }

    func add(_ report: CoachReport) {
        reports.append(report)
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(reports).write(to: url, options: .atomic)
        } catch {
            logger.error("Saving a report failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
