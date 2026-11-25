"""Writes a lesson explanation from the position's real line, so each example says what actually happens in it.

Usage: build/puzzle-venv/bin/python -I tools/curriculum/explain.py [--write]
Without --write it prints the new explanations for the templated examples; with it, it updates curriculum.json.
"""
import json, re, sys, collections
from pathlib import Path
import chess, chess.engine

ROOT = Path(__file__).resolve().parents[2]
CURRICULUM = ROOT / "Packages/CoachCore/Sources/CoachCore/Resources/Knowledge/curriculum.json"
NAMES = {chess.PAWN: "pawn", chess.KNIGHT: "knight", chess.BISHOP: "bishop", chess.ROOK: "rook", chess.QUEEN: "queen", chess.KING: "king"}
VALUE = {chess.PAWN: 1, chess.KNIGHT: 3, chess.BISHOP: 3, chess.ROOK: 5, chess.QUEEN: 9, chess.KING: 100}


def template_key(text):
    key = re.sub(r"\b[a-h][1-8]\b", "SQ", text)
    return re.sub(r"\b(Queen|Rook|Bishop|Knight|Pawn|King)\b", "PIECE", key)


def describe_move(board, move, mine):
    """One move in words: whose piece, where it goes or what it takes, and whether it checks."""
    piece = board.piece_at(move.from_square)
    victim = board.piece_at(move.to_square)
    owner = "your" if mine else "their"
    square = chess.square_name(move.to_square)
    if board.is_castling(move):
        text = f"{'you castle' if mine else 'they castle'}"
    elif victim:
        text = f"{owner} {NAMES[piece.piece_type]} takes the {NAMES[victim.piece_type]} on {square}"
    else:
        text = f"{owner} {NAMES[piece.piece_type]} goes to {square}"
    if move.promotion:
        text += " and becomes a queen"
    board.push(move)
    if board.is_checkmate():
        text += ", and that's checkmate"
    elif board.is_check():
        text += ", with check"
    board.pop()
    return text


def new_targets(board, move):
    """Enemy pieces the moved piece attacks after the move, worth taking."""
    after = board.copy()
    after.push(move)
    mover = after.piece_at(move.to_square)
    targets = []
    for square in after.attacks(move.to_square):
        piece = after.piece_at(square)
        if piece and piece.color != mover.color and piece.piece_type != chess.KING:
            defended = after.is_attacked_by(not mover.color, square)
            if VALUE[piece.piece_type] > VALUE[mover.piece_type] or not defended:
                targets.append(f"the {NAMES[piece.piece_type]} on {chess.square_name(square)}")
    big = [t for t in targets if " pawn " not in t]
    return big or targets


def explain(fen, line, mate_in=None):
    board = chess.Board(fen)
    first = line[0]
    piece = board.piece_at(first.from_square)
    victim = board.piece_at(first.to_square)
    square = chess.square_name(first.to_square)
    verb = f"takes the {NAMES[victim.piece_type]} on {square}" if victim else f"to {square}"
    after = board.copy()
    after.push(first)
    sentence = f"{NAMES[piece.piece_type].capitalize()} {verb}"
    if after.is_checkmate():
        return sentence + " is checkmate: the king has no square left and nothing can block or take."
    parts = []
    if after.is_check():
        checkers = list(after.checkers())
        if first.to_square not in checkers and checkers:
            behind = after.piece_at(checkers[0])
            parts.append(f"uncovers check from your {NAMES[behind.piece_type]} on {chess.square_name(checkers[0])}")
        else:
            parts.append("with check" if victim else "is check")
    targets = new_targets(board, first) if not victim else []
    if targets:
        parts.append("also attacks " + " and ".join(targets) if parts else "attacks " + " and ".join(targets))
    joiner = ", " if victim else " "
    sentence += (joiner + ", and it ".join(parts) if parts else "") + "."
    rest = []
    board.push(first)
    mine = False
    # The line stops at the point of the idea: your capture or the mate, within a few moves.
    for move in line[1:7]:
        capture = board.piece_at(move.to_square) is not None
        rest.append(describe_move(board, move, mine))
        board.push(move)
        if board.is_checkmate() or (mine and capture):
            break
        mine = not mine
    else:
        if not (victim or after.is_checkmate()):
            return None
    if rest:
        pairs = [rest[i:i + 2] for i in range(0, len(rest), 2)]
        sentence += " " + " ".join("Then " + ", and ".join(pair) + "." for pair in pairs)
    return sentence


