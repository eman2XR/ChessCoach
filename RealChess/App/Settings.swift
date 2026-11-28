import CoachCore
import Foundation
import Observation
import Security

/// Which language model writes the coach's words.
/// Who does the coaching: Claude writing every word, OpenAI's live voice model, or the app's own coach.
enum CoachMode: String, CaseIterable, Identifiable {
    case claude
    case live
    case builtIn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .live: "Live voice"
        case .builtIn: "Built-in"
        }
    }

    var summary: String {
        switch self {
        case .claude: "Claude plays the coach's moves at your level, picking from Stockfish's best moves, and writes everything the coach says. Tap the mic to ask it a question."
        case .live: "Talk with the coach while the board is open: ask why a move is good or what your opponent wants. It checks with Stockfish before answering and can be interrupted. Your microphone is only streamed while you speak."
        case .builtIn: "Short spoken comments checked by Stockfish, with no account needed."
        }
    }
}

enum BrainChoice: String, CaseIterable, Identifiable {
    case automatic
    case claude
    case onDevice
    case templates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .claude: "Claude"
        case .onDevice: "On-device model (experimental)"
        case .templates: "Built-in coach"
        }
    }
}

/// When the opponent thinks its move through out loud before playing it.
enum ThinkAloud: String, CaseIterable, Identifiable {
    case importantMoves
    case always
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .importantMoves: "Important moves"
        case .always: "Every move"
        case .never: "Never"
        }
    }
}

/// Which side the student plays.
enum SidePreference: String, CaseIterable, Identifiable {
    case white
    case black
    case random

    var id: String { rawValue }

    var title: String {
        switch self {
        case .white: "White"
        case .black: "Black"
        case .random: "Random"
        }
    }

    func resolve() -> Side {
        switch self {
        case .white: .white
        case .black: .black
        case .random: Bool.random() ? .white : .black
        }
    }
}

/// User preferences, stored in user defaults.
@MainActor
@Observable
final class CoachSettings {
    static let eloRange = 400...3190
    static let defaultClaudeModel = "claude-opus-5-5"
    /// Where a player without a chess.com account starts: the coach plays like a beginner and adjusts from there.
    static let beginnerRating = 600

    private enum Keys {
        static let opponentElo = "opponentElo"
        static let fullStrength = "opponentFullStrength"
        static let side = "sidePreference"
        static let verbosity = "verbosity"
        static let brain = "brain"
        static let claudeModel = "claudeModel"
        static let voice = "voiceIdentifier"
        static let rate = "speechRate"
        static let aids = "trainingAids"
        static let arrows = "coachArrows"
        static let notation = "teachNotation"
        static let lastMove = "highlightLastMove"
        static let sounds = "soundEffects"
        static let rating = "rateMoves"
        static let adaptive = "adaptiveOpponent"
        static let adaptiveRating = "adaptiveRating"
        static let chessCom = "chessComUsername"
        static let evaluation = "showEvaluation"
        static let soundVolume = "soundVolume"
        static let chessSet = "chessSet"
        static let openToPlan = "openToPlan"
        static let boardScale = "boardScale"
        static let boardTilt = "boardTilt"
        static let realtime = "useRealtimeVoice"
        static let realtimeVoice = "realtimeVoiceName"
        static let realtimeModel = "realtimeModel"
        static let claudeChoosesMoves = "claudeChoosesMoves"
        static let claudeEndpoint = "claudeEndpoint"
        static let claudeReadsWithOpenAIVoice = "claudeReadsWithOpenAIVoice"
        static let geminiVoice = "geminiVoiceName"
        static let coachVoiceStyle = "coachVoiceStyle"
        static let coachStyle = "coachStyle"
        static let thinkAloud = "thinkAloud"
        static let onboarded = "onboardingDone"
        static let developerTools = "developerTools"
        static let focusCategory = "focusCategory"
    }

    private let defaults = UserDefaults.standard

