# How Tayyar works

The long version. Start with the [main page](../README.md).

A voice pilot for the Mac. You hold a key and talk; it reads the front window, plans the steps with Claude Sonnet 5.6, and runs them.

## Use

- **Talk:** hold the talk key (right Command; change it in Settings), speak, let go. Or tap it once: Tayyar stays open for the next requests (see "Open session"). Backup: Control + Option + Command + Space.
- **Type instead:** Control + Option + Command + T.
- **Correct it:** talk again while it works, or within 5 minutes. It continues the same conversation.
- **Stop:** Esc twice, say "stop", or click or type yourself. In a countdown one Esc, a click or a key is enough, and nothing is sent.
- **Point:** while you talk, draw with the mouse around "this".
- Menu bar paper plane: settings, setup, history, new conversation, log.

## Why it is fast

1. **Text, not pictures.** `Screen.swift` reads the front window through accessibility as a short numbered list (50 to 170 ms). The model gets a picture only when the list is almost empty or when it asks (`look`).
2. **One plan.** The model writes all steps in one tool call, one command per line. Each line runs as soon as it is written (`LineReader`). `say` ends the task with no extra round.
3. **It starts early.** When the words pause, the request starts. Nothing runs until the final words are the same; if they change, the request is dropped and is never part of the conversation. An app you name ("open Notes and ...") opens while you talk.
4. **No model for simple things.** `Instant.swift`: scroll, tabs, back, undo, volume, open an app or a site, "click Compose".
5. **Speech on this Mac.** `Speech.swift` uses DictationTranscriber (macOS 26); words are final about 0.05 s after the sound ends. Names on the screen help it.
6. **Waits only when needed.** Each step leaves a wait that the next step pays, so the last step ends at once. A second request starts if the first has no answer after 2.6 s.

## Safety, in code (not only in the prompt)

