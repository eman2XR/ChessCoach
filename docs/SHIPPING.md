# Shipping Real Chess to other people

The app itself is ready for someone new: a first-run welcome, a beginner level when there's no chess.com account,
no personal defaults, no Apple-internal code in the shareable build, a privacy manifest, an icon and an
acknowledgements page. These are the remaining items, none of which code can settle.

## Decisions to make

1. **Stockfish is GPL-3.0.** It is compiled into the app binary, so distributing the app means distributing it
   under the GPL: anyone who gets the app is entitled to its complete source under the same license.
   - Sharing with friends or colleagues through ad hoc installs or TestFlight works, as long as the source is
     available to them under GPL-3.0 (this repository, minus the personal data below).
   - The App Store is contested ground for GPL code from many contributors. Get advice through Apple's open source
     review before planning an App Store release.
   - The alternative is a permissively licensed engine, which is a large change and a weaker opponent.
   - Confirm the license of the two NNUE networks in `RealChess/Resources/Engine` (they come from
     official-stockfish/networks).
2. **GenAIBridge never ships.** `project.yml` builds without it; only `project.internal.yml` adds it. Claude for
   other people means their own Anthropic key, entered under Settings, Coach and voice, Keys.
3. **Signing and the bundle identifier.** The project is ad hoc signed with `com.emanuelapple.RealChess`. TestFlight
   or App Store distribution needs a development team, a final bundle identifier and provisioning. With a real team
   the keychain works; ad hoc builds keep keys in a data-protected file instead.

## Before sharing the source

The repository holds personal data and settings that shouldn't go to other people:

- `data/`, `lessons/` and `progress.md`: your games, opponents' usernames and results.
- `tools/daily/daily.py` and `tools/sync/sync.py`: your chess.com username, the `eman2XR/ChessCoach` repository and
  your headset's device identifier.
- `Packages/CoachCore/Sources/CoachLab/main.swift` (a default username) and `CoachLab/LabCoach.swift` (a local token
  script path), in the Mac-only lab tool.
- `README.md` mentions the username and the private repository.

A clean public repository (the app, CoachCore, Vendor and the asset tools) with the data kept in a separate private
one avoids all of these.

## Worth checking

- **Anthropic API settings with a personal key.** `ClaudeClient` sends `anthropic-version: 2026-10-21`, a beta header
  and `fallbacks` for the direct API; these have only been used through GenAIBridge so far.
- **chess.com contact details.** chess.com asks API clients to put contact details in the User-Agent. It currently
  says `RealChess/1.0 (chess coach app for Apple Vision Pro)`; add a support address or URL before wide use.
- **Privacy answers.** The manifest declares no tracking and no collected data. With the player's own keys, their
  questions and, in live mode, their voice go to OpenAI or Anthropic under their own accounts, as the microphone
  description says; make sure the App Store privacy answers and the description agree.
- **The icon** is drawn by `tools/icon/make_icon.py` (walnut, a brass ring and a knight). Replace the layers in
  `RealChess/Resources/Assets.xcassets/AppIcon.solidimagestack` for a designed one.