    var opponentElo: Int { didSet { defaults.set(opponentElo, forKey: Keys.opponentElo) } }
    var opponentFullStrength: Bool { didSet { defaults.set(opponentFullStrength, forKey: Keys.fullStrength) } }
    var sidePreference: SidePreference { didSet { defaults.set(sidePreference.rawValue, forKey: Keys.side) } }
    var verbosity: Verbosity { didSet { defaults.set(verbosity.rawValue, forKey: Keys.verbosity) } }
    var brain: BrainChoice { didSet { defaults.set(brain.rawValue, forKey: Keys.brain) } }
    var claudeModel: String { didSet { defaults.set(claudeModel, forKey: Keys.claudeModel) } }
    var voiceIdentifier: String? { didSet { defaults.set(voiceIdentifier, forKey: Keys.voice) } }
    var speechRate: Float { didSet { defaults.set(speechRate, forKey: Keys.rate) } }
    /// Legal-move dots while holding a piece. Off by default, because real boards have none.
    var trainingAids: Bool { didSet { defaults.set(trainingAids, forKey: Keys.aids) } }
    /// Arrows for the lines the coach talks about.
    var coachArrows: Bool { didSet { defaults.set(coachArrows, forKey: Keys.arrows) } }
    /// Coordinates on the board, square names while holding a piece, and a coach that names squares.
    var teachNotation: Bool { didSet { defaults.set(teachNotation, forKey: Keys.notation) } }
    /// Tints the two squares of the last move.
    var highlightLastMove: Bool { didSet { defaults.set(highlightLastMove, forKey: Keys.lastMove) } }
    /// Sounds for pieces landing, captures, check and the end of the game.
    var soundEffects: Bool { didSet { defaults.set(soundEffects, forKey: Keys.sounds) } }
    var chessSet: ChessSetStyle { didSet { defaults.set(chessSet.rawValue, forKey: Keys.chessSet) } }
    /// Whether the board opens on the most useful lesson or practice game instead of a free game.
    var openToPlan: Bool { didSet { defaults.set(openToPlan, forKey: Keys.openToPlan) } }
    /// The board's size relative to a real tournament board, and how far it tilts toward the player, in degrees.
    var boardScale: Double { didSet { defaults.set(boardScale, forKey: Keys.boardScale) } }
    var boardTilt: Double { didSet { defaults.set(boardTilt, forKey: Keys.boardTilt) } }
    /// Shows how each of the player's moves compares with Stockfish's top choices.
    var rateMoves: Bool { didSet { defaults.set(rateMoves, forKey: Keys.rating) } }
    /// The opponent's strength follows the player's results instead of a fixed rating.
    var adaptiveOpponent: Bool { didSet { defaults.set(adaptiveOpponent, forKey: Keys.adaptive) } }
    /// The opponent rating used when the opponent adapts.
    var adaptiveRating: Int { didSet { defaults.set(adaptiveRating, forKey: Keys.adaptiveRating) } }
    var chessComUsername: String { didSet { defaults.set(chessComUsername, forKey: Keys.chessCom) } }
    /// The bar beside the board that shows who is winning.
    var showEvaluation: Bool { didSet { defaults.set(showEvaluation, forKey: Keys.evaluation) } }
    /// Sound effects volume from 0 to 1.
    var soundVolume: Double { didSet { defaults.set(soundVolume, forKey: Keys.soundVolume) } }
    /// The coach speaks through OpenAI's Realtime API when a key is saved, instead of the system voice.
    var useRealtimeVoice: Bool { didSet { defaults.set(useRealtimeVoice, forKey: Keys.realtime) } }
    var realtimeVoiceName: String { didSet { defaults.set(realtimeVoiceName, forKey: Keys.realtimeVoice) } }
    var realtimeModel: String { didSet { defaults.set(realtimeModel, forKey: Keys.realtimeModel) } }
    /// Claude picks the coach's moves from Stockfish's candidates and says why, instead of the engine choosing alone.
    var claudeChoosesMoves: Bool { didSet { defaults.set(claudeChoosesMoves, forKey: Keys.claudeChoosesMoves) } }
    /// The live voice runs only when it is turned on and Claude isn't the coach: with Claude, Claude writes every
    /// word and the system voice speaks it.
    var liveVoiceActive: Bool { useRealtimeVoice && !claudeChoosesMoves }
    /// Who coaches, as one choice: it is stored as the two switches above, which the rest of the app reads.
    var coachMode: CoachMode {
        get { claudeChoosesMoves ? .claude : useRealtimeVoice ? .live : .builtIn }
        set {
            claudeChoosesMoves = newValue == .claude
            if newValue != .claude { useRealtimeVoice = newValue == .live }
        }
    }
    /// With Claude as the coach, its words are read by OpenAI's text-to-speech voice instead of the system voice.
    var claudeReadsWithOpenAIVoice: Bool { didSet { defaults.set(claudeReadsWithOpenAIVoice, forKey: Keys.claudeReadsWithOpenAIVoice) } }
    /// The Gemini voice that reads the coach's lines when a Gemini key is saved.
    var geminiVoiceName: String { didSet { defaults.set(geminiVoiceName, forKey: Keys.geminiVoice) } }
    /// How the OpenAI reading voice talks, in the player's words; empty means the calm old coach.
    var coachVoiceStyle: String { didSet { defaults.set(coachVoiceStyle, forKey: Keys.coachVoiceStyle) } }
    /// Where Claude's Messages API is reached: Anthropic's API, or a gateway that speaks the same API.
    var claudeEndpoint: String { didSet { defaults.set(claudeEndpoint, forKey: Keys.claudeEndpoint) } }
    var coachStyle: PromptBuilder.CoachStyle { didSet { defaults.set(coachStyle.rawValue, forKey: Keys.coachStyle) } }
    var thinkAloud: ThinkAloud { didSet { defaults.set(thinkAloud.rawValue, forKey: Keys.thinkAloud) } }
    /// The kind of lesson the player chose to work on in the welcome, brought forward in the course; empty for none.
    var focusCategory: String { didSet { defaults.set(focusCategory, forKey: Keys.focusCategory) } }
    /// Whether the coach has welcomed the player and asked about chess.com.
    var onboarded: Bool { didSet { defaults.set(onboarded, forKey: Keys.onboarded) } }
    /// The developer's tools: the Report button, daily lessons from GitHub, and raw model and endpoint settings.
    var developerTools: Bool {
        didSet {
            defaults.set(developerTools, forKey: Keys.developerTools)
            GameLog.isEnabled = developerTools
        }
    }
    static let realtimeVoices = ["echo", "cedar", "ash", "ballad", "verse", "alloy", "marin", "coral", "sage", "shimmer"]
    /// Voices for reading Claude's words: the live voices plus those only the text-to-speech model has.
    static let readingVoices = ["echo", "cedar", "onyx", "fable", "ash", "ballad", "verse", "alloy", "marin", "nova", "coral", "sage", "shimmer"]

