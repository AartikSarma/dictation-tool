# Dictation

An open-source wrapper for dictation models that can be configured to run entirely locally on an Apple Silicon Mac. The speech is transcribed on your Mac, cleaned up by a language model, and pasted at the cursor. This can be installed either as a Swift app or using a shell script to install Homebrew packages. Requires an Apple Silicon Mac with macOS 14 or later, <a href="https://brew.sh">Homebrew</a>, and Xcode's command line tools (<code>xcode-select --install</code>).

<h3 align = "center">
  🔨 <a href="#install-the-swift-app">Install the Swift app</a>
</h3>

**Contents**

- [How it works](#how-it-works)
- [Install the Swift app](#install-the-swift-app)
- [Using it](#using-it)
- [Voice memos](#voice-memos)
- [Configuration](#configuration)
- [Choosing a cleanup backend](#choosing-a-cleanup-backend)
  - [Alternative: Apple's on-device model](#alternative-apples-on-device-model)
  - [Alternative: Claude Haiku](#alternative-claude-haiku)
  - [Switching to Parakeet](#switching-to-parakeet)
- [Alternative: Homebrew + shell](#alternative-homebrew--shell)
  - [How the shell version works](#how-the-shell-version-works)
  - [Manual install](#manual-install)
- [Privacy](#privacy)
- [Troubleshooting](#troubleshooting)
- [License](#license)

## How it works

| Step | Swift app | Homebrew + shell |
|---|---|---|
| Hotkey, recording, paste, menu bar | Dictation.app | Hammerspoon, with this repo's Lua scripts |
| whisper-server and llama-server | Bundled in the app, started and stopped by it | Installed by Homebrew, kept running by launchd |
| Models (about 7 GB) | Downloaded by the app on first run | Downloaded by `install.sh` |
| Setup | Run `install-app.sh`, then grant two permissions | Run `install.sh`, then set up Hammerspoon |
| Hotkey | One held key, such as Right Option | One held key, or a chord such as Ctrl+Alt+D |
| Updates | `git pull`, then rerun `install-app.sh` | `git pull`, then rerun `install.sh` |

- **whisper.cpp** runs OpenAI's Whisper speech recognition model on your Mac. Its **whisper-server** keeps the model loaded, so each clip doesn't wait for it to start.
- **llama.cpp** runs open language models on your Mac. Its **llama-server** runs **Gemma**, a small open model from Google, which fixes punctuation, removes filler words and applies your word list. Apple's on-device model or Claude Haiku can do this step instead (see [Choosing a cleanup backend](#choosing-a-cleanup-backend)).
- **Accessibility permission** is the macOS setting (System Settings › Privacy & Security › Accessibility) that lets an app see a held key and paste into other apps. Whichever program handles the hotkey needs it, along with the microphone permission.
- **Homebrew** is a package manager that installs command-line programs on a Mac.
- **Hammerspoon** is a free Mac automation app that runs Lua scripts; the shell route uses it for the hotkey, the menu bar icon and the paste.
- **launchd** is the part of macOS that starts background programs at login and restarts them if they stop; the shell route uses it to keep the two servers running.

## Install the Swift app

**Requirements:** macOS 14 or later, Xcode's command line tools (`xcode-select --install`) and Homebrew (from [brew.sh](https://brew.sh)). The script installs CMake with Homebrew if you don't have it.

The [`mac-app`](mac-app) folder holds Dictation.app, a menu bar app with both servers inside. Clone the repository and run the app installer:

```bash
git clone https://github.com/AartikSarma/dictation-tool.git ~/dictation-tool
cd ~/dictation-tool
./install-app.sh
```

The script checks your Mac, installs CMake if it's missing, builds the app (a few minutes the first time, while it compiles the two servers), copies it to Applications and opens it. If an older copy is there, it asks before replacing it. The app then asks for the microphone and Accessibility and downloads the two models. To update, run `git pull`, then `./install-app.sh` again.

macOS doesn't warn about an app your own Mac built. If you'd rather not build it, an unsigned copy is on the [latest release](https://github.com/AartikSarma/dictation-tool/releases/latest). See [mac-app/README.md](mac-app/README.md) for how to open an unsigned app on macOS.

For the Hammerspoon and launchd version instead, see [Alternative: Homebrew + shell](#alternative-homebrew--shell).

## Using it

- **Hold Right Option** to talk; release to paste. Presses under 0.3 s are ignored.
- **The menu bar microphone** is an outline when idle, solid red while recording and solid amber while it transcribes and cleans up. It fades while dictation is paused.
- **Its menu** switches the cleanup backend, the hotkey, sounds and the overlay. A choice is written to `config.json` straight away, changing only that line, and takes effect at once. Apple's model is greyed out until you've built its helper.
- **Servers.** The top of the menu says whether the background servers are running, stopped, or half up (for example "cleanup model stopped"). **Stop servers** shuts down the transcription server and the cleanup model and frees their memory (about 8 GB with Gemma 4 E4B); they stay off after a restart until you choose **Start servers**, which loads them again (the cleanup model takes a few seconds). While they're stopped, pressing the hotkey just flashes "Servers stopped".
- **Pause dictation** turns the hotkey off, so Right Option behaves normally, until you untick it. It stays paused across reloads and restarts. The servers keep running; stop them too if you want the memory back.
- **Launch at login** starts the app (or Hammerspoon), and with it dictation, when you log in. The servers start at login on their own unless you've stopped them.
- **The pill** near the bottom of the screen shows a red dot, your audio level and a timer while you talk, then "Working". It flashes "Done", "Raw text" (the cleanup was skipped), "No speech", "Failed" or "Servers stopped" and fades out. It never takes focus, and clicks go straight through it.
- **Text before the cursor.** When you start talking, the tool reads up to 1,000 characters before the cursor through macOS Accessibility, so the cleanup model can match names and casing and carry on an unfinished sentence without a stray capital. Whisper also gets the last few words if the vocabulary leaves room in its prompt. It never touches the clipboard or presses keys, and skips password fields. It should work in apps built on Apple's standard text views, such as Mail, Notes, Pages and TextEdit. Where an app doesn't expose its text this way, which includes many browsers and Electron apps such as Slack, it's silently skipped. The text stays on your Mac: it's off whenever the cleanup is Claude Haiku, and **Use text before cursor** in the menu turns it off altogether.
- **Right Option plus another key** (a shortcut or a typed character) cancels the recording, so Option still works normally.
- If the cleanup is slow (over 5 s), unavailable or drifts from what you said, you get the raw transcript instead of nothing.
- The text is marked "transient" on the clipboard so clipboard managers skip it, and your previous clipboard comes back half a second later.

## Voice memos

The Swift app can transcribe voice memos you record on your iPhone. Each new memo goes through the same local transcription and cleanup as dictation and is saved as a Markdown file, by default in `~/Documents/Voice Memo Transcripts`. Turn it on in the microphone menu › **Voice memos** › **Transcribe new memos**, or in Settings. The Homebrew + shell version doesn't have this feature.

**Where the recordings come from.** Pick one in the same menu:

- **From the Voice Memos app** (the default). With Voice Memos turned on under iCloud on both the iPhone and the Mac, memos sync to the Mac on their own. If new ones don't show up, open Voice Memos on the Mac. The app reads them from `~/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings`, which macOS protects, so it needs **Full Disk Access**: menu › Voice memos › **Open Full Disk Access settings…**, then turn on Dictation (use **+** to add it from Applications if it isn't listed). Memo titles come from Voice Memos' own database when it can read them; otherwise transcripts are named by date.
- **From a folder.** Share a memo from the phone (Voice Memos › ••• › Share › Save to Files) into a folder the Mac can see. The default is `Dictation Inbox` in iCloud Drive, which the app creates the first time. **Choose folder…** picks another. This needs no Full Disk Access, but you send each memo by hand.

**What you get.** One file per memo, named like `2026-12-01 1530 Grant ideas.md`, with the title, when it was recorded and how long it is, then the text in paragraphs. **Also add each to one file…** appends every transcript to a single running file as well. The menu lists the five latest; click one to copy its text, or choose **Paste … at the cursor** to put the latest where you're typing. **Transcribe a file…** does any recording you pick (drag a memo out of Voice Memos into Finder first).

**What it picks up.** Only memos that arrive after you turn the feature on, so it doesn't work through years of old ones. **Transcribe older memos** reaches back a day, a week or a month. The app checks every 30 seconds and waits until a file has been still for 20 seconds, so it doesn't read one that's still syncing. `~/.dictation/memos.json` records what's done; after three failed tries it skips a file. Delete a file's entry there to transcribe it again.

**Live dictation comes first.** A long memo goes to the transcription server in pieces of 15 to 30 seconds, cut at pauses, and to the cleanup model a few sentences at a time. No new piece goes out while you're dictating, so dictation waits at most for the one piece in flight, usually a second or two. Silent stretches are skipped, since Whisper tends to invent words for silence. Memos of up to four hours are transcribed.

**Cleanup.** Memos use the local cleanup model you chose for dictation (Gemma or Apple's model). They're never sent to Claude: with Claude chosen, memos are saved as raw transcripts. **Clean up memos** in the menu turns cleanup off for memos alone. If the cleanup fails on a paragraph, that paragraph keeps the raw transcript and a note at the top of the file says so.

## Configuration

The microphone menu covers the common settings; in the app, Settings covers the rest, and every change applies at once. In the Hammerspoon version, pause and launch at login are kept by Hammerspoon, not in `config.json`, and the servers' on/off state is kept by launchd. For the rest, edit `~/.config/dictation/config.json`, then Hammerspoon menu › Reload Config (or the microphone menu › Reload dictation config). `dictate.sh` reads the file on every run, so a change to `cleanup` takes effect on the next dictation.

| Key | Default | Notes |
|---|---|---|
| `hotkey` | `{"modifier": "rightalt"}` | Also `rightcmd`, `rightctrl`, `rightshift`, `fn`; or a chord: `{"mods": ["ctrl","alt"], "key": "d"}` |
| `min_seconds` / `max_seconds` | 0.3 / 300 | Shortest press that counts; longest recording |
| `sounds` | true | A "Tink" when recording starts |
| `restore_clipboard_after_seconds` | 0.5 | Raise it if a slow app pastes your old clipboard |
| `overlay` | true | The floating pill; `false` hides it |
| `overlay_position` | `bottom` | `bottom` centre of the screen you're working on, or `mouse` to show it by the pointer |
| `transcribe_url` | `http://127.0.0.1:8178/inference` | Same for whisper.cpp and Parakeet |
| `transcriber` | `"whisper"` | App only: `"parakeet"` runs Parakeet instead (see [Switching to Parakeet](#switching-to-parakeet)) |
| `language` | `en` | Sent to the transcription server |
| `cursor_context` | true | Read the text before the cursor for Whisper and the local cleanup models; never used with Claude |
| `vocabulary_path` | `~/.config/dictation/vocabulary.txt` | Your word list (see below) |
| `whisper_prompt_chars` | 500 | How much of the word list goes to Whisper; it keeps only about 224 tokens of prompt |
| `vocabulary` | none | Optional comma-separated terms, added after the file's |
| `cleanup` | `"llama"` | `"llama"` (local llama-server), `"apple"` (Apple's on-device model), `"anthropic"` (Claude) or `"none"` (raw transcript) |
| `api_timeout_seconds` | 5 | After this, the raw transcript is pasted. Applies to every backend. |
| `prompt_path` | `~/.config/dictation/prompt.md` | Your cleanup instructions |
| `llama_url` | `http://127.0.0.1:8179/v1/chat/completions` | llama-server's address |
| `apple_helper_path` | `~/.dictation/apple-cleanup` | The built Apple helper |
| `apple_guardrails` | `"permissive"` | `"permissive"` uses Apple's guardrails for text transformation; `"default"` uses the stricter standard ones |
| `claude_model` | `claude-haiku-5-5` | `claude-sonnet-5-5` also works (slower, better at hard cleanups) |
| `effort` | `low` | Claude's effort level; low is fastest |
| `keychain_service` | `anthropic-dictation` | Keychain item holding your Anthropic key |
| `memos_enabled` | false | App only: transcribe new voice memos (see [Voice memos](#voice-memos)) |
| `memos_source` | `"voice_memos"` | App only: `"voice_memos"` (the Voice Memos app, needs Full Disk Access) or `"folder"` |
| `memos_folder` | `~/Library/Mobile Documents/com~apple~CloudDocs/Dictation Inbox` | App only: the folder to watch with `"folder"` (this one is `Dictation Inbox` in iCloud Drive) |
| `memos_output_dir` | `~/Documents/Voice Memo Transcripts` | App only: where each transcript is saved |
| `memos_append_file` | none | App only: also add every transcript to the end of this file |
| `memos_cleanup` | true | App only: clean up memos with the local cleanup model; never Claude |

**Vocabulary.** `~/.config/dictation/vocabulary.txt` holds the names, acronyms and jargon you say often, one per line. Lines starting with `#` are comments. A line such as `cliff -> CLIF` says Whisper tends to write the first when you mean the second. The terms go to Whisper as a prompt, in file order, until `whisper_prompt_chars` is reached, so put the ones Whisper gets wrong at the top. Every term, and each `->` correction, also goes to the cleanup model as spelling hints, and it fixes a misheard word only when the context fits. The file sits in `~/.config/dictation`, outside the repo, and `vocabulary.txt` is in `.gitignore` too, so your list never ends up on GitHub. Changes take effect on the next dictation.

The default prompt fixes punctuation, joins sentences that a pause split with a stray period, removes filler words and false starts, keeps only the corrected version when you correct yourself, handles "new line" and "new paragraph", and refuses to answer questions in the dictation. Edit `prompt.md` to change any of that; every backend gets it as its instructions.

**Drift checks.** Small models follow instructions less reliably than Claude: now and then one rewords your text, answers a question you dictated, or refuses in plain text. For the two local backends, `dictate.sh` strips echoed `<transcript>` tags and `<think>` blocks, then pastes the raw transcript instead if the output is less than a third the length of a transcript of 40 or more characters, or if most of its words weren't in the transcript. 

**Speed.** On Apple silicon, a 4B model at 4 bits should write roughly 40 to 100 words a second depending on the chip, so a typical paragraph adds about a second. The system prompt is cached between calls. Long dictations take longer: a minute or more of speech may pass 5 seconds and paste the raw transcript, so raise `api_timeout_seconds` if you dictate long passages. If the total is over 3 s, the timing line shows whether transcription or cleanup is slow. For transcription, try the smaller `ggml-large-v3-turbo-q5_0.bin` model or Parakeet.

**Trying another model.** In the Hammerspoon version, download it once as in step 5 of [Manual install](#manual-install) with its own `-hf` name, put the same name on the `-hf` line of `~/Library/LaunchAgents/com.dictation.llama-server.plist`, then rerun the `bootout`, `enable` and `bootstrap` lines from step 5. `dictate.sh` doesn't name the model, so nothing else changes. Names to try:

- `unsloth/gemma-4-E2B-it-GGUF:Q4_K_M`: Gemma 4 E2B, about 3 GB.
- `unsloth/Qwen3-4B-Instruct-2507-GGUF:Q4_K_M`: Qwen3 4B, about 2.5 GB.

Each download stays in `~/.dictation/models/llama` until you delete it.

## Choosing a cleanup backend

| Backend | Extra RAM while idle | Download | Privacy | Notes |
|---|---|---|---|---|
| Gemma 4 E4B (default) | about 6 GB | about 5.4 GB | Stays on the Mac | Best local cleanup here; suits 16 GB or more |
| Gemma 4 E2B | about 3.5 GB | about 3 GB | Stays on the Mac | For 8 GB Macs; a little less careful |
| Qwen3 4B | about 3 GB | about 2.5 GB | Stays on the Mac | Another small local option |
| Apple on-device | small, managed by macOS: loaded on demand, not held by this tool | none for this tool; Apple Intelligence's own models take several GB of disk | Stays on the Mac | Needs macOS 26 with Apple Intelligence on, and its safety filters may refuse clinical text. Not yet tested on a real Mac. |
| Claude Haiku | none | none | Transcript goes to Anthropic | Needs an API key and network; costs about $0.10 per thousand dictations. Not yet tested on a Mac. |
| `"none"` (raw transcript) | none | none | Stays on the Mac | No cleanup at all |

If memory is tight, as on an 8 GB MacBook Air, try Apple's on-device model and turn off llama-server; otherwise keep Gemma 4 E4B. To turn off just llama-server and keep Whisper running:

```bash
launchctl bootout gui/$(id -u)/com.dictation.llama-server
launchctl disable gui/$(id -u)/com.dictation.llama-server
```

**Stop servers** in the microphone menu also frees llama-server's memory, but it stops Whisper too. **Start servers** brings back whatever is turned off, llama-server included.

## Alternative: Apple's on-device model

Not yet tested.

Set `"cleanup": "apple"` and the cleanup runs on Apple's built-in model through the Foundation Models framework. Like llama.cpp, nothing leaves the Mac. Unlike it, there's no model for this tool to download and no server to keep running. The model does use memory while it runs, but macOS loads it on demand and can page it out, so nothing holds about 6 GB the way llama-server does. You can stop that agent if you settle on this.

**Requirements**

- macOS 26 or later.
- Apple Intelligence turned on (System Settings › Apple Intelligence & Siri), with its models finished downloading. They take several GB of disk.
- Xcode 26 or the Command Line Tools for macOS 26 (`xcode-select --install`), to build the helper.

**Build the helper and try it**

```bash
swiftc -O -parse-as-library apple-cleanup.swift -o ~/.dictation/apple-cleanup
printf '<transcript>um so the patient uh has ARDS and the the PEEP is ten</transcript>' | ~/.dictation/apple-cleanup --instructions ~/.config/dictation/prompt.md; echo
```

You should see the cleaned sentence and a line such as `apple-cleanup: 0.80s`. If it says the model is unavailable, the reason follows (for example, Apple Intelligence is off or the model is still downloading).

**Switch** by setting `"cleanup": "apple"` in `~/.config/dictation/config.json`. Set it back to `"llama"` to compare the two on the same kind of clip; the Hammerspoon console shows each one's timing.

**How it works.** `dictate.sh` sends the helper the same message the other backends get (spelling hints plus the transcript) on stdin, and the helper uses `prompt.md` as the model's instructions. It uses the permissive guardrails Apple provides for transforming text, because the standard ones can block clinical or otherwise sensitive words in what you dictate. Temperature is 0, so the same transcript gives the same result. You get the raw transcript whenever the helper is missing, the model is unavailable, generation fails (a guardrail, the context limit, rate limiting), it takes longer than `api_timeout_seconds`, or a drift check fires.

**Why a one-shot helper.** Each dictation starts the helper fresh, which costs a few tens of milliseconds. The model belongs to macOS rather than to this program, so I expect a resident helper would save little. The exception is the first dictation after a long idle stretch, when macOS may need to load the model; Apple's advice to prewarm only when a request is at least a second away suggests loading can take about that long. If the console shows slow first runs, the fix is a small resident helper that calls `prewarm()` when you press the key.

## Alternative: Claude Haiku

Not yet tested on a real Mac.

Set `"cleanup": "anthropic"` to send the transcript to Claude Haiku 5.5.

**API key in the Keychain.** Create a key in the Anthropic Console (a separate key with a monthly spend limit is a good idea), then:

```bash
security add-generic-password -s anthropic-dictation -a "$USER" -w
```

It prompts for the key, so the key never lands in your shell history. To replace it later, add `-U`. Then set `"cleanup": "anthropic"`, and the next dictation's timing line reads `cleanup 0.8s (claude-haiku-5-5)`.

**Cost.** Each dictation sends roughly 400 tokens and gets back about 100. At Haiku 5.5's current list price ($0.10 / $0.50 per million tokens) that's around $0.10 per thousand dictations.

**Speed.** Thinking is switched off for Haiku (and set to `between_tools` for Sonnet 5.5, which can't switch it off). A slow call usually means the network.

**Privacy.** The key is read from the Keychain on each run and handed to curl through a file descriptor, so it never appears in `ps` output, a file or the environment. API traffic falls under Anthropic's commercial terms, not consumer terms; check your organization's data-retention settings in the Console if that matters for what you dictate.

## Switching to Parakeet

Parakeet is NVIDIA's English speech model, run here through MLX. It can be faster than Whisper on long clips. It ignores the vocabulary prompt and the language setting; the cleanup model still gets your spelling hints.

Install Parakeet once. The last line downloads its model once (about 1.2 GB); after that it runs offline.

```bash
brew install ffmpeg python@3.12
/opt/homebrew/bin/python3.12 -m venv ~/.dictation/venv
~/.dictation/venv/bin/pip install parakeet-mlx
HF_HUB_DISABLE_TELEMETRY=1 ~/.dictation/venv/bin/python -c 'from parakeet_mlx import from_pretrained; from_pretrained("mlx-community/parakeet-tdt-0.6b-v2")'
```

**In the app,** choose **Transcription › Parakeet** in the menu bar menu (or in Settings). The app stops Whisper and starts Parakeet on the same port, using the Python in `~/.dictation/venv`; choose Whisper to switch back. The setup window shows these commands if Parakeet isn't installed yet. `parakeet_python` and `parakeet_model` in `config.json` point it elsewhere.

**In the Hammerspoon version,** stop the Whisper server and start Parakeet's in its place:

```bash
launchctl bootout gui/$(id -u)/com.dictation.whisper-server
sed "s|__HOME__|$HOME|g" launchd/com.dictation.parakeet-server.plist > ~/Library/LaunchAgents/com.dictation.parakeet-server.plist
launchctl bootout gui/$(id -u)/com.dictation.parakeet-server 2>/dev/null; sleep 1
launchctl enable gui/$(id -u)/com.dictation.parakeet-server
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.dictation.parakeet-server.plist
```

It listens on the same port, so nothing else changes. Parakeet ignores the vocabulary prompt; the cleanup model still gets the spelling hints. To switch back, `bootout` the Parakeet agent and `bootstrap` the whisper one. Load only one at a time.

## Alternative: Homebrew + shell

The original version: Hammerspoon handles the hotkey and the paste, and launchd keeps the two servers running from Homebrew. Pick it if you want a hotkey chord such as Ctrl+Alt+D, or the servers running in the background for other tools on your Mac. It uses the same settings, word list and prompt as the app, so you can switch between them; run only one at a time.

**Requirements:** Homebrew in `/opt/homebrew` (get it from [brew.sh](https://brew.sh) if you don't have it). The installer adds everything else, Hammerspoon included.

Clone the repository into your home folder, then run the installer:

```bash
git clone https://github.com/AartikSarma/dictation-tool.git ~/dictation-tool
cd ~/dictation-tool
./install.sh
```

The installer does steps 1 to 7 below: it installs the missing Homebrew packages, copies the files, downloads the Whisper model and the cleanup model once each (about 7 GB in all, so the first run takes a while), starts both background servers, hooks the tool into Hammerspoon, and checks that both servers answer. It keeps your `config.json`, `prompt.md` and `vocabulary.txt` if you already have them, and it's safe to run again, for example after `git pull`.

When it finishes, it lists what's left to do by hand: open Hammerspoon, turn it on under Accessibility, and reload its config.

For the smaller Gemma 4 E2B model on an 8 GB Mac, run it like this instead:

```bash
LLAMA_MODEL=unsloth/gemma-4-E2B-it-GGUF:Q4_K_M ./install.sh
```

To take it all out again, run `./uninstall.sh`. It stops the servers and deletes the installed files but keeps the downloaded models and your config; `./uninstall.sh --remove-models` also deletes the models, and `./uninstall.sh --purge` deletes everything. Homebrew packages stay installed.

## How the shell version works

```
hold Right Option ─► rec (sox) records 16 kHz mono WAV to $TMPDIR
release           ─► dictate.sh
                       1. POST clip ─► whisper-server on 127.0.0.1:8178 (model stays loaded)
                       2. cleanup, set by "cleanup" in config.json:
                          "llama"     ─► llama-server on 127.0.0.1:8179 (default; no network)
                          "apple"     ─► apple-cleanup ─► Apple's on-device model (no network)
                          "anthropic" ─► api.anthropic.com (Claude Haiku 5.5)
                          "none"      ─► skip
                          any failure, timeout or drift ─► raw transcript instead
                  ─► Hammerspoon pastes with ⌘V, then restores your clipboard
```

| File | What it does |
|---|---|
| `dictation.lua` | Hammerspoon module: hotkey, recording, paste, menu bar menu |
| `dictation_ui.lua` | What you see: the menu bar microphone and the floating pill |
| `dictate.sh` | Transcribes the clip, runs the cleanup, falls back to the raw text |
| `config.json` | Hotkey, cleanup backend, timeouts |
| `vocabulary.example.txt` | A starter word list; the installer copies it to `~/.config/dictation/vocabulary.txt` |
| `prompt.md` | The cleanup instructions every backend follows. Edit freely. |
| `launchd/com.dictation.whisper-server.plist` | Keeps whisper.cpp's server running |
| `launchd/com.dictation.llama-server.plist` | Keeps llama.cpp's server running with the cleanup model |
| `apple-cleanup.swift` | Optional helper for Apple's on-device model |
| `parakeet_server.py`, `launchd/com.dictation.parakeet-server.plist` | Optional Parakeet backend on the same port as Whisper |
| `install.sh`, `uninstall.sh` | Set everything up in one go, or take it out again |
| `tests/` | Tests that run on any Unix box with mocks (see below) |

## Manual install

These are the same steps the installer runs, if you'd rather do them one at a time or something goes wrong.

**0. Get the files onto your Mac**

Clone the repository as above, or download `dictation-tool.zip`. In Finder, drag it from Downloads into your home folder (if Safari already unzipped it, drag the `dictation-tool` folder instead). macOS stops Terminal from reading Downloads unless you grant access, so working from your home folder avoids "Operation not permitted" errors. Then run the first line below, or skip it if you dragged the folder, and run the second:

```bash
cd ~ && unzip dictation-tool.zip
cd ~/dictation-tool
```

Every command below runs from `~/dictation-tool`. If you open a new Terminal window, `cd ~/dictation-tool` first.

**1. Packages**

The third line installs jq only if it's missing (macOS 15 includes it). The last line should print the server's path.

```bash
brew install --cask hammerspoon
brew install sox whisper-cpp
command -v jq || brew install jq
ls /opt/homebrew/bin/whisper-server
```

**2. Files**

```bash
mkdir -p ~/.dictation/models ~/.config/dictation ~/.hammerspoon
cp dictate.sh parakeet_server.py ~/.dictation/ && chmod +x ~/.dictation/dictate.sh
cp config.json prompt.md ~/.config/dictation/
cp -n vocabulary.example.txt ~/.config/dictation/vocabulary.txt
cp dictation.lua dictation_ui.lua ~/.hammerspoon/
```

**3. Whisper model** (about 1.6 GB, one-time download)

```bash
curl -L -o ~/.dictation/models/ggml-large-v3-turbo.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin
```

**4. Keep the server running**

The `bootout` line unloads any earlier copy, so these commands are safe to re-run; it prints nothing when there's nothing to unload. The `enable` line clears a disabled flag macOS may have set on the agent, which otherwise makes `bootstrap` fail with error 5.

macOS may also show a notification that a background item was added. If the agent doesn't start, check System Settings › General › Login Items & Extensions and make sure the item under Allow in the Background is on (it may show as `whisper-server`, `llama-server` or your username).

The last line shows the server's log, which should show the model loading.

```bash
sed "s|__HOME__|$HOME|g" launchd/com.dictation.whisper-server.plist > ~/Library/LaunchAgents/com.dictation.whisper-server.plist
launchctl bootout gui/$(id -u)/com.dictation.whisper-server 2>/dev/null; sleep 1
launchctl enable gui/$(id -u)/com.dictation.whisper-server
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.dictation.whisper-server.plist
tail ~/Library/Logs/dictation-whisper-server.log
```

**5. Cleanup model: llama.cpp**

Install llama.cpp. The second line should print the server's path.

```bash
brew install llama.cpp
ls /opt/homebrew/bin/llama-server
```

Download the model once (about 5.4 GB). This starts the server in the foreground so you can watch the download:

```bash
LLAMA_CACHE=~/.dictation/models/llama llama-server -hf bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M --port 8179 --no-webui
```

When it prints that the server is listening, press Ctrl-C. The model now sits in `~/.dictation/models/llama`.

Keep the server running. The launchd agent loads the model from that folder in offline mode, so after this step llama-server never touches the network:

As in step 4, the `bootout` and `enable` lines make this safe to re-run. The last line waits 10 seconds and asks the server whether it's ready; it prints `{"status":"ok"}` once the model is loaded. If it prints nothing or says the model is loading, run that line again.

```bash
sed "s|__HOME__|$HOME|g" launchd/com.dictation.llama-server.plist > ~/Library/LaunchAgents/com.dictation.llama-server.plist
launchctl bootout gui/$(id -u)/com.dictation.llama-server 2>/dev/null; sleep 1
launchctl enable gui/$(id -u)/com.dictation.llama-server
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.dictation.llama-server.plist
sleep 10; curl -s http://127.0.0.1:8179/health; echo
```

It uses about 6 GB of memory on top of Whisper's 1.6 GB, so it suits a Mac with 16 GB or more. On an 8 GB Mac, use Gemma 4 E2B instead (see "Trying another model").

**6. Test from Terminal before wiring up the hotkey**

The first line records 5 seconds, so start talking when you press Return.

```bash
rec -c 1 -b 16 /tmp/test.wav trim 0 5 rate 16k
~/.dictation/dictate.sh /tmp/test.wav; echo
```

You should see cleaned text and a timing line such as `dictate: transcribe 0.6s, cleanup 1.1s (local model)`. Terminal will ask for microphone access the first time.

**7. Hammerspoon**

Load the module from Hammerspoon's config file. This command creates `~/.hammerspoon/init.lua` if it doesn't exist yet, or adds the line to the end if it does:

```bash
echo 'dictation = require("dictation").start()' >> ~/.hammerspoon/init.lua
```

Open Hammerspoon, then:

- System Settings › Privacy & Security › Accessibility: turn on Hammerspoon. It needs this to see the key, press ⌘V and read the text before the cursor.
- Hammerspoon menu › Reload Config. A small microphone appears in the menu bar.
- Hold Right Option, say a sentence, let go. The first recording should trigger a microphone prompt for Hammerspoon; allow it.
- In Hammerspoon's preferences, turn off "Check for updates" and "Send crash data" if you want it fully offline.

The menu bar shows `●` while recording and `…` while working. The Hammerspoon console (menu › Console) prints each step's timing and the reason whenever raw text was pasted instead of the cleaned version.

That's the whole install. The two sections after "Configuration" cover the optional cleanup backends.

## Privacy

- **Network.** With the default llama cleanup, `dictate.sh` makes two requests, both to 127.0.0.1: the clip to whisper-server on port 8178 and the transcript to llama-server on port 8179. Both servers listen on 127.0.0.1 only; llama-server runs in offline mode after the one-time download. Apple cleanup makes only the first request and runs the model inside macOS. Only `"cleanup": "anthropic"` sends anything off the machine, to `https://api.anthropic.com/v1/messages`. Hammerspoon and sox need no network.
- **Text before the cursor.** Read only for the local backends and never sent off the Mac. It's saved next to the clip in `$TMPDIR` for `dictate.sh` and deleted with it.
- **Voice memos.** Read from your Mac's disk, transcribed and cleaned up on 127.0.0.1 like dictation, and saved where you chose. They're never sent to Claude, even with Claude chosen for dictation. The log shows each memo's length and timings, never its words or title.
- **Nothing kept.** The WAV lives in your private `$TMPDIR` and is deleted after each run. Transcripts go to curl and the helper on stdin, so they never appear in `ps`, and stay in memory; logs show timings and error reasons only.

## Troubleshooting

| Symptom | Check |
|---|---|
| `cp: ...: Operation not permitted` during install | macOS is blocking Terminal from the folder, usually Downloads. Move the folder to your home folder in Finder and `cd ~/dictation-tool`, or turn on System Settings › Privacy & Security › Files and Folders › Terminal › Downloads Folder |
| `Bootstrap failed: 5: Input/output error` | Run the step again; it unloads any old copy and clears the disabled flag (`launchctl enable gui/$(id -u)/com.dictation.whisper-server`, or `llama-server`) before loading. Also check System Settings › General › Login Items & Extensions › Allow in the Background. If it still fails, check the file with `plutil -lint ~/Library/LaunchAgents/com.dictation.whisper-server.plist`, check that `__HOME__` was replaced (`grep __HOME__ ~/Library/LaunchAgents/com.dictation.*.plist` should print nothing), and check that the program exists (`ls /opt/homebrew/bin/whisper-server`) |
| Nothing happens on the key | Accessibility permission for Hammerspoon; errors in the Hammerspoon console |
| "audio file missing or unreadable" or "audio file is empty" | The recording didn't reach `dictate.sh`; run step 6 to check sox and the microphone |
| Always "no speech found" | Microphone permission for Hammerspoon (System Settings › Privacy & Security › Microphone); run step 6 to rule out sox |
| "transcription server not reachable" | `launchctl print gui/$(id -u)/com.dictation.whisper-server` and the log in `~/Library/Logs/` |
| "local model server not running" | `launchctl print gui/$(id -u)/com.dictation.llama-server` and `~/Library/Logs/dictation-llama-server.log`. If the log says the model isn't in the cache, redo the download in step 5 |
| "local model returned HTTP 503" | The model is still loading after a restart; wait a few seconds |
| Raw text pasted instead of cleaned | The console line says why: timeout, server error, a drift check, or (Apple) model unavailable or a guardrail, or (Claude) no Keychain item or HTTP error |
| Your old clipboard got pasted | Raise `restore_clipboard_after_seconds` |
| Voice memos menu says "Needs Full Disk Access" | Turn on Dictation in System Settings › Privacy & Security › Full Disk Access. After updating the app, remove it there and add it again |
| Voice memos menu says "No Voice Memos on this Mac yet" | Turn on Voice Memos under iCloud on the iPhone and the Mac, then open Voice Memos on the Mac once |
| A memo never gets transcribed | It arrived before you turned the feature on (use **Transcribe older memos**), or it failed three times: `~/Library/Logs/Dictation/dictation.log` says why |
| Right Option types characters you need | Use `rightcmd` or a chord in `hotkey` |

## License

MIT. See [LICENSE](LICENSE).
