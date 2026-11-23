import CoachCore
import Foundation
import Observation

/// Keeps the coach's notebook on the device, next to the game library.
@MainActor
@Observable
final class NotebookStore {
    private(set) var notebook: CoachNotebook
    @ObservationIgnored private let url: URL?

    init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RealChess", isDirectory: true)
        url = directory?.appendingPathComponent("notebook.json")
        if let url, let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(CoachNotebook.self, from: data) {
            notebook = stored
        } else {
            notebook = CoachNotebook()
        }
    }

    func update(_ change: (inout CoachNotebook) -> Void) {
        change(&notebook)
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(notebook).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
