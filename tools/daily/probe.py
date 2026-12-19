"""Looks at positions with Stockfish, for checking lessons and answers by hand.

    build/puzzle-venv/bin/python -I tools/daily/probe.py "$PWD" '[{"label": "...", "fen": "...", "try": ["Nf3"], "multipv": 3}]'

Each spec gives a position as "fen" and/or "moves" (SAN from the start or from the FEN), prints Stockfish's best lines
for the side to move, and scores each move in "try" from that side's point of view.
"""
import json
import sys

import chess
import chess.engine

root = sys.argv[1]
specs = json.loads(sys.argv[2])
net = root + "/RealChess/Resources/Engine/"
engine = chess.engine.SimpleEngine.popen_uci(root + "/build/lab/stockfish")
engine.configure({"EvalFile": net + "nn-1111cefa1111.nnue", "EvalFileSmall": net + "nn-37f18f62d772.nnue",
                  "Threads": 6, "Hash": 256})


def fmt(score, pov):
    s = score.pov(pov)
    return f"mate {s.mate()}" if s.is_mate() else f"{s.score() / 100:+.2f}"


try:
    for spec in specs:
        board = chess.Board(spec["fen"]) if "fen" in spec else chess.Board()
        for san in spec.get("moves", "").split():
            board.push_san(san)
        pov = board.turn
        print(f"\n### {spec['label']}\n  FEN {board.fen()}  ({'White' if pov else 'Black'} to move)")
        limit = chess.engine.Limit(time=spec.get("time", 3))
        for info in engine.analyse(board, limit, multipv=spec.get("multipv", 4)):
            print(f"  top: {fmt(info['score'], pov):>8}  {board.variation_san(info['pv'][:8])}")
        for cand in spec.get("try", []):
            try:
                move = board.parse_san(cand)
            except ValueError:
                print(f"  try {cand:6} not a legal move here")
                continue
            info = engine.analyse(board, limit, root_moves=[move])
            print(f"  try {cand:6} {fmt(info['score'], pov):>8}  {board.variation_san(info['pv'][:8])}")
finally:
    engine.quit()
