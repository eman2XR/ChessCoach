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

There are two project specs:

- `project.yml` is the shareable app. It has no Apple-internal code: the coach is the built-in one, with the
  optional live voice (the player's own OpenAI key) and Claude (the player's own Anthropic key).
- `project.internal.yml` adds GenAIBridge, which reaches Claude through Floodgate with AppleConnect. It needs
  the frameworks in `build/vendor/genai-bridge-2.7.0` and must never be part of a build shared with others.

```sh
xcodegen generate                                   # shareable
xcodegen generate --spec project.internal.yml       # the developer's own build, with GenAIBridge
xcodebuild -project RealChess.xcodeproj -scheme RealChess \
  -destination 'generic/platform=visionOS' -derivedDataPath build/DerivedData build
devicectl device install app --device <device id> build/DerivedData/Build/Products/Debug-xros/RealChess.app
devicectl device process launch --device <device id> com.emanuelapple.RealChess
```

`devicectl` lives in `/Applications/Xcode.app/Contents/Developer/usr/bin/`. Signing is Sign to Run Locally
(ad hoc, `AD_HOC_CODE_SIGNING_ALLOWED = YES`).

## Build and run on iPhone

The `RealChessPhone` target is the same app for iPhone (files in `RealChessPhone/`): the board fills the screen,
the coach's portrait and latest line run across the top, and the buttons stand in a column or a row. It builds with
Xcode4, which has the iOS SDK, and is signed by the developer's Personal Team, so an install lasts seven days.

```sh
DEVELOPER_DIR=/Applications/Xcode4.app/Contents/Developer xcodebuild -project RealChess.xcodeproj \
  -scheme RealChessPhone -destination 'generic/platform=iOS' -derivedDataPath build/phone \
  -allowProvisioningUpdates build
devicectl device install app --device <device id> build/phone/Build/Products/Debug-iphoneos/RealChess.app
```

Use Xcode4's `devicectl` for the phone. Without Claude, a saved Gemini key gives the coach Gemini's words, a
Gemini Live voice and spoken questions through Gemini Live; without either, the built-in coach and the system voice.

The app uses no Swift packages: the installed visionOS Xcode has no macOS SDK, which SwiftPM needs to compile
package manifests. ChessKit and CoachCore build as framework targets, and ChessKitEngine is vendored.

On its first launch the coach welcomes the player and asks for a chess.com username, or starts them at the
beginner level (an opponent of about 600 that adjusts after every game). Settings, About, Start over clears a
player's data so the app can be handed to someone new. Installs from before the welcome existed keep their
settings and get Developer tools (the Report button, model and endpoint fields, daily lessons from GitHub, the
game log); new installs don't.

Shipping notes that aren't code: see [docs/SHIPPING.md](docs/SHIPPING.md).

## Walking through the app in the simulator

`tools/sim/drive.py` plays the app the way a person would: a UI test (`RealChessUITests/DriverTests`) taps real
buttons in the main window, and a simulator-only bridge in the app (`SimulatorBridge.swift`, compiled only into
simulator debug builds) plays chess moves, presses the coach panel's buttons and fills in the username field,
which simulator taps can't reach inside the board's volume. It also writes the game state as text.

```sh
xcodebuild build-for-testing -project RealChess.xcodeproj -scheme RealChess \
  -destination 'platform=visionOS Simulator,id=<simulator id>' -derivedDataPath build/DerivedDataSim
python3 -I tools/sim/drive.py reset --fresh
xcodebuild test-without-building -project RealChess.xcodeproj -scheme RealChess \
  -destination 'platform=visionOS Simulator,id=<simulator id>' -derivedDataPath build/DerivedDataSim \
  -only-testing:RealChessUITests/DriverTests/testDrive > build/sim/driver.log 2>&1 &
python3 -I tools/sim/drive.py ready
python3 -I tools/sim/drive.py tap "No chess.com? Start as a beginner"
python3 -I tools/sim/drive.py move e2e4
python3 -I tools/sim/drive.py shot first-move
```

Run the `test-without-building` step directly; started through another process, the test runner can't reach
`testmanagerd` under the command sandbox. Other commands: `tree` (what's on screen), `scroll` (the main window's list;
swipes don't reach it while the board is in front of it), `state`, and test hooks that end the current game
(`finish win|loss|draw`), award a rating milestone (`milestone 1200`) or start the next tournament round
(`tap "Play the next tournament round"`).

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
