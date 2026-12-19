"""Names the tactics in the player's recent mistakes: the ones they missed (their best move won something) and the ones
they allowed (their move let the opponent win something), with the context of each mistake.

    build/puzzle-venv/bin/python -I tools/daily/motifs.py "$PWD" SINCE_DATE [OUT.json]

Reads build/daily/reviewed.json (filled by `daily.py report`), searches each mistake with Stockfish, and prints counts
by motif with examples. SINCE_DATE is a local date such as 2026-12-06.
"""
import datetime
import json
import sys
from collections import Counter, defaultdict

import chess
import chess.engine

VALUES = {chess.PAWN: 1, chess.KNIGHT: 3, chess.BISHOP: 3, chess.ROOK: 5, chess.QUEEN: 9, chess.KING: 100}
NAMES = {chess.PAWN: "pawn", chess.KNIGHT: "knight", chess.BISHOP: "bishop", chess.ROOK: "rook", chess.QUEEN: "queen",
         chess.KING: "king"}


def material(board, side):
    return sum(VALUES[p.piece_type] * (1 if p.color == side else -1)
               for p in board.piece_map().values() if p.piece_type != chess.KING)


def gain_over(board, line, side, max_plies=8):
    """Material the side gains over the start of a line, following it while captures continue."""
    b = board.copy()
    start = material(b, side)
    for i, move in enumerate(line[:max_plies]):
        if i >= 3 and not b.is_capture(move):
            break
        b.push(move)
    return material(b, side) - start


def attacked_targets(board, square, side):
    """Enemy pieces the piece on `square` attacks that are worth taking: the king, anything worth more, or loose."""
    piece = board.piece_at(square)
    targets = []
    for t in board.attacks(square):
        victim = board.piece_at(t)
        if not victim or victim.color == side:
            continue
        defended = bool(board.attackers(not side, t))
        if victim.piece_type == chess.KING or VALUES[victim.piece_type] > VALUES[piece.piece_type] or not defended:
            targets.append(t)
    return targets


