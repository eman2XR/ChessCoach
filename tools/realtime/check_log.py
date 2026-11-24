"""Checks a Real Chess game log for the coach's mistakes in a live game: praise after a bad move, a move announced
that is illegal or isn't the one then played, comments that arrive after the board has moved on, internal labels
said out loud, and doubled replies.

Usage: build/puzzle-venv/bin/python -I tools/realtime/check_log.py <game-log.txt> [lines from the end]
"""
import re
import sys

import chess

PRAISE = re.compile(r"^(nice|good|great|well (played|done)|excellent|lovely|solid)\b", re.I)
PIECE_WORDS = {"knight": "N", "bishop": "B", "rook": "R", "queen": "Q", "king": "K", "pawn": ""}
# "I play X" announces a move; "If I play X" or "I could play X" only weighs a candidate.
ANNOUNCE = re.compile(r"(?<!If )(?<!if )(?<!could )(?:I(?:'ll| will)? play|I play|I'll go with|So,? I play|I'm going to play|I'll take with)\s+(?:my\s+)?"
                      r"(knight|bishop|rook|queen|king|pawn)\s+(?:from\s+[a-h][1-8]\s+)?(to|takes(?: on)?)\s+([a-h][1-8])", re.I)
LINE = re.compile(r"^(\d+:\d+:\d+[\s\u202f][AP]M) (.*)$")
MOVE = re.compile(r"^\d+\. (Player|Opponent): (\S+) \((\w+)\)\. Position after: (.+)$")
REVIEW = re.compile(r"^Review: (\S+) (Book move|Best|Great find|Excellent|Good|Inaccuracy|Mistake|Blunder)")


def seconds(stamp):
    h, m, rest = stamp.split(":")
    s, half = re.split(r"[\s\u202f]", rest)
    hour = int(h) % 12 + (12 if half == "PM" else 0)
    return hour * 3600 + int(m) * 60 + int(s)


def main():
    lines = open(sys.argv[1], encoding="utf-8", errors="replace").read().splitlines()
    tail = int(sys.argv[2]) if len(sys.argv) > 2 else 4000
    events = []
    for raw in lines[-tail:]:
        match = LINE.match(raw)
        if match:
            events.append([seconds(match.group(1)), match.group(2)])
        elif events:
            events[-1][1] += " " + raw.strip()

    problems = []
    board = None
    last_player_quality = None
    last_player_move_time = None
    pending_bad = False
    for index, (time, text) in enumerate(events):
        if text.startswith("New game"):
            fen = text.split("from ", 1)[1].split(". The player")[0] if " from " in text else chess.STARTING_FEN
            board = chess.Board(fen)
            continue
        move = MOVE.match(text)
        if move:
            who, san, uci, fen = move.groups()
            if who == "Player":
                last_player_move_time = time
            board = chess.Board(fen)
            continue
        review = REVIEW.match(text)
        if review:
            last_player_quality = review.group(2)
            pending_bad = last_player_quality in ("Inaccuracy", "Mistake", "Blunder")
            continue
        if text.startswith("Conversation: dropped a second"):
            problems.append(f"{text[:60]} at {time}")
        if not text.startswith("Coach ("):
            continue
        said = text.split(": ", 1)[1]
        if text.startswith("Coach (You)"):
            continue
        if re.search(r"\bthe (student|coach)\b", said, re.I):
            problems.append(f"label said aloud: {said[:120]}")
        if re.search(r"\blet me (check|look|see|think|take a)", said, re.I):
            problems.append(f"announced checking: {said[:120]}")
        if re.search(r"\b(stockfish|the engine|the computer)\b", said, re.I):
            problems.append(f"quoted the engine: {said[:120]}")
        if re.search(r"\bwell done\b", said, re.I) and re.search(r"\b(I've won|I won|checkmate)\b", said, re.I):
            problems.append(f"cheered its own win: {said[:120]}")
        if pending_bad and PRAISE.match(said):
            problems.append(f"praise after a {last_player_quality.lower()}: {said[:120]}")
        pending_bad = False
        for piece, action, square in ANNOUNCE.findall(said):
            if board is None:
                continue
            target = chess.parse_square(square.lower())
            symbol = PIECE_WORDS[piece.lower()]
            legal = [m for m in board.legal_moves if m.to_square == target
                     and board.piece_at(m.from_square).symbol().upper() == (symbol or "P")]
            if not legal:
                problems.append(f"announced an illegal move ({piece} {action} {square}): {said[:120]}")
                continue
            # The coach's announced move should be the move that follows.
            following = next((e for e in events[index + 1:index + 8] if MOVE.match(e[1])), None)
            if following:
                played = MOVE.match(following[1]).group(3)
                if not any(m.uci() == played for m in legal) and MOVE.match(following[1]).group(1) == "Opponent":
                    problems.append(f"announced {piece} {action} {square} but played {played}: {said[:100]}")
        # A comment on the student's move should come before the board moves on.
        later = next((e for e in events[index - 3:index] if MOVE.match(e[1]) and MOVE.match(e[1]).group(1) == "Opponent"), None)
        if later and last_player_move_time and later[0] > last_player_move_time and re.search(r"\byou(r)? (played|move)\b", said, re.I):
            problems.append(f"comment on the student's move came after the reply: {said[:100]}")

    print(f"{len(events)} log events, {len(problems)} problems")
    for problem in problems:
        print("  " + problem)


if __name__ == "__main__":
    main()
