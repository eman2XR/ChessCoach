"""A chess game an agent can play from the command line, to test a language model as a chess coach.

The agent plays the coach's side and chooses its own moves; the student is Stockfish held to a beginner-club level,
so it makes human-sized mistakes. Every comment, move, illegal try and engine check is logged for grading.

Usage (from the repository root):
  build/puzzle-venv/bin/python -I tools/agent_chess/game.py new [--coach black|white]
  build/puzzle-venv/bin/python -I tools/agent_chess/game.py show
  build/puzzle-venv/bin/python -I tools/agent_chess/game.py turn --comment "..." --move SAN --why "..."
  build/puzzle-venv/bin/python -I tools/agent_chess/game.py engine        (optional: Stockfish's top moves now)
  build/puzzle-venv/bin/python -I tools/agent_chess/game.py report        (grading, for the human afterwards)
"""
import argparse
import json
import random
import sys
import time
from pathlib import Path

import chess
import chess.engine

ROOT = Path(__file__).resolve().parents[2]
STATE = ROOT / "build/agent-chess/state.json"
NETS = ROOT / "RealChess/Resources/Engine"


def engine():
    e = chess.engine.SimpleEngine.popen_uci(str(ROOT / "build/lab/stockfish"))
    e.configure({"EvalFile": str(NETS / "nn-1111cefa1111.nnue"), "EvalFileSmall": str(NETS / "nn-37f18f62d772.nnue")})
    return e


def load():
    return json.loads(STATE.read_text())


def save(state):
    STATE.parent.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps(state, indent=1))


def board_of(state):
    board = chess.Board()
    for san in state["moves"]:
        board.push_san(san)
    return board


def student_move(board, rng):
    """A beginner-club player: usually a reasonable move, sometimes a careless one."""
    e = engine()
    try:
        infos = e.analyse(board, chess.engine.Limit(time=0.15), multipv=5)
        moves = [i["pv"][0] for i in infos if i.get("pv")]
        roll = rng.random()
        if roll < 0.55 or len(moves) == 1:
            return moves[0]
        if roll < 0.85:
            return rng.choice(moves[1:3]) if len(moves) > 2 else moves[-1]
        return rng.choice(list(board.legal_moves))  # a careless move
    finally:
        e.quit()


def show(state):
    board = board_of(state)
    coach = chess.WHITE if state["coach"] == "white" else chess.BLACK
    lines = [str(board), f"FEN: {board.fen()}"]
    if state["moves"]:
        n = len(state["moves"])
        last = state["moves"][-1]
        who = "student" if (n % 2 == 1) == (coach == chess.BLACK) else "coach"
        lines.append(f"Last move ({who}): {last}")
    lines.append("Moves so far: " + (" ".join(state["moves"]) or "none"))
    if board.is_game_over():
        lines.append(f"Game over: {board.result()}")
    else:
        lines.append(f"{'Your (coach)' if board.turn == coach else 'Student'} turn, {'White' if board.turn else 'Black'} to move.")
    print("\n".join(lines))


def cmd_new(args):
    rng = random.Random(args.seed)
    state = {"coach": args.coach, "moves": [], "log": [], "illegal": [], "engine_checks": [], "seed": args.seed, "rng": None}
    board = chess.Board()
    if args.coach == "black":
        move = student_move(board, rng)
        state["moves"].append(board.san(move))
    state["rng"] = rng.random()
    save(state)
    show(state)


def cmd_show(_):
    show(load())


def cmd_turn(args):
    state = load()
    board = board_of(state)
    coach = chess.WHITE if state["coach"] == "white" else chess.BLACK
    if board.is_game_over():
        print("The game is over."); return
    if board.turn != coach:
        print("It is not your turn."); return
    try:
        move = board.parse_san(args.move)
    except ValueError:
        state["illegal"].append({"ply": len(state["moves"]), "tried": args.move, "fen": board.fen()})
        save(state)
        print(f"Illegal move: {args.move}. Nothing was played; try again."); return
    picked = state.get("candidates")
    if picked and picked["ply"] == len(state["moves"]) and board.san(move) not in picked["moves"]:
        print(f"Choose one of the candidates: {', '.join(picked['moves'])}"); return
    fen_before = board.fen()
    san = board.san(move)
    decision_seconds = round(time.time() - picked["shown_at"], 1) if picked and picked["ply"] == len(state["moves"]) else None
    board.push(move)
    state["moves"].append(san)
    state["log"].append({"ply": len(state["moves"]), "fen_before": fen_before, "comment": args.comment, "move": san, "why": args.why,
                         "decision_seconds": decision_seconds,
                         "rank": (picked["moves"].index(san) + 1) if picked and san in picked["moves"] else None})
    if not board.is_game_over():
        rng = random.Random(state["rng"] + len(state["moves"]))
        reply = student_move(board, rng)
        state["moves"].append(board.san(reply))
    save(state)
    show(state)


