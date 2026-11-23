"""Checks the Realtime API session setup the app uses: configures a session with the coach's tools, asks a question
as text, answers the model's tool calls with canned results, and prints the events and transcripts.

Usage: OPENAI_API_KEY=... python3 -I tools/realtime/probe.py [model]
"""
import asyncio
import base64
import json
import os
import sys

import websockets

MODEL = sys.argv[1] if len(sys.argv) > 1 else "gpt-realtime-2.1"
INSTRUCTIONS = open(sys.argv[2]).read() if len(sys.argv) > 2 else "You are a chess coach. Check facts with the tools before answering."
QUESTION = sys.argv[3] if len(sys.argv) > 3 else "Should I play bishop takes f7 check here?"
CONTEXT = sys.argv[4] if len(sys.argv) > 4 else None
TOOLS = [
    {"type": "function", "name": "get_position", "description": "The current game: position, moves so far, whose turn, evaluation.",
     "parameters": {"type": "object", "properties": {}}},
    {"type": "function", "name": "show_move", "description": "Shows a move on the board.",
     "parameters": {"type": "object", "properties": {"move": {"type": "string"}, "position": {"type": "string", "enum": ["now", "before_my_last_move"]}}, "required": ["move"]}},
    {"type": "function", "name": "explain_my_move", "description": "Your own last move as the student's opponent: what it does and whether it was your best.",
     "parameters": {"type": "object", "properties": {}}},
    {"type": "function", "name": "analyze_move", "description": "Stockfish's verdict on a move the student asks about.",
     "parameters": {"type": "object", "properties": {"move": {"type": "string"}}, "required": ["move"]}},
]
CANNED_OVERRIDE = os.environ.get("PROBE_TOOLS")
CANNED = {
    "show_move": {"shown": True},
    "explain_my_move": {"move": "Bb4", "in_words": "bishop to b4", "you_play": "black", "what_it_does": ["the bishop on b4 pins the knight on c3 to the king"],
                        "engine_view": "This was the engine's top choice."},
    "get_position": {"you_play": "white", "turn": "yours", "moves": "1. e4 e5 2. Nf3 Nc6 3. Bc4 Nf6", "evaluation": "+0.3"},
    "analyze_move": {"move": "Bxf7+", "verdict": "blunder", "evaluation_after": "-1.8", "best_move": "Ng5",
                     "what_happens": "Black's king on e8 can take your bishop on f7, and you are a piece down."},
}


if CANNED_OVERRIDE:
    CANNED.update(json.loads(CANNED_OVERRIDE))


async def main():
    url = f"wss://api.openai.com/v1/realtime?model={MODEL}"
    headers = {"Authorization": f"Bearer {os.environ['OPENAI_API_KEY']}"}
    audio_bytes = 0
    async with websockets.connect(url, additional_headers=headers, max_size=None) as ws:
        async def send(event):
            await ws.send(json.dumps(event))

        asked = False
        while True:
            event = json.loads(await asyncio.wait_for(ws.recv(), timeout=60))
            kind = event["type"]
            if kind not in ("response.output_audio.delta", "response.output_audio_transcript.delta", "response.function_call_arguments.delta"):
                print("event:", kind)
            if kind == "session.created":
                await send({"type": "session.update", "session": {
                    "type": "realtime",
                    "instructions": INSTRUCTIONS,
                    "tools": TOOLS, "tool_choice": "auto",
                    "audio": {
                        "input": {"format": {"type": "audio/pcm", "rate": 24000}, "transcription": {"model": "gpt-4o-mini-transcribe"},
                                  "turn_detection": {"type": "semantic_vad", "eagerness": "low", "create_response": True, "interrupt_response": True}},
                        "output": {"format": {"type": "audio/pcm", "rate": 24000}, "voice": "cedar", "speed": 0.9},
                    }}})
            elif kind == "session.updated" and not asked:
                asked = True
                if CONTEXT:
                    await send({"type": "conversation.item.create", "item": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": CONTEXT}]}})
                await send({"type": "conversation.item.create", "item": {"type": "message", "role": "user",
                            "content": [{"type": "input_text", "text": QUESTION}]}})
                await send({"type": "response.create"})
            elif kind == "response.function_call_arguments.done":
                print("  tool call:", event["name"], event.get("arguments"))
                await send({"type": "conversation.item.create", "item": {"type": "function_call_output", "call_id": event["call_id"],
                            "output": json.dumps(CANNED.get(event["name"], {}))}})
                pending_tool = True
            elif kind == "response.output_audio.delta":
                audio_bytes += len(base64.b64decode(event["delta"]))
            elif kind == "response.output_audio_transcript.done":
                print("  coach said:", event["transcript"])
            elif kind == "response.done":
                output = event["response"].get("output", [])
                if any(item.get("type") == "function_call" for item in output):
                    await send({"type": "response.create"})
                else:
                    print(f"  audio received: {audio_bytes / 48000:.1f} s")
                    return
            elif kind == "error":
                print("  error:", event["error"].get("message"))
                if "session" in event["error"].get("param", "") or not asked:
                    return

asyncio.run(main())