- Countdown before a button, menu item or shortcut that sends, posts or deletes; before Return in a terminal, in an editor with a terminal, or in a chat's message field; before Command+R or a Run button in a script app; before the Delete key outside a text; before an address of a site you did not name, when it is more than the front page (most pages of a short list of big sites are free). Closing a window or a tab has none. The check reads what is really under the click at that moment. `confirm` covers only the next step, and only the same kind of step.
- The checks for buttons compare words (`Guard` in `Commands.swift`): many in English, Polish and Arabic, a few in German, French, Spanish and Italian. They do not know every button.
- It never presses pay or buy buttons that it recognises, and never types or pastes in password fields (also checked with the system's secure input state).
- Text comes first: Tayyar writes a message or a post, then the 3-second countdown runs, then it sends.
- A countdown waits while you talk. A failed step stops the rest of the plan.
- Text from apps cannot close the `[screen]` block. Your words are always a block of their own.
- The log holds times, costs and code places, not what you said, typed or saw. The last 200 requests and answers stay on this Mac as plain text (`~/Library/Application Support/Tayyar/history.json`; Clear in the settings).

## Files

`Brain.swift` conversation, early requests, stream, task loop · `Commands.swift` commands, safety rules, runner · `Screen.swift` window as text, menus, windows, find, read · `Instant.swift` · `Speech.swift` · `Executor.swift` mouse, keys, apps, links, pictures · `Settings.swift` window · `TypeBox.swift` typing card and first-key catcher · `Brand.swift` colours, font, signs, live words · `Stage.swift` the one overlay window · `HUD.swift` the card · `Magic.swift` pointer and action motion · `Film.swift` draws every state to a movie without the screen (`Tayyar --film OUT.mov --stills DIR`) · `Input.swift` hot keys, Esc and take-over watcher · `main.swift` app and test commands.

The conversation is append-only: the API rejects thinking blocks when an earlier message changed.

Settings file: `~/.config/tayyar/config.json` (keys in `Config.swift`). Sign-in: `ant auth login`; the token is fetched at run time and stays in memory. No key files are read.

## Build and test

- `./build.sh` builds to `~/Library/Caches/tayyar-build`; `./build.sh install` copies to `~/Applications`.
- `Tayyar --selftest` no screen, no network, no input events. `python3 tests/make_plans.py && Tayyar --plans --file tests/plans.json` 58 requests to the real model, nothing runs (about $0.11).
- **Fewer steps (3.8):** `click "<name>"` presses the one thing with exactly this name as soon as it is there. `attach new` puts the file that this task downloaded into the message, and `attach "<path>"` a file that you named in the request. A send after that gets the usual countdown, with the name of the file.
- **For scripts and other agents:** `Tayyar --task "the whole task"` or `Tayyar --task - < task.txt`. It takes the whole text at once, does it on the real screen, prints the answer and ends with 0 (done), 1 (failed), 2 (stopped by the user), 3 (a question: give the whole task again with the answer in it) or 4 (another task has the screen). The questions and countdowns are as for spoken words. The user stops it with any key, a click or the talk key.
- The other test commands (`--plans`, `--run`, `--steps`, `--ax`, `--film`, `--stt`) are only in a test build: `TAYYAR_DEV=1 ./build.sh`. A normal build refuses them, because some act without the card and the stop key.
- `Tayyar --run "words" [--dry]` a test: as if spoken, one word each 0.26 s; `" || "` between requests continues the conversation. `--ax [--all]` reading speed. `--stt FILE`. `--status`.

## The second listener (optional): Arabic, and Arabic mixed with English

Whisper, on your Mac, in a small process of its own. It takes about 1.1 GB of memory. Without it Tayyar listens with Apple's speech recognition only.

```bash
brew install whisper-cpp ggml libomp
mkdir -p ~/Library/"Application Support"/Tayyar
curl -L -o ~/Library/"Application Support"/Tayyar/whisper-turbo-q8.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin
./build.sh install
```

Switch it off with `"arabic": false` in `~/.config/tayyar/config.json`.

## Permissions

Microphone, Accessibility, Screen Recording (only for pictures). With a code signing identity of your own (`git config tayyar.sign "NAME"`), rebuilds keep them.

## Thanks

Ideas, not code, from open source projects: Tandem (`Piyusinha/open-skydive-alternative`, text list, stable ids, one command per line), Glidepath (`Treamz/glidepath`, safety in code), Freefall (`walidboulanouar/freefall`, commands without a model), jev-use (`savka777/jev-use`, menu items). All MIT.

## Known limits

- One display (the main one).
- Apps that give no accessibility list (some games and canvases) need pictures and are slower.
- Arabic speech needs a one-time model download from Apple.
- `"arabic": false` in `~/.config/tayyar/config.json` switches the second listener off. `true`, or no line, switches it on.

The letters are IBM Plex Sans Arabic, SIL Open Font License (`Resources/fonts/IBM-Plex-Sans-Arabic-OFL.txt`).

## Open session (3.7)

Tap the talk key (right Command): the pill opens at the bottom and stays open. Say one request after the other, with no key.

- About 1.2 seconds of silence end a request. A request that comes while a task runs waits in a line of at most three.
- "Stop" stops the task. "No, ..." or "wait, ..." changes it.
- The pill closes with a tap, with Esc, after 60 seconds without a request, when a call app uses the microphone, when the screen locks or the Mac sleeps, in a password field, and after four pieces of talk in a row that were not for Tayyar. The white microphone sign next to the pill shows as long as the microphone is open.
- A step that had a 3-second countdown (send, post, delete, sign in, run in Terminal) waits for a yes here: a tap on the talk key, or a spoken "yes". While the Mac plays sound, only the tap counts. No answer in 20 seconds means no.
- Claude gets a note that the words can come from somebody else, and answers `ignore` when they are not for it.
- A click on the pill opens the typing card.
- The sound is never saved. `"stayOpen": false` in the settings file, or the switch "A tap keeps Tayyar open", brings the old tap back.

Code: `OpenTalk.swift` (what the words are, when it closes), `OpenEar.swift` (one microphone, a new speech session for each request). Checks: `--selftest`, `--open FILE.wav`, `--taptest FILE.wav`, `--judge FILE.txt` (real Claude), `--film OUT.mov --only pill`.
