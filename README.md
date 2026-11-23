# Real Chess

A visionOS chess trainer: a regulation set at true size in a volume you set on your table, pieces you move
by hand, a Stockfish opponent and a spoken coach. Design and roadmap: [docs/PLAN.md](docs/PLAN.md).

This repository also holds the training data: [progress](progress.md) and `data/` (written by `tools/sync/sync.py`),
the daily lessons in `lessons/` (published by `tools/daily/daily.py`, read by the app), and the training plan and
coach feedback issues filed from the headset.

## Layout

| Path | What it is |
| --- | --- |
| `RealChess/` | The app: board volume, coach, voice, settings |
| `Packages/CoachCore/` | Chess knowledge and coaching logic, a Swift package with tests (also built as a framework by the app) |
| `Vendor/ChessKitEngine/` | Stockfish 17 and the messenger that runs it in-process |
| `tools/blender/` | Scripts that turn the Poly Haven marble set and Numbian's wooden set into `RealChess/Resources/ChessSet` |
| `tools/textures/`, `tools/audio/` | Texture and sound effect generators |
| `tools/puzzles/` | Picks puzzles from the Lichess database for the curriculum and the puzzle bank |
| `tools/daily/` | The daily lesson pipeline and the playbook the morning run follows |
| `tools/sync/` | Copies games and reports from the headset and updates the progress page and issues |
| `lessons/`, `data/`, `progress.md` | Training data, written by the tools |
| `project.yml` | XcodeGen spec; `RealChess.xcodeproj` is generated from it |

## Build and run on the headset

```sh
xcodegen generate
xcodebuild -project RealChess.xcodeproj -scheme RealChess \
  -destination 'id=<device id>' -derivedDataPath build/DerivedData build
devicectl device install app --device <device id> build/DerivedData/Build/Products/Debug-xros/RealChess.app
devicectl device process launch --device <device id> com.emanuelapple.RealChess
```

`devicectl` lives in `/Applications/Xcode.app/Contents/Developer/usr/bin/`. Signing is Sign to Run Locally
(ad hoc, `AD_HOC_CODE_SIGNING_ALLOWED = YES`).

The app uses no Swift packages: the installed visionOS Xcode has no macOS SDK, which SwiftPM needs to compile
package manifests. ChessKit and CoachCore build as framework targets, and ChessKitEngine is vendored.

## Simulator screenshots

Launch options set up a position without playing it, so the board can be checked in a screenshot:

```sh
SIMCTL=/Applications/Xcode.app/Contents/Developer/usr/bin/simctl
$SIMCTL launch <simulator id> com.emanuelapple.RealChess -RealChessOpenBoard YES \
  -RealChessDemoMoves "e2e4 e7e5 d2d4 b8c6" -RealChessDemoPickup d4e5
$SIMCTL io <simulator id> screenshot board.png
```

- `RealChessOpenBoard`: opens the board volume alone, without the settings window.
- `RealChessDemoMoves`: moves to play at the start, in engine notation.
- `RealChessDemoPickup`: shows the square names for a held piece; `d4e5` holds the d4 pawn over e5.
- `RealChessDemoReplay`: replays the last move four seconds after the setup.
- `RealChessDemoPlayerMove`: plays one move for you through the normal flow (rating, sounds, engine reply).
- `RealChessDemoImport`: imports this many recent chess.com games at launch (uses the username in Settings).
- `RealChessDemoLesson`: starts the open lesson at this index once the import finishes.

## Lessons from your games

The app downloads recent games from chess.com's public API, reviews every move with Stockfish on the device
(`GameReviewer`), and builds lessons (`LessonBuilder`): drills from real mistakes, an opening repair for the line
where you slip earliest, and a practice game themed on your most common mistake. Games played in the app are saved
with think times and feed the same lessons. To review games on the Mac:

```sh
cd Packages/CoachCore
DEVELOPER_DIR=/Applications/Xcode4.app/Contents/Developer swift run -c release CoachLab \
  --review-pgn games.pgn --user eman2xr --limit 15
```

## Tests

```sh
cd Packages/CoachCore
DEVELOPER_DIR=/Applications/Xcode4.app/Contents/Developer swift test
```

## Regenerating assets

- Chess set: download the Poly Haven `chess_set` glTF, then
  `Blender -b --factory-startup --disable-autoexec --python tools/blender/process_chess_set.py -- <chess_set.gltf> RealChess/Resources/ChessSet`
- Opening index: `swift run -c release OpeningIndexTool Sources/CoachCore/Resources/Openings/index.json` in `Packages/CoachCore`
- Engine networks: `nn-1111cefa1111.nnue` and `nn-37f18f62d772.nnue` from github.com/official-stockfish/networks into `RealChess/Resources/Engine`

## Progress and feedback on GitHub

`python3 -I tools/sync/sync.py` copies the game library and coach reports off the headset (Wi-Fi or cable), then
updates the private repo `eman2XR/ChessCoach`: `progress.md` with trends, one issue per report tapped on the headset
(label `coach-feedback`), and the `Training plan` issue. Use `--no-device` to reuse the last copy, `--dry-run` to
preview. On the headset, tap Report on the coach panel to flag a moment, or hold it and say what was wrong.

## Curriculum

`Packages/CoachCore/Sources/CoachCore/Resources/Knowledge/curriculum.json` holds the built-in lessons: checkmate
patterns, tactics, endgames and strategy, each with a rating range. Every position is checked with Stockfish:

```sh
cd Packages/CoachCore
DEVELOPER_DIR=/Applications/Xcode4.app/Contents/Developer swift run -c release CoachLab --verify-curriculum
```

A lesson fails when its position is illegal, an answer isn't legal, a mate puzzle isn't a forced mate in the stated
number of moves, an answer isn't among the engine's good moves, or a non-mate lesson has a quick mate it doesn't
teach. In the app, mate puzzles accept any mate, and other puzzles accept any move about as good as the answer.

## Live conversation

With an OpenAI key saved, the coach talks through OpenAI's Realtime API (`RealChess/Voice/RealtimeConversation.swift`).
It plays the opponent, thinks out loud before important moves, and checks facts with Stockfish through tools
(`AppModel.conversationTools`). `tools/realtime/probe.py` tests the session setup and instructions from the Mac:

```sh
OPENAI_API_KEY=... python3 -I tools/realtime/probe.py gpt-realtime-2.1 build/lab/grandmaster-instructions.txt "question"
```