def classify(board, line, side, score):
    """The motif of a winning line for `side`, from its first move and what follows."""
    if not line:
        return "none"
    if score.pov(side).is_mate() and score.pov(side).mate() > 0:
        b = board.copy()
        for move in line:
            b.push(move)
            if b.is_checkmate():
                break
        if b.is_checkmate():
            king = b.king(not side)
            last = b.peek()
            mover = b.piece_at(last.to_square)
            rank = chess.square_rank(king)
            # The mated side's own back rank: the first for White, the eighth for Black.
            own_back = 0 if (not side) == chess.WHITE else 7
            if mover and mover.piece_type == chess.KNIGHT:
                return "mate: smothered or knight mate"
            if rank == own_back and mover and mover.piece_type in (chess.ROOK, chess.QUEEN) and chess.square_rank(last.to_square) == rank:
                return "mate: back rank"
            return "mate: attack on the king"
        return "mate: attack on the king"
    first = line[0]
    after = board.copy()
    gives_check = board.gives_check(first)
    is_capture = board.is_capture(first)
    after.push(first)
    piece = after.piece_at(first.to_square)
    # Promotion in the line.
    if any(m.promotion for m in line[:5]):
        return "promotion"
    # A piece taken for free, or taken with something cheaper.
    if is_capture:
        victim = board.piece_at(first.to_square) or chess.Piece(chess.PAWN, not side)
        recapture = bool(after.attackers(not side, first.to_square))
        if not recapture or VALUES[victim.piece_type] > VALUES[board.piece_at(first.from_square).piece_type]:
            return "free piece: taking something loose"
    # Discovered attack: the move opens a line from another piece onto a target.
    before_lines = {(s, t) for s in board.pieces(chess.BISHOP, side) | board.pieces(chess.ROOK, side) | board.pieces(chess.QUEEN, side)
                    for t in board.attacks(s)}
    for s in after.pieces(chess.BISHOP, side) | after.pieces(chess.ROOK, side) | after.pieces(chess.QUEEN, side):
        if s == first.to_square:
            continue
        for t in after.attacks(s):
            victim = after.piece_at(t)
            if victim and victim.color != side and (s, t) not in before_lines and \
                    (victim.piece_type == chess.KING or VALUES[victim.piece_type] >= 3):
                return "discovered attack" + (" with check" if gives_check else "")
    # Fork: the moved piece hits two worthwhile targets.
    if piece:
        targets = attacked_targets(after, first.to_square, side)
        if len(targets) >= 2:
            kind = NAMES[piece.piece_type]
            return f"fork by a {kind}" + (" (with check)" if gives_check else "")
    # Pin: an enemy piece is pinned to its king, or to a bigger piece, by the moved piece.
    if piece and piece.piece_type in (chess.BISHOP, chess.ROOK, chess.QUEEN):
        for t in after.attacks(first.to_square):
            victim = after.piece_at(t)
            if victim and victim.color != side and after.is_pinned(not side, t):
                return "pin"
        # A relative pin or skewer along the line just opened.
        for t in after.attacks(first.to_square):
            victim = after.piece_at(t)
            if not victim or victim.color == side:
                continue
            ray = chess.ray(first.to_square, t)
            behind = [sq for sq in chess.SquareSet(ray) if sq not in chess.SquareSet.between(first.to_square, t) and
                      sq != first.to_square and sq != t and
                      chess.square_distance(sq, first.to_square) > chess.square_distance(t, first.to_square)]
            behind.sort(key=lambda sq: chess.square_distance(sq, t))
            for sq in behind:
                p = after.piece_at(sq)
                if p is None:
                    continue
                if p.color != side:
                    if VALUES[p.piece_type] > VALUES[victim.piece_type]:
                        return "pin"
                    if VALUES[victim.piece_type] > VALUES[p.piece_type] and victim.piece_type != chess.PAWN:
                        return "skewer"
                break
    # Removing the defender: the first move captures, and the next capture by the same side wins what it guarded.
    if is_capture and len(line) >= 3:
        second = after.copy()
        second.push(line[1])
        if second.is_capture(line[2]):
            return "removing the defender"
    if gives_check:
        return "check, then winning material"
    return "quiet move that wins material (threat or trapped piece)"


