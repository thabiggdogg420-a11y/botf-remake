# -mudd cheats (schema 28)

Simon's ruling, 1 Dec 2026, after a tester (createddreams, 29 Nov, 0.1.597) reported that the original game's `-mudd` launch flag did nothing in the remaster.

## What the original did, and how sure we are

**Every source below is a fan or cheat-listing site. There is no primary source (no manual, no developer text, no disassembly) in this research.** The sites agree with each other, which is the only support. Nobody here has run the original with the flag in this lane.

| Item | What the sites say | Sources | Confidence |
|---|---|---|---|
| Launch flag `-MUDD` | Start `Trek.exe -MUDD` (space before the dash; case-sensitive; outside the quotes in a shortcut target). Named for Harry Mudd. | TrekCore, Armada Fleet Command, cyberly | High that the flag existed and enabled cheat keys |
| F9 | "100% research points distributed among current projects" | TrekCore, Armada Fleet Command, cyberly (the last words it "+100% to overall research") | Key: medium-high. Exact effect: medium (see below) |
| F10 | +10,000 credits | all three | Key and effect: medium-high |
| F11 | Reveal the full map (cyberly: "Reveal Map on/off", a toggle) | all three | Key: medium-high. Toggle versus one-way: low |
| `-bones`, `-kirk`, `-gorn`, `-picard` | Play the intermission slides (alliance formed, planet destroyed, game lost, galaxy dominated). The sites disagree on which of `-gorn` and `-picard` is "lost" and "won". | same | Not cheats; not implemented |
| "Instant build" or other keys | None found. TrekCore's research tip about pressing F9 and F10 together is garbled and describes no build cheat. | TrekCore | None exist in the sources |

Sources: gaming.trekcore.com/birthofthefederation/cheats.html; armadafleetcommand.com/botf/cheats; cyberly.org/game-cheats/pc/star-trek-birth-of-the-federation.html; a GameRevolution and a CheatCC listing carried the same three keys (CheatCC returned 403 to our fetch, so it was seen in search results only).

## What the remaster does

Launch the PC game with `-mudd` or `--mudd`. Without it no cheat path is reachable: the core refuses the command, the keys do nothing special, and nothing about the game changes.

| Key | Cheat | Mapping decision |
|---|---|---|
| F9 | Finish research | Each of the six fields that has research allocated to it (the funded "current projects") gains the points it needs for its next level. The points count as gained, so the research ledger balances. Press again for the next level. An unfunded field is not touched. The original's exact rule is not known; this is the sensible reading of "100% of the research points of current projects". |
| F10 | 10,000 credits | Added to the treasury, as the sites say. Capped at the core's balance limit. |
| F11 | Reveal map | Every sector becomes explored for the player. One-way, not a toggle: the game's fog rule has no stored "hidden" copy to return to, and one site's "on/off" is the only mention. |

Key clash: in the remaster F9 opens Saves and F10 opens Settings. While `-mudd` is on, those two moved to **Shift+F9** and **Shift+F10**, and the in-game help and the MUDD marker's tooltip say so. Without `-mudd` nothing moves.

A small **MUDD** marker sits in the top bar while the flag is on.

## How it is built

- A cheat is an ordinary core command, `Cheat`, with `eventOption` = 1 research, 2 credits, 3 reveal map. It goes through `submit()` with its own command number and takes effect the moment it is accepted, as the original's keys did (the first build left it pending until End turn, which showed nothing on the screen; the proof run caught that). It is never left pending, so it cannot be cancelled and leaves nothing for the turn to replay. The effect is a function of the state alone, so the same command log gives the same game on native and wasm.
- `submit()` refuses `Cheat` unless `botf::cheats::enabled()`. That switch is set only by the Godot `BotfCore` singleton method `set_mudd`, called once at start-up by `app.gd` when it sees the flag. It is not a bridge method, so the browser build cannot turn it on, and a `Cheat` sent to the bridge there is refused ("Cheats are off: start the game with -mudd").
- The game is marked **cheated** the moment a cheat is accepted, and stays marked for good. The mark is saved as the optional section `MUDD 1`, written only when set, and shows as `meta.cheated` in the view. Loading a cheated save works with the flag off, and the game stays marked.
- Save schema 27 to 28. Schema 26 and 27 saves load unchanged and not cheated. A game that never used a cheat saves exactly as at schema 27 apart from the header line.
- **Fingerprints:** the save header is part of the hashed text, so every fingerprint changes with the schema number, default games included. That is accepted. The test that proves a default game is untouched compares its save body past the header against a baseline measured on main at c36a199 (`BodyHashAfterTenTurns` in `tests/scenarios/MuddTests.cpp`).

## Tests

`tests/scenarios/MuddTests.cpp` (`BotfMuddTests`): flag off refuses each cheat and leaves the game byte-identical; flag on, each cheat does its effect at once and the research ledger still validates; refusals leave the game alone; the cheated mark persists through save, load and further turns; no MUDD section without a cheat; tampered or schema-27-dressed MUDD sections are refused; schema 26 and 27 saves load; default-game body equals the schema-27 body. `web/test/bridge.test.mjs` checks the web bridge refuses a cheat.
