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
   to be coached), their lesson attempts by theme, and the positions scheduled to come back. Let the notes shape the
   lesson: a stated goal or struggle beats a small statistical edge. The headset already builds a review of every
   new game and a training plan by itself, so the daily lesson should go deeper than those: a pattern across games,
   a plan or a technique, explained like a coach who knows them. Look at the newest games first (the last 7 days count
   most) and at what was already published (`daily.py history`). Don't repeat the previous two lessons' theme
   unless it is still clearly the biggest problem; if you repeat it, use new positions and say why.
4. Think it through like a coach. Pick one idea that would have saved the most points recently. Group mistakes by
   what actually went wrong, not just the tag: read `refutation`, `refutationInWords`, `topLines` and `bestInWords`
   for each candidate position. Tags can be wrong; trust the lines.
5. Choose 3 to 5 positions from the player's own games that show that idea, newest first, plus 1 to 3 puzzles on
   the same idea from `daily.py puzzles THEME RATING` (themes: hanging_piece, missed_tactic, allowed_tactic,
   missed_threat, missed_mate, allowed_mate, back_rank, endgame_technique, undeveloped_pieces, early_queen).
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
- The coach in the app plays the other side, so in explanations write about the opponent's pieces as "your
  opponent's"; the app turns that into first person.
- Plain spoken English: say moves in words ("knight to f3"), one or two short sentences per explanation, no symbols.
- Habit tips should fit the game length: in blitz, a two-second check of what the opponent's last move attacks.

## When nothing is new

If there are no new games since the last lesson, still publish one: revisit the biggest open weakness with
positions not used before, or the curriculum topic it relates to. Say in the concept that it's a review day.