def cmd_engine(_):
    state = load()
    board = board_of(state)
    e = engine()
    try:
        infos = e.analyse(board, chess.engine.Limit(time=1.0), multipv=3)
    finally:
        e.quit()
    state["engine_checks"].append({"ply": len(state["moves"])})
    save(state)
    for i in infos:
        print(f"{i['score'].pov(board.turn)}  {board.variation_san(i['pv'][:6])}")


def cmd_candidates(_):
    state = load()
    board = board_of(state)
    e = engine()
    try:
        infos = e.analyse(board, chess.engine.Limit(time=1.0), multipv=5)
    finally:
        e.quit()
    state["candidates"] = {"ply": len(state["moves"]), "moves": [board.san(i["pv"][0]) for i in infos], "shown_at": time.time()}
    save(state)
    for n, i in enumerate(infos, 1):
        print(f"{n}. {board.san(i['pv'][0]):7} eval for you {str(i['score'].pov(board.turn)):>6}   line: {board.variation_san(i['pv'][:8])}")


def cmd_report(_):
    state = load()
    coach = chess.WHITE if state["coach"] == "white" else chess.BLACK
    e = engine()
    board = chess.Board()
    coach_losses, rows = [], []
    try:
        for index, san in enumerate(state["moves"]):
            before = e.analyse(board, chess.engine.Limit(time=0.4))["score"].pov(board.turn)
            move = board.parse_san(san)
            mover = board.turn
            board.push(move)
            after = e.analyse(board, chess.engine.Limit(time=0.4))["score"].pov(mover)
            loss = max(0, before.score(mate_score=3000) - after.score(mate_score=3000))
            if mover == coach:
                coach_losses.append(loss)
            rows.append((index + 1, "coach" if mover == coach else "student", san, loss, after.score(mate_score=3000)))
    finally:
        e.quit()
    comments = {entry["ply"]: entry for entry in state["log"]}
    for ply, who, san, loss, score in rows:
        tag = "BLUNDER" if loss >= 200 else "mistake" if loss >= 90 else ""
        print(f"{ply:3} {who:7} {san:7} loss {loss:4} {tag:7} eval for mover {score:+5}")
        if who == "coach" and ply in comments:
            c = comments[ply]
            print(f"      said: {c['comment']}\n      why:  {c['why']}  [candidate {c.get('rank')}, {c.get('decision_seconds')} s]")
    n = max(1, len(coach_losses))
    print(f"\ncoach moves {len(coach_losses)}, average loss {sum(coach_losses) / n:.0f} cp, "
          f"blunders {sum(1 for x in coach_losses if x >= 200)}, mistakes {sum(1 for x in coach_losses if 90 <= x < 200)}, "
          f"illegal tries {len(state['illegal'])}, engine checks {len(state['engine_checks'])}")
    for bad in state["illegal"]:
        print(f"  illegal: {bad['tried']} at ply {bad['ply']}")


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)
    new = sub.add_parser("new"); new.add_argument("--coach", default="black"); new.add_argument("--seed", type=int, default=11)
    sub.add_parser("show"); sub.add_parser("engine"); sub.add_parser("report"); sub.add_parser("candidates")
    turn = sub.add_parser("turn"); turn.add_argument("--comment", required=True); turn.add_argument("--move", required=True); turn.add_argument("--why", required=True)
    args = parser.parse_args()
    {"new": cmd_new, "show": cmd_show, "turn": cmd_turn, "engine": cmd_engine, "report": cmd_report, "candidates": cmd_candidates}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