# Lessons whose examples are explained from their real line.
FROM_LINE = {"Philidor's smothered mate", "Anastasia's mate", "The queen's double attack", "The knight fork", "The skewer",
             "Discovered check", "Attacking a pinned piece", "Morphy's Opera Game", "Removing the defender", "The pawn fork"}
# Mate-in-one pattern lessons: the real move, then why it is mate in this pattern.
PATTERN = {
    "Back-rank mate": "the king's own pawns block every escape from the back row.",
    "The two-rook ladder": "one rook holds the row in front of the king, and the other checks on the edge.",
    "Smothered mate": "the king is boxed in by its own pieces, and a knight check can't be blocked.",
    "Damiano's mate": "the queen lands right next to the king, and a pawn guards her, so the king can't take her.",
    "The epaulette mate": "the king's own rooks sit on both sides of it, so it can't step aside.",
}
# Examples whose engine line doesn't show the idea well; they keep their written explanation.
KEEP = {("Attacking a pinned piece", 3)}
# Examples whose data was wrong: the skewer only happens on the second check, and the double attack is a mate.
FIXES = {
    ("The skewer", 3): {"solution": ["e2e1", "g1f2", "e1f1"]},
    ("The queen's double attack", 2): {"mateIn": 2, "goal": "Find checkmate in two."},
}


def mate_in_one(fen, move, reason):
    board = chess.Board(fen)
    piece = board.piece_at(move.from_square)
    victim = board.piece_at(move.to_square)
    square = chess.square_name(move.to_square)
    verb = f"takes the {NAMES[victim.piece_type]} on {square}" if victim else f"to {square}"
    return f"{NAMES[piece.piece_type].capitalize()} {verb}, checkmate: {reason}"


def main():
    write = "--write" in sys.argv
    lessons = json.loads(CURRICULUM.read_text())
    for lesson in lessons:
        for index, example in enumerate([lesson] + lesson.get("examples", [])):
            example.update(FIXES.get((lesson["title"], index + 1), {}))
    counts = collections.Counter(template_key(e.get("explanation", "")) for l in lessons for e in [l] + l.get("examples", []))
    engine = chess.engine.SimpleEngine.popen_uci(str(ROOT / "build/lab/stockfish"))
    nets = ROOT / "RealChess/Resources/Engine"
    engine.configure({"EvalFile": str(nets / "nn-1111cefa1111.nnue"), "EvalFileSmall": str(nets / "nn-37f18f62d772.nnue")})
    try:
        for lesson in lessons:
            for index, example in enumerate([lesson] + lesson.get("examples", [])):
                if (lesson["title"], index + 1) in KEEP:
                    continue
                templated = counts[template_key(example.get("explanation", ""))] >= 2
                fixed = (lesson["title"], index + 1) in FIXES
                if not (templated or fixed) or (lesson["title"] not in FROM_LINE and lesson["title"] not in PATTERN):
                    continue
                board = chess.Board(example["fen"])
                if lesson["title"] in PATTERN:
                    text = mate_in_one(example["fen"], chess.Move.from_uci(example["solution"][0]), PATTERN[lesson["title"]])
                    print(f"{lesson['title']} #{index + 1}\n  old: {example['explanation']}\n  new: {text}")
                    if write:
                        example["explanation"] = text
                    continue
                mate_in = example.get("mateIn") or lesson.get("mateIn")
                forced = [chess.Move.from_uci(u) for u in example["solution"]]
                info = engine.analyse(board, chess.engine.Limit(time=1.5), root_moves=[forced[0]])
                if len(forced) > 1:
                    # A line given in full: the engine adds the move that finishes it.
                    rest = chess.Board(example["fen"])
                    for move in forced:
                        rest.push(move)
                    tail = engine.analyse(rest, chess.engine.Limit(time=1.0))["pv"][:2]
                    line = forced + tail
                else:
                    line = info["pv"]
                text = explain(example["fen"], line, mate_in)
                if text is None:
                    print(f"{lesson['title']} #{index + 1}: the line doesn't show the idea quickly; keeping the old text")
                    continue
                print(f"{lesson['title']} #{index + 1}\n  old: {example['explanation']}\n  new: {text}")
                if write:
                    example["explanation"] = text
    finally:
        engine.quit()
    if write:
        CURRICULUM.write_text(json.dumps(lessons, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
