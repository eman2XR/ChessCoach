# Watch a Real Chess lesson

On the home screen, refresh Today's lesson, open **One move before mate** and choose **Watch**. Practice still starts the original exercise. The play rectangle on a daily lesson opens Watch from the current example.

Watch plays the game, restores the position, then plays a coached alternative on the same board. Pause holds at a narration boundary. Replay restarts the current example and continues through the rest. Practice takes you back to the starting position for the current example. End leaves the lesson. Watching to the end marks the lesson complete without logging a correct puzzle attempt.

## Building and installing locally

Use the checkout containing this file. Keep any existing local changes and signing settings. Run `xcodegen generate --spec project.yml` and follow the platform-specific build and install commands in [README](../README.md) with your paired device and local signing configuration. The optional internal project needs its own private dependencies. The hosted build uses only the public project.

GitHub Actions runs **Real Chess** on macOS for app changes on main and the guided-lessons branch. It can also be dispatched manually on main. It runs CoachCore tests, builds both device targets, and saves unsigned Debug app bundles for seven days. Use a local signed build for installation. No developer signing secrets or headset access are needed on the hosted runner.

## On-device checks

1. Open Watch with voice enabled. Black's h-pawn moves first. After four half-moves the pieces return to the starting position. The c-pawn fork follows. Listen for one comment per move.
2. Pause during speech, wait for the line to finish, then resume. Replay should start at the original position with no ghost captures.
3. On the third example the board turns to White. Choose Practice, verify the queen is on g2, and play queen to h1.
4. Restart Watch and let the last example finish. Check the lesson is marked done. End during a replay and verify no tutorial move appears in the new game.
5. Reopen the lesson offline after syncing and check that Watch still works with system speech.

## Writing a walkthrough

Keep the original daily JSON fields for Practice. On the root and each example add optional fields as shown in [the worked lesson](../lessons/2026-12-19-before-the-queen-lands.json).

- `teach` introduces the position. `recap` closes it.
- `gameLine` and `show` each start from the same FEN. Use legal UCI moves for both sides, up to 32 half-moves per line. Start `show` with the first solution. Never join alternative answers together.
- `gameNotes` and `showNotes` give one complete spoken line per half-move. Include the move in the line. Omitted notes default to spoken notation. Optional `mistake` follows the game line.
- Without a full demonstration Watch shows the first answer and explains it. For existing lessons, change the index entry's `updated` timestamp when revising a file so devices download the new version.