    static func voiceDescription(_ voice: String) -> String {
        switch voice {
        case "cedar": "Cedar · deep, older male"
        case "onyx": "Onyx · deep male, reading only"
        case "fable": "Fable · British storyteller, reading only"
        case "nova": "Nova · bright female, reading only"
        case "ash": "Ash · male"
        case "ballad": "Ballad · male, British"
        case "echo": "Echo · male, the default"
        case "verse": "Verse · male"
        case "alloy": "Alloy · neutral"
        case "marin": "Marin · female"
        case "coral": "Coral · female"
        case "sage": "Sage · female"
        case "shimmer": "Shimmer · female"
        default: voice.capitalized
        }
    }

    init() {
        // Decided once, on the first launch of this version: an install from before the welcome existed keeps its
        // old behavior and gets the developer's tools; a new install gets neither. The decision is stored, so it
        // never changes on later launches.
        let decided = defaults.object(forKey: Keys.developerTools) != nil
        let returning = !decided && (defaults.bool(forKey: "grandmasterVoiceSet") || defaults.object(forKey: Keys.chessCom) != nil)
        let storedElo = defaults.integer(forKey: Keys.opponentElo)
        opponentElo = Self.eloRange.contains(storedElo) ? storedElo : 1000
        opponentFullStrength = defaults.bool(forKey: Keys.fullStrength)
        // Games start on a random side unless the player picks one; earlier versions defaulted to white.
        if defaults.bool(forKey: "randomSideSet") {
            sidePreference = SidePreference(rawValue: defaults.string(forKey: Keys.side) ?? "") ?? .random
        } else {
            sidePreference = .random
            defaults.set(SidePreference.random.rawValue, forKey: Keys.side)
            defaults.set(true, forKey: "randomSideSet")
        }
        verbosity = Verbosity(rawValue: defaults.string(forKey: Keys.verbosity) ?? "") ?? .normal
        brain = BrainChoice(rawValue: defaults.string(forKey: Keys.brain) ?? "") ?? .automatic
        claudeModel = defaults.string(forKey: Keys.claudeModel) ?? Self.defaultClaudeModel
        voiceIdentifier = defaults.string(forKey: Keys.voice)
        let storedRate = defaults.float(forKey: Keys.rate)
        speechRate = storedRate > 0 ? storedRate : 0.5
        trainingAids = defaults.bool(forKey: Keys.aids)
        coachArrows = defaults.object(forKey: Keys.arrows) as? Bool ?? true
        teachNotation = defaults.object(forKey: Keys.notation) as? Bool ?? true
        highlightLastMove = defaults.object(forKey: Keys.lastMove) as? Bool ?? true
        soundEffects = defaults.object(forKey: Keys.sounds) as? Bool ?? true
        rateMoves = defaults.object(forKey: Keys.rating) as? Bool ?? true
        adaptiveOpponent = defaults.object(forKey: Keys.adaptive) as? Bool ?? true
        let storedAdaptive = defaults.integer(forKey: Keys.adaptiveRating)
        adaptiveRating = storedAdaptive >= 400 ? storedAdaptive : Self.beginnerRating
        let username = defaults.string(forKey: Keys.chessCom) ?? ""
        chessComUsername = username
        onboarded = defaults.object(forKey: Keys.onboarded) as? Bool ?? (returning && !username.isEmpty)
        developerTools = defaults.object(forKey: Keys.developerTools) as? Bool ?? returning
        showEvaluation = defaults.object(forKey: Keys.evaluation) as? Bool ?? true
        soundVolume = defaults.object(forKey: Keys.soundVolume) as? Double ?? 0.7
        chessSet = ChessSetStyle(rawValue: defaults.string(forKey: Keys.chessSet) ?? "") ?? .marble
        openToPlan = defaults.object(forKey: Keys.openToPlan) as? Bool ?? true
        boardScale = defaults.object(forKey: Keys.boardScale) as? Double ?? 1.0
        boardTilt = defaults.object(forKey: Keys.boardTilt) as? Double ?? 0
        // The live voice needs the player's own OpenAI key, so a new player starts with the built-in coach.
        useRealtimeVoice = defaults.object(forKey: Keys.realtime) as? Bool ?? returning

        if defaults.bool(forKey: "grandmasterVoiceSet") {
            realtimeVoiceName = defaults.string(forKey: Keys.realtimeVoice) ?? "echo"
        } else {
            realtimeVoiceName = "echo"
            defaults.set("echo", forKey: Keys.realtimeVoice)
            defaults.set(true, forKey: "grandmasterVoiceSet")
        }
        // The mini model costs about a third as much and handles the coach's tools well.
        if defaults.bool(forKey: "realtimeMiniSet") {
            realtimeModel = defaults.string(forKey: Keys.realtimeModel) ?? RealtimeModels.mini
        } else {
            realtimeModel = RealtimeModels.mini
            defaults.set(RealtimeModels.mini, forKey: Keys.realtimeModel)
            defaults.set(true, forKey: "realtimeMiniSet")
        }
        claudeChoosesMoves = defaults.bool(forKey: Keys.claudeChoosesMoves)
        claudeReadsWithOpenAIVoice = defaults.object(forKey: Keys.claudeReadsWithOpenAIVoice) as? Bool ?? true
        coachVoiceStyle = defaults.string(forKey: Keys.coachVoiceStyle) ?? ""
        geminiVoiceName = defaults.string(forKey: Keys.geminiVoice) ?? GeminiSpeech.defaultVoice
        focusCategory = defaults.string(forKey: Keys.focusCategory) ?? ""
        claudeEndpoint = defaults.string(forKey: Keys.claudeEndpoint) ?? ClaudeClient.defaultEndpoint
        coachStyle = PromptBuilder.CoachStyle(rawValue: defaults.string(forKey: Keys.coachStyle) ?? "") ?? .grandmaster
        thinkAloud = ThinkAloud(rawValue: defaults.string(forKey: Keys.thinkAloud) ?? "") ?? .importantMoves
        GameLog.isEnabled = developerTools
        if !decided {
            defaults.set(developerTools, forKey: Keys.developerTools)
            defaults.set(onboarded, forKey: Keys.onboarded)
            defaults.set(useRealtimeVoice, forKey: Keys.realtime)
        }
    }
}

