# Wuber HUD project rules

For Wuber HUD and Wuber HUD Companion. Lightly borrowed from Wuber's own project rules. Keep it fast: every check together takes under a minute.

## 1. Ground rules

1. **Hands off Wuber.** Never change Wuber's files, code, saved data or settings directly. Read what it knows, and act only through the functions of Wuber's own listed in section 4.
2. **No load on Wuber's network.** Never send on the prefix `WUBER` or in Wuber's channels.
3. **Own prefix only.** New add-on messages go on `WuberHUD`, as a whisper to one player. Never a broadcast. Two older prefixes stay (section 4).
4. **Few, small messages.** Under 255 bytes, and no more than one a second from each sender. Send only when something has changed.
5. **No automation across accounts.** Windows may share information. Nothing done in one window may press, cast, trade or move in another.
6. **The player does the clicking.** Never cast, accept a trade, send mail or buy for the player.
7. **Respect people.** No hidden collecting of other players' details, and none in bug reports or screenshots.
8. **Names and art.** Nothing of ours is called "Helper". Don't copy Wuber's art or logo. Always say it's unofficial, and link back to Wuber.
9. **Put back what we borrow.** Anything of the player's that we change for a while (graphics, interface, messages) returns to exactly what it was, also after a `/reload` or a crash.
10. **Off by default** for anything that gives away gold, messages other players or changes the player's game settings.

## 2. Code rules (Lua 5.1)

1. **Locals:** the game allows 200 active in one function and 60 upvalues. The HUD's main file is close to the limit, so new features go inside their own `;(function() ... end)()` block.
2. **No accidental globals.** Every global we read or write is listed in `tools/globals.json`. A new one needs a reason.
3. **Order matters.** A local helper must be defined above the code that uses it. Otherwise it's silently a missing global.
4. **Handlers under pcall.** New event, timer and Wuber callbacks must not be able to break the rest of the HUD.
5. **Nil-safe.** Wuber may be missing, older, or the Community Edition. Check that a function exists before calling it.
6. **Secret values.** Anything from chat, units or casts goes through `W.Plain`, `W.Str` or `W.Num` first.
7. **Combat.** Nothing protected is touched in combat.
8. **Text for players** goes through `L["..."]`, as whole sentences with `%s` and `%d` where you can. `Locale.lua` says what stays out. Never use `L` text in a comparison or as a key. Write amounts of money with coin icons or the word "gold".

## 3. Release checklist

1. Bump the version in the `.toc`.
2. Add the change to `CHANGELOG.md`, in the players' words.
3. Run `python3 tools/check.py`. Everything must pass.
4. Install it in the add-ons folder and test in the game. Tim confirms.
5. Push to GitHub and close the issues it fixes.
6. CurseForge: one upload a day at most, unless a bug is serious. Build the zip with `python3 tools/check.py --package`, which refuses if a check fails.
7. Check that the CurseForge description still says what the add-on really sends.

## 4. Exceptions today

Listed so that they're decided on, not forgotten. Nothing may be added here without asking Tim.

| What | Why it's there |
| --- | --- |
| Prefix `WUBERHUD` | The Companion's link between your own two characters, from before the one-prefix rule. Differs from `WuberHUD` only in capitals |
| Prefix `WUBERHUDGIFT` | Free rides shared between your own two summoners |
| `DR.SetPrice` | Changes your price, when you click |
| `DR.GiftRide`, `D.GiveRide` | Gives a free ride by itself, if you've turned free rides on |
| `DR.SetTemplate` | Your thank-you and tip messages, if you picked a wording in the HUD. Your own words are kept and can be restored |
| Older handlers without pcall | Most event and timer handlers from before these rules |
| Free-ride whisper to riders | Follows from turning free rides on. It has no switch of its own |
| The Life Tap button (`SecureActionButtonTemplate`) | The game's own secure button: one click of the player, one Life Tap. The HUD only decides whether it can be clicked, never clicks it. Asked for by Tim, 2 January 2027 |
| The global `T` | A slip: several tablet apps look for Wuber's fonts under a name that's out of reach there, so they use the game's plain font. Fixing it changes how they look, so it waits for its own version |

## 5. Tests

`lua tests/run.lua` (the check script runs it too) loads the real HUD in a very small stand-in for the game and tests what it decides and sends: price steps and the 10-minute settle, the ride count and free rides, the `!free` answer, sharing between two summoners, the free-ride whisper, and the scout. It doesn't test how anything looks. A bug that costs players gold gets a test before it's fixed.
