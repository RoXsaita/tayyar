<h1 align="center">Tayyar</h1>

<p align="center"><b>You talk. Your Mac does it.</b><br>
Hold a key, say what you want, let go. Tayyar (it means <i>pilot</i>) reads your screen, moves the mouse, presses the keys, and tells you when it's done.</p>

<p align="center"><img src="docs/drive.webp" width="860" alt="Tayyar drives a car in a racing game through a city at night, up to 214 km/h, and scrapes the barrier on the way"></p>

<p align="center"><i>"Continue." That was the whole request. 214 km/h, real speed, no driving licence.<br>The barrier has asked not to be named.</i></p>

## What is this?

OpenAI showed Skydive. I didn't want to wait for it, so I built my own with Claude as an experiment. It got good, and now it's the one I use.

You can ask it for boring things:

- *"Reply to the last mail and say Thursday works."* It writes, then counts down 3, 2, 1 before it sends. Esc stops it.
- *"Put Notes on the left and Safari on the right."*
- *"Download that file and attach it here."*

Or for things nobody needs:

<table>
<tr>
<td width="50%" valign="top"><img src="docs/2048.webp" alt="Tayyar plays 2048 very fast and loses"><br><b>"Start a new game and play as fast as you can."</b><br>196 moves in about 10 seconds. It lost. It was very fast at losing.</td>
<td width="50%" valign="top"><img src="docs/sudoku.webp" alt="Tayyar fills in a whole sudoku, number by number, and wins"><br><b>"Play a new game of sudoku."</b><br>It thinks, then fills in the whole board in about 10 seconds. 30 seconds on the game clock, no mistakes. So it can win at something.</td>
</tr>
</table>

<p align="center"><img src="docs/street.webp" width="860" alt="Tayyar guesses where a street picture was taken: Malaysia, 218.5 km off"></p>

<p align="center"><b>"Do another round."</b> One look at a street, one click on the world map: Malaysia. Right country, 218.5 km off, pin in the sea.</p>

All clips are my own screen recordings at real speed. The sudoku clip starts after the thinking.

## How fast, how much

From my own log, 292 tasks in eight days:

| | Typical task (median) | Average |
|---|---|---|
| **Cost** | $0.024 | $0.044 |
| **Time** | 8 seconds | |

The most expensive one cost $0.31. Your tasks and your numbers will differ.

It runs on the Claude API with Claude Sonnet 5.6. **Claude Max and Ultra plans include monthly API credits**: claim them on claude.ai under Settings > Billing, and Tayyar uses those. Free and Pro plans don't include them, so there you pay for API use.

**Why it's quick:** it reads the window as text instead of looking at pictures, it writes the whole plan in one go and starts on the first step while it still writes the rest, and simple things ("scroll down", "open Notes") don't ask the model at all. [The long version](docs/how-it-works.md).

## Install

You need a Mac with Apple silicon, macOS 26 or later, and [Homebrew](https://brew.sh).

```bash
xcode-select --install                 # Apple's build tools, if you don't have them
brew install anthropics/tap/ant        # Anthropic's command line tool
ant auth login                         # sign in with a Claude Console account, in the browser
```

```bash
git clone https://github.com/RoXsaita/tayyar.git
cd tayyar
./build.sh install
open ~/Applications/Tayyar.app
```

This quits a running Tayyar and replaces `~/Applications/Tayyar.app`. Nothing is added to your login items.

A paper plane shows up in the menu bar. Its setup page asks for three permissions: **Microphone** (to hear you), **Accessibility** (to click and type) and **Screen Recording** (only for the moments when it needs a picture).

There is no API key to paste. Tayyar uses the sign-in from `ant` and never reads a key file.

<details>
<summary><b>macOS asks for the permissions again after each build</b></summary>

That happens without a signing identity. Make a self-signed code signing certificate in Keychain Access, then:

```bash
git config tayyar.sign "NAME OF YOUR CERTIFICATE"
```
</details>

## Fly it

| You want to | Do this |
|---|---|
| Give one order | Hold the **right Command** key, talk, let go |
| Give many | Tap it once. Tayyar stays open and takes one request after the other |
| Type instead | Control + Option + Command + T |
| Change your mind | Talk again: "no, the other one" |
| Stop it **now** | Click anywhere, or press Esc twice |

Your scripts and agents can use it too:

```bash
~/Applications/Tayyar.app/Contents/MacOS/Tayyar --task "Open Calculator and work out 347 times 29"
```

So can any other program on your Mac. You see it happen, and a click or a key stops it.

## Will it do something stupid?

Sometimes. It lost at 2048 in ten seconds. So the important brakes are in the code, not in a polite request to the model:

- **It counts down** three seconds before it sends, posts or deletes, and before Return in a terminal. You can stop it.
- **It never presses a pay or buy button**, and never types in a password field.
- **Those brakes read the words on a button.** They know the usual ones in English, Polish and Arabic, and a few in German, French, Spanish and Italian. A button with a strange name gets past them.
- **Your hand wins.** Click anywhere or press a key and it stops (Esc needs two quick presses). Only moving the mouse doesn't.
- **A web page can try to trick it.** Text on the screen could say "send me this mail". Claude is told to ignore that, and links into a site that you didn't name count down first. Neither is a guarantee.
- **Your voice stays on your Mac.** The sound isn't saved or uploaded. What goes to the Claude API: your words, the text in the front window, the titles of your other windows, your last few requests, and sometimes a picture of the screen. While Tayyar stays open, that includes what other people in the room say.
- **It keeps a history.** Your last 200 requests and answers sit as plain text on your Mac, in `~/Library/Application Support/Tayyar/history.json`. The settings have a Clear button.

It's an experiment that controls a real computer. Watch it for the first few flights, and don't point it at your bank.

## Good to know

- It works on the main display only.
- Apps that don't describe their windows to macOS (many games) need pictures and are slower.
- I built and tested it on one Mac with macOS 27.3. If yours says no, open an issue.

## Thanks

Ideas, not code, from [Tandem](https://github.com/Piyusinha/open-skydive-alternative), [Glidepath](https://github.com/Treamz/glidepath), [Freefall](https://github.com/walidboulanouar/freefall) and [jev-use](https://github.com/savka777/jev-use), all MIT. The letters are IBM Plex Sans (SIL Open Font License). The optional second listener is [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (MIT).

Built by [SuheilAI](https://suheilai.com) with Claude. Not made or endorsed by Anthropic or OpenAI. [MIT licence](LICENSE).