/// Stores secrets in the keychain, or in a data-protected file when the keychain is unavailable.
/// Ad hoc ("Sign to Run Locally") builds have no keychain entitlement, so the file is the fallback there.
enum KeychainStore {
    static let service = "com.emanuelapple.RealChess"
    static let anthropicAccount = "anthropic-api-key"
    /// A bearer token for a gateway in front of the Messages API, used instead of an Anthropic API key.
    static let claudeGatewayAccount = "claude-gateway-token"
    static let openAIAccount = "openai-api-key"
    static let geminiAccount = "gemini-api-key"

    static var hasGeminiKey: Bool { read(geminiAccount) != nil }

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let value = String(data: data, encoding: .utf8), !value.isEmpty {
            return value
        }
        return ProtectedFileStore.read(account)
    }

    @discardableResult
    static func save(_ value: String, for account: String) -> Bool {
        guard !value.isEmpty else { return false }
        delete(account)
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data(value.utf8),
        ]
        if SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess {
            return true
        }
        return ProtectedFileStore.save(value, for: account)
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        ProtectedFileStore.delete(account)
    }
}

/// A secret in Application Support, encrypted by data protection whenever the device is locked.
enum ProtectedFileStore {
    private static func url(for account: String) -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RealChess", isDirectory: true)
            .appendingPathComponent("\(account).secret")
    }

    static func read(_ account: String) -> String? {
        guard let url = url(for: account), let data = try? Data(contentsOf: url),
              let value = String(data: data, encoding: .utf8), !value.isEmpty
        else { return nil }
        return value
    }

    static func save(_ value: String, for account: String) -> Bool {
        guard let url = url(for: account) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            return true
        } catch {
            return false
        }
    }

    static func delete(_ account: String) {
        guard let url = url(for: account) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Persists the student profile as JSON in Application Support.
@MainActor
final class ProfileStore {
    private(set) var profile: StudentProfile
    private let url: URL?

    init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RealChess", isDirectory: true)
        url = directory?.appendingPathComponent("profile.json")
        if let url, let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(StudentProfile.self, from: data) {
            profile = stored
        } else {
            profile = StudentProfile()
        }
    }

    func update(_ change: (inout StudentProfile) -> Void) {
        change(&profile)
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(profile).write(to: url, options: .atomic)
    }
}

/// The live voice models the app offers: the standard one and the stronger, more expensive one.
enum RealtimeModels {
    static let mini = "gpt-realtime-2.1-mini"
    static let full = "gpt-realtime-2.1"
}
