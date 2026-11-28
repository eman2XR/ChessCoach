import CoachCore
import Foundation
import Observation

/// What the player has won and is working towards, kept beside the game library: trophies, the week's tournament,
/// rating milestones already celebrated, the season goal and the pattern finds already announced.
@MainActor
@Observable
final class StudyStore {
    struct Goal: Codable, Hashable {
        var rating: Int
        var date: Date
        var timeClass: TimeClass
    }

    struct Stored: Codable {
        var trophies: [Trophy] = []
        var tournament: Tournament?
        var celebratedMilestones: Set<String> = []
        var recapWeek: String?
        var announcedPatterns: Set<String> = []
        var goal: Goal?

        init() {}

        // Every field is optional in storage, so later additions still read older files.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            trophies = try container.decodeIfPresent([Trophy].self, forKey: .trophies) ?? []
            tournament = try container.decodeIfPresent(Tournament.self, forKey: .tournament)
            celebratedMilestones = try container.decodeIfPresent(Set<String>.self, forKey: .celebratedMilestones) ?? []
            recapWeek = try container.decodeIfPresent(String.self, forKey: .recapWeek)
            announcedPatterns = try container.decodeIfPresent(Set<String>.self, forKey: .announcedPatterns) ?? []
            goal = try container.decodeIfPresent(Goal.self, forKey: .goal)
        }
    }

    private(set) var state = Stored()
    @ObservationIgnored private let url: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("RealChess", isDirectory: true)
        .appendingPathComponent("study.json")

    init() {
        if let url, let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            state = stored
        }
    }

    func update(_ change: (inout Stored) -> Void) {
        change(&state)
        save()
    }

    /// Forgets everything, for starting over with a new player.
    func clear() {
        state = Stored()
        save()
    }

    private func save() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: url, options: .atomic)
    }
}
