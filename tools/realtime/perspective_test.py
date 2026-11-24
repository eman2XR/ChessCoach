"""Checks that the live voice keeps track of whose pieces are whose. It sends the model real fact messages from many
positions (made by `CoachLab --perspective-audit`), the way the app does, and checks every "my <piece> on <square>"
and "your <piece> on <square>" in its replies against the board: "my" must be the coach's piece, "your" the
student's.

Usage:
  Packages/CoachCore/.build/debug/CoachLab --perspective-audit 12
  Packages/CoachCore/.build/debug/CoachLab --print-conversation-instructions grandmaster > build/perspective/instructions.txt
  OPENAI_API_KEY=... python3 -I tools/realtime/perspective_test.py [count] [model]
"""
import asyncio
import json
import os
import random
import re
import sys
from pathlib import Path

import websockets

ROOT = Path(__file__).resolve().parents[2]
COUNT = int(sys.argv[1]) if len(sys.argv) > 1 else 40
MODEL = sys.argv[2] if len(sys.argv) > 2 else "gpt-realtime-2.1-mini"
PIECES = {"k": "king", "q": "queen", "r": "rook", "b": "bishop", "n": "knight", "p": "pawn"}
MENTION = re.compile(r"\b(my|your)\s+(king|queen|rook|bishop|knight|pawn)\s+on\s+([a-h][1-8])", re.I)


def board(fen):
    """Square name to (color, piece) for a FEN."""
    squares = {}
    for rank_index, row in enumerate(fen.split()[0].split("/")):
        file = 0
        for char in row:
            if char.isdigit():
                file += int(char)
                continue
            squares[f"{'abcdefgh'[file]}{8 - rank_index}"] = ("white" if char.isupper() else "black", PIECES[char.lower()])
            file += 1
    return squares


def board_now(fen, coach):
    pieces = board(fen)
    mine = ", ".join(f"{kind} {square}" for square, (color, kind) in sorted(pieces.items()) if color == coach)
    theirs = ", ".join(f"{kind} {square}" for square, (color, kind) in sorted(pieces.items()) if color != coach)
    return json.dumps({"coach_plays": coach, "your_pieces_as_the_coach": mine, "student_pieces": theirs})


async def ask(ws, scenario, instructions):
    """One scenario in a fresh conversation: the facts as a system message, then a reply in text."""
    await ws.send(json.dumps({"type": "session.update", "session": {"type": "realtime", "instructions": instructions,
                                                                    "output_modalities": ["text"]}}))
    message = f"[Board] {scenario['facts']}\nBoard now: {board_now(scenario['fen'], scenario['coach'])}\nSpeak to the student about this in one or two sentences, naming the pieces and their squares."
    await ws.send(json.dumps({"type": "conversation.item.create", "item": {"type": "message", "role": "system",
                                                                           "content": [{"type": "input_text", "text": message}]}}))
    await ws.send(json.dumps({"type": "response.create"}))
    text = ""
    while True:
        event = json.loads(await asyncio.wait_for(ws.recv(), timeout=60))
        if event["type"] in ("response.output_text.delta", "response.text.delta"):
            text += event.get("delta", "")
        elif event["type"] == "error":
            raise SystemExit(f"Error from the API: {event.get('error')}")
        elif event["type"] == "response.done":
            return text


async def main():
    scenarios = json.loads((ROOT / "build/perspective/scenarios.json").read_text())
    instructions = (ROOT / "build/perspective/instructions.txt").read_text()
    random.seed(3)
    sample = random.sample(scenarios, min(COUNT, len(scenarios)))
    checked, wrong, examples = 0, 0, []
    headers = {"Authorization": f"Bearer {os.environ['OPENAI_API_KEY']}"}
    for index, scenario in enumerate(sample):
        url = f"wss://api.openai.com/v1/realtime?model={MODEL}"
        async with websockets.connect(url, additional_headers=headers, max_size=None) as ws:
            while json.loads(await ws.recv())["type"] != "session.created":
                pass
            reply = await ask(ws, scenario, instructions)
        pieces = board(scenario["fen"])
        for owner, kind, square in MENTION.findall(reply):
            expected = scenario["coach"] if owner.lower() == "my" else ("black" if scenario["coach"] == "white" else "white")
            actual = pieces.get(square.lower())
            checked += 1
            if actual != (expected, kind.lower()):
                wrong += 1
                examples.append(f"said \"{owner} {kind} on {square}\" but {square} holds {actual}: {reply}")
        print(f"{index + 1}/{len(sample)}: {reply[:140]}")
    print(f"\n{checked} piece mentions in the replies, {wrong} with the wrong owner or piece")
    for example in examples[:15]:
        print("  " + example)


if __name__ == "__main__":
    asyncio.run(main())
