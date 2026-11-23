# Third-party notices

| Component | Source | License | Notes |
| --- | --- | --- | --- |
| Chess Set (3D model and textures) | Riley Queen, [Poly Haven](https://polyhaven.com/a/chess_set) | CC0 | Processed by `tools/blender/process_chess_set.py` into `RealChess/Resources/ChessSet` |
| Classic wooden chess set (3D model and textures) | Numbian, [Sketchfab](https://sketchfab.com/3d-models/none-c0d84a2d451a42709e19ce415f928140) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | Processed by `tools/blender/process_wood_set.py` and `tools/textures/make_wood_set.py` (scaled, re-oriented, normals fixed, piece textures rebuilt from the board photo, satin finish) into `RealChess/Resources/ChessSet/WoodSet.usdz` and `Textures/woodset_*` |
| Puzzles | [Lichess puzzle database](https://database.lichess.org/#puzzles) | CC0 | Selected by `tools/puzzles/build_bank.py` into `puzzles.json` and the curriculum examples |
| chess-openings | [lichess-org/chess-openings](https://github.com/lichess-org/chess-openings) | CC0 | `Packages/CoachCore/Sources/CoachCore/Resources/Openings`; license text in `Packages/CoachCore/ThirdParty/chess-openings-COPYING.txt` |
| ChessKit | [chesskit-app/chesskit-swift](https://github.com/chesskit-app/chesskit-swift) | MIT | Vendored in `Packages/CoachCore/Sources/ChessKit`; license in `Packages/CoachCore/ThirdParty/ChessKit-LICENSE` |
| ChessKitEngine | [chesskit-app/chesskit-engine](https://github.com/chesskit-app/chesskit-engine) | MIT | Vendored in `Vendor/ChessKitEngine`; trimmed to Stockfish only and compiled into the app |
| Stockfish 17 | [chesskit-app/Stockfish](https://github.com/chesskit-app/Stockfish), a fork of [official-stockfish/Stockfish](https://github.com/official-stockfish/Stockfish) | GPL-3.0 | `Vendor/ChessKitEngine/Stockfish`; license in `Copying.txt` |
| Stockfish NNUE networks | [official-stockfish/networks](https://github.com/official-stockfish/networks) | Distributed with Stockfish | `nn-1111cefa1111.nnue`, `nn-37f18f62d772.nnue` in `RealChess/Resources/Engine` |

Stockfish is GPL-3.0. Building and running the app for yourself is unaffected; distributing it means the
whole app falls under the GPL's terms.
