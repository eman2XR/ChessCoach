"""Picks puzzles from the Lichess puzzle database (CC0) for the app: a bank grouped by the mistake themes the coach
tracks, and extra examples for the curriculum lessons.

Usage: build/puzzle-venv/bin/python -I tools/puzzles/build_bank.py build/lichess-download/lichess_db_puzzle.csv.zst
Writes Packages/CoachCore/Sources/CoachCore/Resources/Knowledge/puzzles.json and build/puzzles/curriculum_examples.json.
"""
import csv
import io
import json
import random
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

import chess

ROOT = Path(__file__).resolve().parents[2]
BANK_OUT = ROOT / "Packages/CoachCore/Sources/CoachCore/Resources/Knowledge/puzzles.json"
EXAMPLES_OUT = ROOT / "build/puzzles/curriculum_examples.json"
NAMES = {chess.PAWN: "pawn", chess.KNIGHT: "knight", chess.BISHOP: "bishop", chess.ROOK: "rook", chess.QUEEN: "queen", chess.KING: "king"}

# Mistake themes the coach records, and the Lichess themes that train them.
BANK_THEMES = {
    "hanging_piece": [{"hangingPiece"}],
    "missed_tactic": [{"fork"}, {"pin"}, {"skewer"}, {"discoveredAttack"}, {"doubleAttack"}],
    "allowed_tactic": [{"defensiveMove"}],
    "missed_threat": [{"defensiveMove"}],
    "missed_mate": [{"mateIn1"}, {"mateIn2"}],
    "allowed_mate": [{"defensiveMove", "mate"}, {"defensiveMove"}],
    "back_rank": [{"backRankMate"}],
    "endgame_technique": [{"pawnEndgame"}, {"rookEndgame"}],
    "undeveloped_pieces": [{"opening", "advantage"}],
    "early_queen": [{"opening", "advantage"}],
}
BANK_PER_THEME = 60


def words(board, move):
    piece = board.piece_at(move.from_square)
    name = NAMES[piece.piece_type].capitalize()
    to = chess.square_name(move.to_square)
    if board.is_castling(move):
        return "Castling"
    action = "takes on" if board.is_capture(move) else "to"
    text = f"{name} {action} {to}" if piece.piece_type != chess.PAWN or not board.is_capture(move) else f"Pawn takes on {to}"
    if move.promotion:
        text += f", becoming a {NAMES[move.promotion]}"
    return text


def attacked_targets(board, move):
    """Opponent pieces the moved piece attacks after the move, most valuable first."""
    after = board.copy()
    after.push(move)
    values = {chess.PAWN: 1, chess.KNIGHT: 3, chess.BISHOP: 3, chess.ROOK: 5, chess.QUEEN: 9, chess.KING: 100}
    targets = [(values[after.piece_at(s).piece_type], NAMES[after.piece_at(s).piece_type])
               for s in after.attacks(move.to_square) if after.piece_at(s) and after.piece_at(s).color != board.turn]
    return [name for _, name in sorted(targets, reverse=True)]


