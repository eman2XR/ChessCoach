import CoachCore
import Foundation
import Observation
import os

/// Lessons written each day from the player's recent games and published to the ChessCoach repository on GitHub.
/// They are downloaded with a read-only token kept in the keychain and cached on the device, so they also work
/// offline.
@MainActor
@Observable
final class DailyLessonStore {
    struct Entry: Codable, Hashable, Identifiable {
        var id: String
        var date: String
        var title: String
        var summary: String
        var theme: String?
        var file: String
        var updated: String?
    }

    enum State: Equatable {
        case idle
        case loading
        case needsToken
        case failed(String)
    }

    nonisolated static let repository = "eman2XR/ChessCoach"
    nonisolated static let tokenAccount = "github-read-token"

    private(set) var entries: [Entry] = []
    private(set) var lessons: [String: Lesson] = [:]
    private(set) var state: State = .idle
    private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "DailyLessons")

    @ObservationIgnored var completedIDs: () -> Set<String> = { [] }

    // Publication order also distinguishes multiple lessons on the same day.
    static func retained(_ published: [Entry], completed: Set<String>) -> [Entry] {
        published.filter { $0.id == published.last?.id || !completed.contains($0.id) }
    }

    var hasToken: Bool { KeychainStore.read(Self.tokenAccount) != nil }

    /// Newest first, with their lessons.
    var available: [(entry: Entry, lesson: Lesson)] {
        entries.reversed().compactMap { entry in lessons[entry.id].map { (entry, $0) } }
    }

    init() {
        loadCache()
    }

    func saveToken(_ token: String) -> Bool {
        KeychainStore.save(token.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.tokenAccount)
    }

    func removeToken() {
        KeychainStore.delete(Self.tokenAccount)
        state = .needsToken
    }

    /// Download new lessons and revisions even when the original is already cached.
    func refresh() async {
        guard let token = KeychainStore.read(Self.tokenAccount) else {
            state = .needsToken
            return
        }
        guard state != .loading else { return }
        state = .loading
        do {
            let published = try JSONDecoder().decode([Entry].self, from: try await Self.download("lessons/index.json", token: token))
            let index = Self.retained(published, completed: completedIDs())
            let previous = entries
            for entry in index where lessons[entry.id] == nil ||
                previous.first(where: { $0.id == entry.id })?.updated != entry.updated {
                let data = try await Self.download(entry.file, token: token)
                if let lesson = try Curriculum.dailyLesson(from: data) {
                    lessons[entry.id] = lesson
                    try data.write(to: cacheURL(for: entry.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
            // Commit the new list before discarding any offline copies.
            guard index.allSatisfy({ lessons[$0.id] != nil }) else { throw URLError(.cannotDecodeContentData) }
            try JSONEncoder().encode(index).write(to: cacheURL(for: "index"),
                                                  options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            entries = index
            let keep = Set(index.map(\.id))
            lessons = lessons.filter { keep.contains($0.key) }
            let cached = (try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)) ?? []
            for file in cached where file.pathExtension == "json" && file.lastPathComponent != "index.json" {
                if !keep.contains(file.deletingPathExtension().lastPathComponent) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            state = .idle
            logger.info("Daily lessons: \(published.count) published, \(self.lessons.count) on the device")
        } catch {
            state = .failed(error.localizedDescription)
            logger.error("Daily lessons could not be downloaded: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The published index alone, oldest first, for a background check that doesn't need the lessons themselves.
    nonisolated static func fetchIndex() async throws -> [Entry] {
        guard let token = KeychainStore.read(tokenAccount) else { throw DailyLessonError.tokenRejected }
        return try JSONDecoder().decode([Entry].self, from: try await download("lessons/index.json", token: token))
    }

    private nonisolated static func download(_ path: String, token: String) async throws -> Data {
        guard let url = URL(string: "https://api.github.com/repos/\(Self.repository)/contents/\(path)") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: return data
        case 401, 403: throw DailyLessonError.tokenRejected
        case 404: throw DailyLessonError.notFound(path)
        default: throw DailyLessonError.http(status)
        }
    }

    // MARK: Cache

    private var cacheDirectory: URL {
        let directory = URL.applicationSupportDirectory.appending(path: "RealChess/DailyLessons", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func cacheURL(for id: String) -> URL {
        cacheDirectory.appending(path: "\(id).json")
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL(for: "index")),
              let index = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = index
        for entry in index {
            if let data = try? Data(contentsOf: cacheURL(for: entry.id)), let lesson = try? Curriculum.dailyLesson(from: data) {
                lessons[entry.id] = lesson
            }
        }
    }
}

enum DailyLessonError: LocalizedError {
    case tokenRejected
    case notFound(String)
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .tokenRejected: "GitHub didn't accept the token. Check that it can read the ChessCoach repository's contents."
        case .notFound(let path): "No lessons have been published yet (\(path) is missing)."
        case .http(let status): "GitHub answered with status \(status)."
        }
    }
}
