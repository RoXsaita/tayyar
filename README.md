# Tayyar (طيار)

A voice pilot for the Mac, built on Claude computer use. It copies the public behaviour of OpenAI's Skydive (launched 14 Dec 2026): you talk, it sees the screen and moves the mouse and keyboard, and it starts before you finish the sentence. No OpenAI code is used.

## Use

- **Talk:** hold the right Shift key and speak, then let go. Or tap it once, speak, and stop talking (it stops after 1.4 s of quiet). The key must be held 0.2 s alone, so typing a capital never starts it. Backup key: Control + Option + Command + Space. Set by `talkKey` (right-shift, right-option, right-command, fn) and `talkArmMs` in `~/.config/tayyar/config.json`; the code default is right-option. Right Command is Claude desktop's dictate key, and Right Option is likely a Claude Quick write hold key (its default) and is half of Claude Quick Entry's double-tap Option, and Control + Option + Space switches the keyboard language.
- **Steer:** press the hotkey again while it works, or within 2 minutes after, and say the next thing. It continues the same task.
- **Stop:** press Esc twice. During a countdown, one Esc is enough.
- It does not act until Accessibility is allowed and the Esc watcher runs.
- If you say more after it asked to send ("no, wait"), the send does not run; Claude reads the new words first.
- **Risky actions:** before it sends, posts, deletes or pays, the overlay shows a 3-second countdown. Esc stops it.
- The overlay at the top centre shows what it heard and what it does. Claude never sees the overlay.
- Menu bar icon (paper plane): dry run (real screenshots, no clicks), open the log, quit.

## How it works

1. Apple speech recognition streams partial words (on-device for English).
2. When the words stop changing for 0.6 s, it sends what it has to Claude with a screenshot, marked "still talking". Later words go in as updates beside the tool results.
3. Claude (`claude-opus-5-5`, effort low) answers with `computer_toolset_20260801` actions. Each action runs as soon as its block arrives in the stream, so a batch starts before the reply ends.
4. While you talk, it takes the first screenshot and warms the prompt cache.
   - If you name an app ("open the calculator and ..."), the app opens it at once, before the model is asked.
   - When the first clause is complete ("open my Gmail and ..."), the model starts on it. While you still talk, only opening an app or a page and looking can run; typing, clicks and keys wait for the full sentence. Setting `earlyKick: false` turns the clause start off.
   - A Gmail draft does not use Gmail's compose link (that page never saves a draft). The app opens Gmail's own new-message window and types the recipient, subject and text; Gmail saves it as a draft. It never sends.
   - The menu bar has a Model choice (Haiku 5.5, Sonnet 5.5, Opus 5.5). It is saved to the settings file.
5. `confirm_risky_action` is a custom tool. The prompt tells Claude to call it before risky actions, and a shortcut check (cmd+return, cmd+shift+d, cmd+delete) adds the countdown if Claude forgets. This is a prompt-level guard, not a hard block on clicks.

## Files

- `Sources/` Swift, one binary. `Agent.swift` (API loop, raw HTTP + SSE), `Executor.swift` (screenshots, mouse, keys), `Input.swift` (speech, hotkey, Esc watch), `HUD.swift`, `main.swift`, `SelfTest.swift`.
- `./build.sh` builds `~/Library/Caches/tayyar-build/Tayyar.app`; `./build.sh install` copies it to `~/Applications`.
- Settings: `~/.config/tayyar/config.json`, any of: `model`, `effort`, `locale` (`en-US`, `ar-SA`), `countdownSeconds`, `dryRun`, `glideMs`, `maxShotWidth`, `keepSessionSeconds`, `startAfterPauseMs`, `tapSilenceMs`, `fallbacks`, `showUpdates`, `earlyKick`.
- Credential: the `ant auth login` sign-in (brew install anthropics/tap/ant), token fetched at run time with `ant auth print-credentials --access-token`. A key line `ANTHROPIC_API_KEY=...` in `~/.config/capcutctl/secrets.env` wins if present. Never printed.
- Log: `~/Library/Logs/Tayyar/tayyar.log` (timings, token use and cost per round; no screenshots, no key).

## Tests

- `Tayyar --selftest` offline: all 17 actions in dry run, stream parsing, batch halt text, countdown stop, fallback boundary, request shape.
- `Tayyar --status` key present, permissions. `Tayyar --locales` speech languages. `Tayyar --shot out.jpg` one screenshot. `Tayyar --stt file.m4a [locale]` speech from a file.

## Permissions (first launch)

Microphone, Speech Recognition, Screen Recording, Accessibility. The app is signed with the stable local identity, so rebuilds keep them.

## Known limits

- Arabic speech is server-side (Apple), not on-device, so it is slower than English.
- One display (the main one).
- Each step waits for a model round trip (about 1-3 s). Skydive uses a dedicated real-time model; this uses the public API.

## Magic layer (15 Dec)

- Pointer: Tayyar's own arrow glides to each target with a spring, with a soft halo, and a label shows what it does (Click, ⌘T, ⌨ text).
- Clicks: a ripple lands where the click lands, timed to the pointer's arrival. Double-click gives two rings.
- Screen edge glow breathes while Tayyar drives.
- Caption pill at the bottom: the orb follows your voice while listening, spins while working, drains as a ring during a countdown, and draws a tick when done.
- Draw on the screen: while you talk, drag with the mouse or trackpad to circle what you mean. Claude sees your ink in its screenshot.
- Claude can draw too: the `point_out` tool circles, underlines or points at something, with a short note. It fades after 8 s.
- All animation runs in Core Animation and is never awaited, so it never delays an action. `--plain` turns it off in `--run`; `--magicdemo OUT.png` shows it without acting.