def lesson_specs():
    def mover_is(kind):
        return lambda b, m: b.piece_at(m.from_square).piece_type == kind

    def gives_check(b, m):
        return b.gives_check(m)

    def discovered_check(b, m):
        after = b.copy(); after.push(m)
        return after.is_check() and m.to_square not in after.checkers()

    def attacks_pinned(b, m):
        after = b.copy(); after.push(m)
        return any(after.piece_at(s) and after.piece_at(s).color == after.turn and after.is_pinned(after.turn, s)
                   for s in after.attacks(m.to_square))

    def damiano(b, m):
        after = b.copy(); after.push(m)
        king = after.king(after.turn)
        return (b.piece_at(m.from_square).piece_type == chess.QUEEN and chess.square_distance(king, m.to_square) == 1
                and any(after.piece_at(s) and after.piece_at(s).piece_type == chess.PAWN and after.piece_at(s).color == b.turn
                        for s in after.attackers(b.turn, m.to_square)))

    def epaulette(b, m):
        after = b.copy(); after.push(m)
        king = after.king(after.turn)
        file, rank = chess.square_file(king), chess.square_rank(king)
        if file in (0, 7):
            return False
        sides = [after.piece_at(chess.square(file + d, rank)) for d in (-1, 1)]
        return all(p and p.color == after.turn and p.piece_type == chess.ROOK for p in sides) and \
            b.piece_at(m.from_square).piece_type == chess.QUEEN

    def two_rooks_only(b, m):
        mine = [p.piece_type for p in b.piece_map().values() if p.color == b.turn and p.piece_type != chess.KING]
        return mine.count(chess.ROOK) == 2 and not any(t in mine for t in (chess.QUEEN, chess.BISHOP, chess.KNIGHT)) \
            and b.piece_at(m.from_square).piece_type == chess.ROOK

    def first_is_capture(b, m):
        return b.is_capture(m)

    def queen_first(b, m):
        return b.piece_at(m.from_square).piece_type == chess.QUEEN

    return {
        "back-rank-1": ({"backRankMate", "mateIn1"}, None, 1,
                        lambda w, t: f"{w} checks along the back row, and the king's own pawns block every escape."),
        "ladder-mate": ({"mateIn1"}, two_rooks_only, 1,
                        lambda w, t: f"{w}: one rook holds the row in front of the king and the other checks on the edge."),
        "smothered-1": ({"smotheredMate", "mateIn1"}, None, 1,
                        lambda w, t: f"{w}: the king is boxed in by its own pieces, and nothing can block a knight check."),
        "smothered-2": ({"smotheredMate", "mateIn2"}, None, 2,
                        lambda w, t: f"{w} forces a piece onto the king's last free square, and then the knight mates."),
        "anastasia": ({"anastasiaMate"}, None, None,
                      lambda w, t: f"{w}: the knight takes the king's escape squares, and a rook or queen mates along the edge."),
        "arabian": ({"arabianMate"}, None, None,
                    lambda w, t: f"{w}: the knight guards the rook and the escape squares, so the cornered king is mated."),
        "boden": ({"bodenMate"}, None, None,
                  lambda w, t: f"{w}: two bishops on crossing diagonals, and the king's own pieces block its escape."),
        "damiano": ({"mateIn1"}, damiano, 1,
                    lambda w, t: f"{w}: the queen lands right next to the king, and a pawn guards it, so the king can't take it."),
        "epaulette": ({"mateIn1"}, epaulette, 1,
                      lambda w, t: f"{w}: the king's own rooks sit on both sides of it, so a check from the front is mate."),
        "royal-fork": ({"fork"}, lambda b, m: mover_is(chess.KNIGHT)(b, m) and gives_check(b, m), None,
                       lambda w, t: f"{w} checks the king and attacks the {t[1] if len(t) > 1 else 'piece behind'} at once. After the king moves, it falls."),
        "queen-fork": ({"fork"}, lambda b, m: mover_is(chess.QUEEN)(b, m) and gives_check(b, m), None,
                       lambda w, t: f"{w} checks the king and attacks the {t[1] if len(t) > 1 else 'loose piece'} in the same move. After the king moves, it falls."),
        "pawn-fork": ({"fork"}, mover_is(chess.PAWN), None,
                      lambda w, t: f"{w} attacks the {t[0]} and the {t[1] if len(t) > 1 else 'other piece'} at once, and only one can get away."),
        "skewer": ({"skewer"}, None, None,
                   lambda w, t: f"{w} attacks the {t[0] if t else 'front piece'}. When it steps aside, the piece behind it falls."),
        "discovered-check": ({"discoveredAttack"}, discovered_check, None,
                             lambda w, t: f"{w} uncovers check from the piece behind, and the moving piece is free to attack what it likes."),
        "pin": ({"pin"}, attacks_pinned, None,
                lambda w, t: f"{w} attacks a piece that is pinned and can't step away without exposing something bigger."),
        "hanging-piece": ({"hangingPiece", "oneMove"}, first_is_capture, None,
                          lambda w, t: f"{w}: nothing defends that piece, so it is simply free."),
        "remove-defender": ({"capturingDefender"}, None, None,
                            lambda w, t: f"{w} removes the piece that was doing the defending, and what it guarded falls next."),
        "back-rank-sac": ({"overloading"}, None, None,
                          lambda w, t: f"{w}: the defender can't do both jobs at once, so something is left unguarded."),
        "opera-game": ({"mateIn2", "sacrifice"}, queen_first, 2,
                       lambda w, t: f"{w}: the queen is given up to drag a defender away, and the next move is mate."),
    }


