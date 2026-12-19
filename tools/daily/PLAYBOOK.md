# Daily lesson playbook

Each morning, study the player's newest chess.com games (user `eman2xr`, mostly 5-minute blitz, around 1100-1150)
and publish one lesson that targets the thing most worth fixing right now. The Vision Pro app reads it from
`lessons/` in the private GitHub repo `eman2XR/ChessCoach` and shows it as "Today's lesson".

## Steps

1. `cd Packages/CoachCore && swift build` (with `DEVELOPER_DIR=/Applications/Xcode4.app/Contents/Developer`), so the
   pipeline can run CoachLab.
2. `python3 tools/daily/daily.py fetch`, then `python3 tools/daily/daily.py report`. The report reviews only games
   not yet in `build/daily/reviewed.json`, so it is quick after the first run. Run it in the background; a first run
   over 60 games takes about half an hour.
3. Read the summary it prints and `build/daily/report.json`, and the coach's notebook in `build/daily/notebook.json`
   (copied from the headset by `fetch`): what the player told the coach (goals, what they find hard, how they like
   to be coached), their lesson attempts by theme, and the positions scheduled to come back. Also read the questions
   the player asked the coach out loud (`daily.py questions`, downloaded by `fetch` from `questions/` in the repo):
   each has the position, the lesson or game it came from and the answer they got. A question shows what they don't
   yet see, and a wrong or vague answer is worth a lesson that explains it properly. Let the notes and questions
   shape the lesson: a stated goal, struggle or repeated question beats a small statistical edge. The headset already builds a review of every
   new game and a training plan by itself, so the daily lesson should go deeper than those: a pattern across games,
   a plan or a technique, explained like a coach who knows them. Look at the newest games first (the last 7 days count
   most) and at what was already published (`daily.py history`). Don't repeat the previous two lessons' theme
   unless it is still clearly the biggest problem; if you repeat it, use new positions and say why.
4. Think it through like a coach. Pick one idea that would have saved the most points recently. Group mistakes by
   what actually went wrong, not just the tag: read `refutation`, `refutationInWords`, `topLines` and `bestInWords`
   for each candidate position. Tags can be wrong; trust the lines.
5. Choose 3 or 4 positions in all: 2 or 3 from the player's own games that show that idea, newest first, plus one
   puzzle on the same idea from `daily.py puzzles THEME RATING` (themes: hanging_piece, missed_tactic,
   allowed_tactic, missed_threat, missed_mate, allowed_mate, back_rank, endgame_technique, undeveloped_pieces,
   early_queen). A lesson should take about five minutes (three to seven): the player asked for that on 2026-12-04,
   and the app stops a lesson after the position that runs past five minutes, so positions past that are never seen.
6. For every position, check the explanation against the engine before writing it:
   `Packages/CoachCore/.build/debug/CoachLab --explain-refutation "FEN" UCI` shows what follows a move. Never claim
   something the lines don't show.
7. Write the lesson to `build/daily/lessons/<id>.json`, run `python3 tools/daily/daily.py check <file>`, fix any
   failure, then `python3 tools/daily/daily.py publish <file>`. Publishing verifies again and uploads through the
   GitHub API (no local git commit, so commit signing doesn't block it).

## Lesson format

```json
{
  "id": "2026-11-23-loose-pieces",
  "date": "2026-11-23",
  "title": "Loose pieces in blitz",
  "summary": "One line for the list: what you saw in the games, with numbers.",
  "theme": "hanging_piece",
  "category": "daily",
  "minRating": 0,
  "maxRating": 3000,
  "concept": "Spoken when the lesson starts: what happened in their games this week and the idea that fixes it. Two or three sentences.",
  "goal": "Find the best move.",
  "fen": "FEN of the first position (the player to move)",
  "solution": ["uci of every move that counts as right; the app also accepts any move Stockfish rates as good"],
  "explanation": "Said after the move is found: why it works and what went wrong with the move played in the game.",
  "firstIntro": "Where the first position came from: game, opponent, move number, what they played and how fast.",
  "played": "SAN of the move played in the game",
  "examples": [
    { "fen": "...", "solution": ["..."], "explanation": "...", "intro": "...", "played": "..." },
    { "fen": "...", "solution": ["..."], "mateIn": 2, "explanation": "..." }
  ]
}
```

- Use `mateIn` only for forced mates; the app then requires mate and plays the defence.
- An answer of three or more moves (the player's move, the reply, the player's next move) is a line: only the listed
  moves count, and the app plays the replies. Use it for plans and openings, where Stockfish rates many moves as
  good; a single-move answer accepts any move Stockfish rates as good. `show` is a line the board plays while the
  explanation is read; it starts with the answer's last move.
- Teach, don't only test (the player asked for this on 2026-12-13). Give each position `teach`: the tactic named and
  explained in two or three plain sentences (what it is, how to spot it), ending with the prompt ("Find the mate in
  one."); the intro then only says where the position came from and what they played. Give `mistake` and `gameLine`:
  what went wrong in their game, said while the board plays their move and what followed (`gameLine` is UCI from the
  position, starting with their move). The `explanation`, said after the move is found, says why it works. With this
  much talk, three positions make a five-minute lesson.
- Give each position `facts`: two to four short sentences the voice can use when the player asks about it, such as
  what the move from their game runs into, the tempting wrong moves and their scores, and lines the explanation
  names. Check every one with the engine; the voice repeats them as true. The app also works out facts for the moves
  a question names, and `daily.py questions` prints the facts each answer was given.
- The coach in the app plays the other side, so in explanations write about the opponent's pieces as "your
  opponent's"; the app turns that into first person.
- The player finds spoken coordinates hard to follow. Start with the piece, its job and a visual landmark. Prefer “your rook behind the pawn” or “the empty corner beside the king”. Keep coordinates in the solution and facts. In narration, use a square only to resolve ambiguity, one at a time, written as a single token like f6 so the board can highlight it. Apply this to hints, watch notes and recaps too.
- Plain spoken English: say moves in words ("knight to f3"), one or two short sentences per explanation, no symbols.
- Keep it short enough for five minutes: the concept in two sentences (about 45 words), each intro under 30 words
  and each explanation under 45. `daily.py check` estimates the length from the spoken words (2.3 words a second,
  measured on the phone) and 35 seconds per position, and fails a lesson estimated over 5.5 minutes.
- Habit tips should fit the game length: in blitz, a two-second check of what the opponent's last move attacks.

## When nothing is new

If there are no new games since the last lesson, still publish one: revisit the biggest open weakness with
positions not used before, or the curriculum topic it relates to. Say in the concept that it's a review day.