def main():
    root, since = sys.argv[1], sys.argv[2]
    out_path = sys.argv[3] if len(sys.argv) > 3 else None
    net = root + "/RealChess/Resources/Engine/"
    engine = chess.engine.SimpleEngine.popen_uci(root + "/build/lab/stockfish")
    engine.configure({"EvalFile": net + "nn-1111cefa1111.nnue", "EvalFileSmall": net + "nn-37f18f62d772.nnue", "Threads": 6})
    games = [g for g in json.load(open(root + "/build/daily/reviewed.json")) if g.get("isReviewed")]
    results = []
    seen = set()
    try:
        for g in games:
            # The cache can hold a game twice; each is counted once.
            if g["id"] in seen:
                continue
            seen.add(g["id"])
            when = datetime.datetime(2001, 1, 1) + datetime.timedelta(seconds=g["date"])
            local = when - datetime.timedelta(hours=8)
            if local.strftime("%Y-%m-%d") < since:
                continue
            side = chess.WHITE if g["playerSide"] == "white" else chess.BLACK
            moves = g["moves"]
            for i, m in enumerate(moves):
                if m["side"] != g["playerSide"] or (m.get("loss") or 0) < 15:
                    continue
                board = chess.Board(m["fenBefore"])
                prev = moves[i - 1]["san"] if i > 0 else ""
                entry = {"game": g["id"], "opponent": g["opponentName"], "result": g["result"], "date": local.strftime("%m-%d %H:%M"),
                         "move": (m["ply"] + 1) // 2, "played": m["san"], "best": m.get("bestSAN"), "loss": round(m["loss"]),
                         "think": m.get("thinkSeconds"), "phase": m.get("phase"), "fen": m["fenBefore"],
                         "after_capture": "x" in prev, "after_check": "+" in prev, "played_capture": "x" in m["san"],
                         "played_piece": m["san"][0] if m["san"][0] in "KQRBN" else ("O" if m["san"].startswith("O") else "P")}
                # What the best move would have won.
                info = engine.analyse(board, chess.engine.Limit(time=0.35))
                pv = info.get("pv", [])
                won = gain_over(board, pv, side)
                mate = info["score"].pov(side).is_mate() and info["score"].pov(side).mate() > 0
                entry["missed"] = classify(board, pv, side, info["score"]) if (won >= 2 or mate) else None
                entry["best_line"] = board.variation_san(pv[:6]) if pv else ""
                # What the played move allowed.
                played = chess.Move.from_uci(m["uci"])
                after = board.copy()
                after.push(played)
                info2 = engine.analyse(after, chess.engine.Limit(time=0.35))
                pv2 = info2.get("pv", [])
                lost = gain_over(after, pv2, not side)
                mate2 = info2["score"].pov(not side).is_mate() and info2["score"].pov(not side).mate() > 0
                # A move that gives back what it just took isn't a tactic allowed.
                took = VALUES[board.piece_at(played.to_square).piece_type] if board.is_capture(played) and board.piece_at(played.to_square) else 0
                entry["allowed"] = classify(after, pv2, not side, info2["score"]) if (lost - took >= 2 or mate2) else None
                entry["refutation"] = after.variation_san(pv2[:6]) if pv2 else ""
                results.append(entry)
    finally:
        engine.quit()
    if out_path:
        json.dump(results, open(out_path, "w"), indent=1)

    print(f"{len(results)} mistakes (a loss of 15% or more) since {since}")
    for key, title in (("missed", "TACTICS YOU MISSED (your best move won something)"),
                       ("allowed", "TACTICS YOU ALLOWED (your move let them win something)")):
        rows = [r for r in results if r[key]]
        print(f"\n{title}: {len(rows)}")
        groups = defaultdict(list)
        for r in rows:
            groups[r[key]].append(r)
        for motif, items in sorted(groups.items(), key=lambda kv: -len(kv[1])):
            fast = sum(1 for r in items if (r["think"] or 99) < 5)
            print(f"  {len(items):3}  {motif:52} ({fast} played in under 5 s)")
            for r in sorted(items, key=lambda r: r["date"], reverse=True)[:3]:
                line = r["best_line"] if key == "missed" else r["refutation"]
                print(f"         {r['date']} {r['opponent']:18} move {r['move']:>2}: played {r['played']:7} | {line}")
    other = [r for r in results if not r["missed"] and not r["allowed"]]
    print(f"\nNot a tactic either way (a worse plan, endgame or slow loss): {len(other)}")

    # The moment each kind of mistake happened in.
    def share(rows, test):
        return f"{100 * sum(1 for r in rows if test(r)) / max(1, len(rows)):3.0f}%"
    print("\nContext                         missed  allowed  other")
    groups = [[r for r in results if r["missed"]], [r for r in results if r["allowed"]], other]
    for label, test in (("played in under 5 seconds", lambda r: (r["think"] or 99) < 5),
                        ("opponent had just captured", lambda r: r["after_capture"]),
                        ("opponent had just given check", lambda r: r["after_check"]),
                        ("your move was a capture", lambda r: r["played_capture"]),
                        ("your move was a queen move", lambda r: r["played_piece"] == "Q"),
                        ("your move was a king move", lambda r: r["played_piece"] == "K"),
                        ("in the opening", lambda r: r["phase"] == "opening"),
                        ("in the middlegame", lambda r: r["phase"] == "middlegame"),
                        ("in the endgame", lambda r: r["phase"] == "endgame")):
        print(f"  {label:30} " + "  ".join(f"{share(rows, test):>6}" for rows in groups))


if __name__ == "__main__":
    main()