def rows(path):
    process = subprocess.Popen(["zstd", "-dc", str(path)], stdout=subprocess.PIPE)
    reader = csv.DictReader(io.TextIOWrapper(process.stdout, encoding="utf-8"))
    for row in reader:
        try:
            if int(row["Popularity"]) < 85 or int(row["NbPlays"]) < 300 or int(row["RatingDeviation"]) > 90:
                continue
        except ValueError:
            continue
        yield row


def setup(row):
    """The position the player faces, after the opponent's first move, and the player's solution line."""
    board = chess.Board(row["FEN"])
    moves = row["Moves"].split()
    board.push_uci(moves[0])
    return board, moves[1:]


def main():
    source = Path(sys.argv[1])
    curriculum = json.loads((ROOT / "Packages/CoachCore/Sources/CoachCore/Resources/Knowledge/curriculum.json").read_text())
    ranges = {c["id"]: (c["minRating"], c["maxRating"], c["fen"]) for c in curriculum}
    specs = lesson_specs()
    lesson_candidates = defaultdict(list)
    bank_candidates = defaultdict(list)
    random.seed(7)

    for index, row in enumerate(rows(source)):
        themes = set(row["Themes"].split())
        rating = int(row["Rating"])
        for lesson_id, (required, predicate, mate, _) in specs.items():
            low, high, _ = ranges[lesson_id]
            if not required <= themes or not (low - 150 <= rating <= high + 250) or len(lesson_candidates[lesson_id]) >= 400:
                continue
            board, line = setup(row)
            move = chess.Move.from_uci(line[0])
            if predicate and not predicate(board, move):
                continue
            lesson_candidates[lesson_id].append((row, board, line))
        for theme, options in BANK_THEMES.items():
            if 500 <= rating <= 2000 and any(o <= themes for o in options) and len(bank_candidates[theme]) < 1500:
                if random.random() < 0.15:
                    bank_candidates[theme].append(row)

    examples = {}
    for lesson_id, found in lesson_candidates.items():
        _, _, mate, explain = specs[lesson_id]
        low, high, _ = ranges[lesson_id]
        found.sort(key=lambda item: int(item[0]["Rating"]))
        picks = [found[int(i * (len(found) - 1) / 3)] for i in range(4)] if len(found) >= 4 else found
        chosen = []
        for row, board, line in picks:
            if any(c["source"] == row["PuzzleId"] for c in chosen):
                continue
            move = chess.Move.from_uci(line[0])
            themes = set(row["Themes"].split())
            mate_in = mate or (1 if "mateIn1" in themes else 2 if "mateIn2" in themes else 3 if "mateIn3" in themes else None)
            chosen.append({
                "fen": board.fen(),
                "solution": [line[0]],
                **({"mateIn": mate_in} if mate_in else {}),
                "explanation": explain(words(board, move), attacked_targets(board, move)),
                "source": row["PuzzleId"],
                "rating": int(row["Rating"]),
            })
        examples[lesson_id] = chosen[:3]
        print(f"{lesson_id}: {len(found)} candidates, picked {[c['rating'] for c in chosen[:3]]}")

    bank = []
    for theme, found in bank_candidates.items():
        found.sort(key=lambda r: int(r["Rating"]))
        step = max(1, len(found) // BANK_PER_THEME)
        for row in found[::step][:BANK_PER_THEME]:
            board, line = setup(row)
            themes = row["Themes"].split()
            mate_in = 1 if "mateIn1" in themes else 2 if "mateIn2" in themes else 3 if "mateIn3" in themes else None
            bank.append({
                "id": row["PuzzleId"], "theme": theme, "fen": board.fen(), "line": line, "rating": int(row["Rating"]),
                "lichessThemes": themes, **({"mateIn": mate_in} if mate_in else {}),
            })
        print(f"bank {theme}: {len(found)} candidates")

    EXAMPLES_OUT.parent.mkdir(parents=True, exist_ok=True)
    EXAMPLES_OUT.write_text(json.dumps(examples, indent=1))
    BANK_OUT.write_text(json.dumps(bank, separators=(",", ":")))
    print(f"wrote {len(bank)} bank puzzles and examples for {len(examples)} lessons")


if __name__ == "__main__":
    main()
