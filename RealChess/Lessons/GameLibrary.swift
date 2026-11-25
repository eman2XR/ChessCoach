import CoachCore
import Foundation
import Observation
import os

/// The student's saved games, from the app and chess.com, and the lessons built from them. Stored as JSON in
/// Application Support so it survives launches.
@MainActor
@Observable
final class GameLibrary {
    enum ImportState: Equatable {
        case idle
        case downloading
        case reviewing(game: Int, of: Int, fraction: Double)
        case failed(String)
    }

    private struct Stored: Codable {
        var records: [GameRecord]
        var lessons: [Lesson]
        var completedLessonIDs: Set<String>
    }

    private(set) var records: [GameRecord] = []
    private(set) var lessons: [Lesson] = []
    private(set) var completedLessonIDs: Set<String> = []
    private(set) var importState: ImportState = .idle

    var insights: PlayerInsights { PlayerInsights.from(records) }

    /// Lessons not done yet, in the order they were built.
    var openLessons: [Lesson] { lessons.filter { !completedLessonIDs.contains($0.id) } }

    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "Library")
    @ObservationIgnored private let url: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("RealChess", isDirectory: true)
        .appendingPathComponent("library.json")

    init() {
        load()
    }

    var isImporting: Bool {
        switch importState {
        case .downloading, .reviewing: true
        default: false
        }
    }

    /// Downloads the player's recent chess.com games, reviews the new ones with the engine, and rebuilds the lessons.
    func importFromChessCom(username: String, count: Int, analyzer: some PositionAnalyzing, builder: MomentBuilder,
                            rating: Int, notation: Bool, movetimeMs: Int = 150,
                            completion: @escaping @MainActor (GameLibrary) -> Void = { _ in }) {
        guard !isImporting else { return }
        importState = .downloading
        importTask = Task {
            do {
                let downloaded = try await ChessComClient().recentGames(of: username, count: count)
                let known = Set(records.filter { $0.reviewVersion == GameReviewer.version }.map(\.id))
                let fresh = downloaded.filter { !known.contains($0.id) }
                let reviewer = GameReviewer(builder: builder, movetimeMs: movetimeMs)
                for (index, record) in fresh.enumerated() {
                    importState = .reviewing(game: index + 1, of: fresh.count, fraction: 0)
                    let reviewed = await reviewer.review(record, with: analyzer) { fraction in
                        Task { @MainActor [weak self] in
                            self?.importState = .reviewing(game: index + 1, of: fresh.count, fraction: fraction)
                        }
                    }
                    if Task.isCancelled { break }
                    add(reviewed)
                }
                importState = .idle
                rebuildLessons(rating: rating, notation: notation)
                logger.info("Imported \(fresh.count) chess.com games")
                completion(self)
            } catch {
                importState = .failed(error.localizedDescription)
                logger.error("Import failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancelImport() {
        importTask?.cancel()
        importState = .idle
    }

    /// Adds or replaces a game and saves.
    func add(_ record: GameRecord) {
        records.removeAll { $0.id == record.id }
        records.append(record)
        records.sort { $0.date < $1.date }
        if records.count > 200 { records.removeFirst(records.count - 200) }
        save()
    }

    /// Rebuilds lessons from the most recent reviewed games.
    func rebuildLessons(rating: Int, notation: Bool) {
        lessons = LessonBuilder.lessons(from: Array(records.filter(\.isReviewed).suffix(25)), opponentRating: rating, notation: notation)
        save()
    }

    /// Forgets every game and lesson, for starting over with a new player.
    func clear() {
        records = []
        lessons = []
        completedLessonIDs = []
        importState = .idle
        save()
    }

    func markCompleted(_ lesson: Lesson) {
        completedLessonIDs.insert(lesson.id)
        save()
    }

    /// The lesson after `lesson` that is not done yet.
    func lesson(after lesson: Lesson) -> Lesson? {
        let open = openLessons
        guard let index = open.firstIndex(where: { $0.id == lesson.id }) else { return open.first }
        return open.dropFirst(index + 1).first ?? open.first { $0.id != lesson.id }
    }

    /// The player's most recent chess.com rating.
    var latestChessComRating: Int? {
        records.last { $0.source == .chessCom && $0.playerRating != nil }?.playerRating
    }

    private func load() {
        guard let url, let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        records = stored.records
        lessons = stored.lessons
        completedLessonIDs = stored.completedLessonIDs
    }

    private func save() {
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(records: records, lessons: lessons, completedLessonIDs: completedLessonIDs))
            try data.write(to: url, options: .atomic)
        } catch {
            logger.error("Saving the library failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
