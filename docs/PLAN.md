# Real Chess: plan

A visionOS chess trainer that prepares you for over-the-board play. You sit at your
real table, a regulation set appears on it at true size, you move the pieces with your
hands, and a strong coach talks you through the game.

## 1. What "realistic" means here

| Real tournament play | Real Chess |
| --- | --- |
| Staunton set, king 9.5 cm, squares 5 to 6 cm | Poly Haven marble Staunton set (CC0): king 9.50 cm, pawn 5.37 cm with a 2.89 cm base, squares 5.79 cm |
| Board on a table in front of you | Board in a true-scale, gravity-aligned volume that you move onto your table by its window bar; the board sits on the volume floor near the front face, the coach panel stands behind it |
| You pick pieces up and set them down | Direct pinch-and-drag on each piece; it snaps to the nearest square on release, or returns if the move is illegal |
| No highlights, no arrows | Training aids (legal-move dots, last-move highlight, coach arrows) are off by default and can be switched on |
| Opponent moves a piece by hand | Opponent's pieces lift, travel and settle; captured pieces go beside the board |
| Touch-move, clock, writing moves | Planned: optional touch-move rule, chess clock you tap, spoken notation practice |

## 2. Architecture

```
RealChess (visionOS app)                         CoachCore (Swift package, tested on macOS)
-----------------------------------------         ------------------------------------------
Board volume: board, pieces, gestures             Snapshot: board model, attacks, applying moves
Main window: setup, settings, transcript          TacticsDetector: forks, pins, skewers, hanging pieces,
GameSession: rules via ChessKit                       discovered attacks, checks, promotions
EngineService: Stockfish 17 via ChessKitEngine    LineStoryteller: explains an engine line in facts
AnalysisCoordinator: before/after/threat search   MoveClassifier: win-probability loss -> quality
CoachSession: policy -> brain -> verify -> voice  FeatureExtractor: phase, development, king safety,
  brains: Claude, on-device, templates               pawn structure, open files, endgame type
  voice: Premium system voice (now),              OpeningBook: 3,870 named openings (lichess, CC0)
         OpenAI TTS or Realtime (later)           KnowledgeBase: opening ideas, principles, motif and
Listener: SpeechAnalyzer push-to-talk                 endgame guides, over-the-board habits
                                                  StudentProfile: recurring weaknesses across games
                                                  MomentBuilder, CoachPolicy, TemplateCoach, ReplyVerifier
```

The rule that holds everything together: the engine decides what is true, CoachCore turns
that into facts, and the language model only phrases those facts. Every move the model
mentions is checked against the facts before it is spoken; if the check fails, the
template coach speaks instead.

## 3. What the coach knows besides the moves

| Area | Source | How it reaches the coach |
| --- | --- | --- |
| Opening names | lichess chess-openings, 3,870 lines, matched by position so transpositions work | Named when you enter a new opening; "book move" moves are never criticised |
| Opening ideas | Curated notes for the main families: plans for both sides, typical mistakes, traps | Attached while the game is in that opening |
| Tactics | Detected on the board for the best line, your move and the opponent's threat | Named motif plus a "how to spot it" tip |
| Strategy | Development, castling, king shelter, pawn structure (doubled, isolated, passed), open files, bishop pair | Principles attached when the position calls for them |
| Endgames | Endgame type (king and pawn, rook, minor piece, queen, opposite bishops) | Key ideas: opposition, rule of the square, active king, rook behind the passed pawn, Lucena, Philidor |
| Thinking habits | Checks, captures, threats; blunder check before you let go; time use | Reminders tied to the mistakes you actually make |
| You | StudentProfile: mistake themes by phase across games | The coach brings up recurring themes |

### When the coach speaks

| Moment | Quiet | Normal | Chatty |
| --- | --- | --- | --- |
| Your blunder or mistake | yes | yes | yes |
| Your inaccuracy | no | yes | yes |
| You found the only good move | no | yes | yes |
| New named opening | no | yes | yes |
| Opponent threatens something serious | blunder-level only | yes | yes |
| A tactic is available to you | no | nudge (no move given) | nudge |
| Hint request | idea, then piece, then move | same | same |

## 4. Voice

- Now: `AVSpeechSynthesizer` with the best installed voice. Apps cannot use Siri's own voices
  (the public SDK exposes Default, Enhanced and Premium quality plus Personal Voice), so the
  app picks a Premium voice and asks you to download one if none is installed
  (Settings > Accessibility > Spoken Content > Voices).
- Questions: hold the Ask button, speak, release. `SpeechAnalyzer` transcribes on device.
- Later: a cloud voice (`gpt-4o-mini-tts`) as a drop-in `CoachVoice`, then OpenAI Realtime.

### Path to realtime voice

1. Everything the coach knows is already a `CoachMoment` (JSON). A realtime session receives
   the same moments as conversation items, so it knows exactly what the pipeline knows.
2. The coach's abilities are defined once as tools (`CoachTools`): analyze the position,
   evaluate a move you ask about, give a hint at a level, show a line on the board. The
   pipeline calls them in code; a realtime session exposes them as function tools.
3. `CoachConversation` is the seam: today `PipelineConversation` (listener, brain, verifier,
   voice); later `RealtimeConversation` (WebRTC to the Realtime API, audio in and out).
   The UI only talks to the protocol.
4. Before shipping it: ephemeral client tokens minted by a small server, so no OpenAI key
   lives in the app.

Trade-off to keep in mind: speech-to-speech streams audio as it is generated, so it cannot be
verified before you hear it. The plan keeps the verified pipeline for move commentary and uses
realtime for free conversation, unless testing shows the realtime model stays accurate.

## 5. Language model

- Claude (`claude-opus-5-5`) through the Messages API when an API key is set in Settings
  (stored in the Keychain). Effort `low` for short replies, structured JSON output, and the
  server-side refusal fallback enabled. Swift has no official Anthropic SDK, so the app uses
  plain HTTPS.
- Apple's on-device model (FoundationModels) when there is no key or no network.
- Template coach as the last resort and as the safety net when verification fails.

## 6. Milestones

1. Foundation (this pass): project, CoachCore with tests, true-scale board on your table,
   hand moves, Stockfish opponent with adjustable strength, analysis, coach with voice and
   push-to-talk questions.
2. Over-the-board habits: chess clock, touch-move option, pre-release blunder warning while
   you still hold a piece (all legal moves pre-scored at the start of your turn), wood-clack
   sounds, coach voice placed across the table with spatial audio.
3. Review: post-game summary of key moments, replay on the board, PGN export, training
   positions built from your recurring mistakes.
4. Voice upgrade: `gpt-4o-mini-tts` voice, then `RealtimeConversation`.
5. Polish: wooden tournament set option, scoresheet, opponent persona and pacing, Maia-style
   human opponent at your level.

## 7. Third-party assets and code

See THIRD_PARTY_NOTICES.md. Stockfish is GPLv3, which matters only if the app is distributed.
