import Foundation
import Observation
import os

/// The player's spoken questions to the coach, with the coach's answers and where on the board they were asked.
/// They are kept on the device and uploaded to the ChessCoach repository, one file per day and device in
/// `questions/`, where the daily lesson run reads them: what the player asks shows what they don't yet see.
@MainActor
@Observable
final class QuestionLog {
    struct Entry: Codable, Hashable, Identifiable {
        var id: String
        var date: String
        var device: String
        var question: String
        var answer: String
        var answeredBy: String
        var fen: String
        var playerSide: String
        var moveNumber: Int
        var lastMove: String?
        var lesson: String?
        var lessonID: String?
        var lessonPosition: Int?
        /// The facts worked out with the engine for answering it, kept so answers can be checked later.
        var facts: [String]? = nil
    }

    private struct Stored: Codable {
        var entries: [Entry] = []
        var uploaded: Set<String> = []
    }

    /// Why the last upload didn't happen, if it didn't: shown in Settings so a read-only token can be fixed.
    private(set) var uploadProblem: String?

    private var stored = Stored()
    private var isUploading = false
    private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "Questions")
    private static let folder = "questions"
    private static let kept = 500

    static var device: String {
        #if os(visionOS)
        "vision-pro"
        #else
        "iphone"
        #endif
    }

    var pendingCount: Int { stored.entries.filter { !stored.uploaded.contains($0.id) }.count }

    init() {
        if let data = try? Data(contentsOf: Self.url), let saved = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = saved
        }
    }

    /// Keeps one question and its answer, then tries to upload everything not yet uploaded.
    func record(_ entry: Entry) {
        stored.entries.append(entry)
        if stored.entries.count > Self.kept {
            let dropped = stored.entries.prefix(stored.entries.count - Self.kept).map(\.id)
            stored.entries.removeFirst(dropped.count)
            stored.uploaded.subtract(dropped)
        }
        save()
        Task { await upload() }
    }

    /// Uploads the questions not yet in the repository, merged into each day's file.
    func upload() async {
        guard !isUploading, let token = KeychainStore.read(DailyLessonStore.tokenAccount) else { return }
        let pending = stored.entries.filter { !stored.uploaded.contains($0.id) }
        guard !pending.isEmpty else { return }
        isUploading = true
        defer { isUploading = false }
        for (day, entries) in Dictionary(grouping: pending, by: { String($0.date.prefix(10)) }) {
            let path = "\(Self.folder)/\(day)-\(Self.device).json"
            do {
                try await merge(entries, into: path, token: token)
                stored.uploaded.formUnion(entries.map(\.id))
                save()
                uploadProblem = nil
                logger.info("Uploaded \(entries.count) questions to \(path, privacy: .public)")
            } catch {
                uploadProblem = error.localizedDescription
                logger.error("Questions could not be uploaded: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
    }

    /// Adds `entries` to the file at `path`, creating it if needed. A file changed meanwhile is read again once.
    private func merge(_ entries: [Entry], into path: String, token: String, retry: Bool = true) async throws {
        let existing = try await read(path, token: token)
        var all = existing.entries
        let known = Set(all.map(\.id))
        all += entries.filter { !known.contains($0.id) }
        all.sort { $0.date < $1.date }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var body: [String: Any] = [
            "message": "Questions from the \(Self.device == "iphone" ? "iPhone" : "Vision Pro"), \(path.dropFirst(Self.folder.count + 1).prefix(10))",
            "content": try encoder.encode(all).base64EncodedString(),
        ]
        if let sha = existing.sha { body["sha"] = sha }
        var request = Self.request(path, token: token)
        request.httpMethod = "PUT"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200, 201: return
        case 409, 422 where retry: try await merge(entries, into: path, token: token, retry: false)
        case 401, 403, 404: throw QuestionUploadError.noWriteAccess
        case let status: throw DailyLessonError.http(status)
        }
    }

    private func read(_ path: String, token: String) async throws -> (entries: [Entry], sha: String?) {
        let (data, response) = try await URLSession.shared.data(for: Self.request(path, token: token))
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200:
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let encoded = object["content"] as? String, let sha = object["sha"] as? String,
                  let content = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else { return ([], nil) }
            return ((try? JSONDecoder().decode([Entry].self, from: content)) ?? [], sha)
        case 404: return ([], nil)
        case 401, 403: throw QuestionUploadError.noWriteAccess
        case let status: throw DailyLessonError.http(status)
        }
    }

    private static func request(_ path: String, token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(DailyLessonStore.repository)/contents/\(path)") ?? URL(filePath: "/"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    private static var url: URL {
        let directory = URL.applicationSupportDirectory.appending(path: "RealChess", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "questions.json")
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: Self.url, options: .completeFileProtectionUntilFirstUserAuthentication)
    }
}

enum QuestionUploadError: LocalizedError {
    case noWriteAccess

    var errorDescription: String? {
        "The GitHub token can't write to the ChessCoach repository. Give it Contents: Read and write to upload your questions."
    }
}
