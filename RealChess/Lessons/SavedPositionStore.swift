import CoachCore
import Foundation
import Observation

/// A position the player kept to look at again: where it came from, its answer when known, and their own notes.
struct SavedPosition: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var fen: String
    var title: String
    /// Where it came from, such as "Example 3 of 5" or "Move 14, White to move".
    var source: String
    /// What the coach said when the position was set, when it came from a lesson.
    var intro: String?
    var solutionUCIs: [String] = []
    var solutionSAN: String?
    var explanation: String?
    var mateIn: Int?
    var note = ""

    init(fen: String, title: String, source: String, intro: String? = nil, solutionUCIs: [String] = [],
         solutionSAN: String? = nil, explanation: String? = nil, mateIn: Int? = nil) {
        self.fen = fen
        self.title = title
        self.source = source
        self.intro = intro
        self.solutionUCIs = solutionUCIs
        self.solutionSAN = solutionSAN
        self.explanation = explanation
        self.mateIn = mateIn
    }

    // Fields added later read as empty from older files.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try container.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        fen = try container.decode(String.self, forKey: .fen)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Saved position"
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        intro = try container.decodeIfPresent(String.self, forKey: .intro)
        solutionUCIs = try container.decodeIfPresent([String].self, forKey: .solutionUCIs) ?? []
        solutionSAN = try container.decodeIfPresent(String.self, forKey: .solutionSAN)
        explanation = try container.decodeIfPresent(String.self, forKey: .explanation)
        mateIn = try container.decodeIfPresent(Int.self, forKey: .mateIn)
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    /// The side to move, in words.
    var sideToMove: String { fen.split(separator: " ").dropFirst().first == "b" ? "Black to move" : "White to move" }

    /// The answer in standard notation, when it is known.
    var answerSAN: String? {
        solutionSAN ?? solutionUCIs.first.flatMap { SANFormatter.san(for: $0, from: fen) }
    }

    /// The position as PGN, with the answer and the notes, for pasting into notes or a chess program.
    var pgn: String {
        PositionExport.pgn(fen: fen, title: "\(title), \(source)", date: date, solutionUCI: solutionUCIs.first,
                           note: note, explanation: explanation)
    }
}

/// The positions the player saved, newest first, kept on the device.
@MainActor
@Observable
final class SavedPositionStore {
    private(set) var positions: [SavedPosition] = []
    @ObservationIgnored private let url: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("RealChess", isDirectory: true)
        .appendingPathComponent("saved-positions.json")

    init() {
        if let url, let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            positions = (try? decoder.decode([SavedPosition].self, from: data)) ?? []
        }
    }

    /// Whether this position is already saved; only the placement and side to move count.
    func contains(fen: String) -> Bool {
        positions.contains { Self.key($0.fen) == Self.key(fen) }
    }

    /// Adds a position unless it is already there.
    func add(_ position: SavedPosition) {
        guard !contains(fen: position.fen) else { return }
        positions.insert(position, at: 0)
        save()
    }

    func updateNote(_ note: String, for id: SavedPosition.ID) {
        guard let index = positions.firstIndex(where: { $0.id == id }), positions[index].note != note else { return }
        positions[index].note = note
        save()
    }

    func remove(_ id: SavedPosition.ID) {
        positions.removeAll { $0.id == id }
        save()
    }

    private static func key(_ fen: String) -> String {
        fen.split(separator: " ").prefix(2).joined(separator: " ")
    }

    private func save() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(positions).write(to: url, options: .atomic)
    }
}
