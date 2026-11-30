# Dictation

Hold a key, speak, let go. The speech is transcribed on your Mac, cleaned up by a small language model that also runs on your Mac, and pasted at the cursor. A private replacement for Superwhisper in a few hundred lines of Lua, shell and Swift you can read in one sitting.

By default nothing leaves the Mac: whisper.cpp transcribes and llama.cpp cleans up, both on 127.0.0.1. Two alternatives for the cleanup step are one config line away: Apple's on-device model (also fully local) and Claude Haiku (sends the transcript to the Anthropic API, so don't dictate patient information with it).

For research and personal Macs.

## How it works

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
| `config.json` | Hotkey, cleanup backend, timeouts, vocabulary |
| `prompt.md` | The cleanup instructions every backend follows. Edit freely. |
| `launchd/com.dictation.whisper-server.plist` | Keeps whisper.cpp's server running |
| `launchd/com.dictation.llama-server.plist` | Keeps llama.cpp's server running with the cleanup model |
| `apple-cleanup.swift` | Optional helper for Apple's on-device model |
| `parakeet_server.py`, `launchd/com.dictation.parakeet-server.plist` | Optional Parakeet backend on the same port as Whisper |
| `install.sh`, `uninstall.sh` | Set everything up in one go, or take it out again |
| `tests/` | Tests that run on any Unix box with mocks (see below) |

### Why whisper.cpp for transcription

Homebrew ships whisper.cpp with a ready-made HTTP server, so the transcription path is one native binary with Metal and no Python ML stack: nothing of ours to maintain there, and a single process to firewall. Whisper also takes a vocabulary prompt, which helps with terms like ARDS and PEEP. Parakeet (via parakeet-mlx) is probably faster and very accurate for English, so it's worth trying; switching is one launchd agent and needs no config change (see "Switching to Parakeet").

### Why llama.cpp and Gemma 4 E4B for cleanup

llama.cpp comes from the same project as whisper.cpp, installs from Homebrew, and ships an HTTP server, so cleanup works the same way as transcription: one native binary, model kept loaded, listening on 127.0.0.1 only.

The model is Google's Gemma 4 E4B instruct, 4-bit (Q4_K_M, about 5.4 GB on disk), from bartowski's GGUF repo on Hugging Face, under the Apache 2.0 license. TypeWhisper, a dictation app built the same way, uses Gemma 4 E2B or E4B for cleanup with thinking off. Gemma 4 can "think" before answering, which would add a second or more; it's off unless asked for, and `dictate.sh` also asks for it off on every request. Two alternatives are one line of the launchd file away (see "Trying another model"):

- **Gemma 4 E2B:** about 3 GB, faster, for a Mac with 8 GB of memory or if E4B misses the 5-second limit.
- **Qwen3 4B Instruct 2507:** about 2.5 GB, never thinks, good at following instructions.

### Why a shell script and not Python

`dictate.sh` is a few `curl` calls and some `jq`, starts instantly, and makes it easy to see every host it talks to. A Python process with an SDK would cost close to a second per dictation, a third of the 2 to 3 second budget.

## Install

Assumes Apple silicon and Homebrew in `/opt/homebrew` (get it from [brew.sh](https://brew.sh) if you don't have it).

### Quick install

Clone the repository into your home folder, then run the installer. Put your GitHub user name in place of `YOUR-USER`:

```bash
gh repo clone YOUR-USER/dictation-tool ~/dictation-tool
cd ~/dictation-tool
./install.sh
```

The installer does steps 1 to 7 below: it installs the missing Homebrew packages, copies the files, downloads the Whisper model and the cleanup model once each (about 7 GB in all, so the first run takes a while), starts both background servers, hooks the tool into Hammerspoon, and checks that both servers answer. It keeps your `config.json` and `prompt.md` if you already have them, and it's safe to run again, for example after `git pull`.

When it finishes, it lists what's left to do by hand: open Hammerspoon, turn it on under Accessibility, and reload its config.

For the smaller Gemma 4 E2B model on an 8 GB Mac, run it like this instead:

```bash
LLAMA_MODEL=unsloth/gemma-4-E2B-it-GGUF:Q4_K_M ./install.sh
```

To take it all out again, run `./uninstall.sh`. It stops the servers and deletes the installed files but keeps the downloaded models and your config; `./uninstall.sh --remove-models` also deletes the models, and `./uninstall.sh --purge` deletes everything. Homebrew packages stay installed.

### Manual install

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
rec -c 1 -r 16000 -b 16 /tmp/test.wav trim 0 5
~/.dictation/dictate.sh /tmp/test.wav; echo
```

You should see cleaned text and a timing line such as `dictate: transcribe 0.6s, cleanup 1.1s (local model)`. Terminal will ask for microphone access the first time.

**7. Hammerspoon**

Load the module from Hammerspoon's config file. This command creates `~/.hammerspoon/init.lua` if it doesn't exist yet, or adds the line to the end if it does:

```bash
echo 'dictation = require("dictation").start()' >> ~/.hammerspoon/init.lua
```

Open Hammerspoon, then:

- System Settings › Privacy & Security › Accessibility: turn on Hammerspoon. It needs this to see the key and to press ⌘V.
- Hammerspoon menu › Reload Config. A small microphone appears in the menu bar.
- Hold Right Option, say a sentence, let go. The first recording should trigger a microphone prompt for Hammerspoon; allow it.
- In Hammerspoon's preferences, turn off "Check for updates" and "Send crash data" if you want it fully offline.

The menu bar shows `●` while recording and `…` while working. The Hammerspoon console (menu › Console) prints each step's timing and the reason whenever raw text was pasted instead of the cleaned version.

That's the whole install. The two sections after "Configuration" cover the optional cleanup backends.

## Using it

- **Hold Right Option** to talk; release to paste. Presses under 0.3 s are ignored.
- **The menu bar microphone** is an outline when idle, solid red while recording and solid amber while it transcribes and cleans up.
- **Its menu** switches the cleanup backend, the hotkey, sounds and the overlay. A choice is written to `config.json` straight away, changing only that line, and takes effect at once. Apple's model is greyed out until you've built its helper.
- **The pill** near the bottom of the screen shows a red dot, your audio level and a timer while you talk, then "Working". It flashes "Done", "Raw text" (the cleanup was skipped), "No speech" or "Failed" and fades out. It never takes focus, and clicks go straight through it.
- **Right Option plus another key** (a shortcut or a typed character) cancels the recording, so Option still works normally.
- If the cleanup is slow (over 5 s), unavailable or drifts from what you said, you get the raw transcript instead of nothing.
- The text is marked "transient" on the clipboard so clipboard managers skip it, and your previous clipboard comes back half a second later.

## Configuration

The microphone menu covers the common settings. For the rest, edit `~/.config/dictation/config.json`, then Hammerspoon menu › Reload Config (or the microphone menu › Reload dictation config). `dictate.sh` reads the file on every run, so a change to `cleanup` takes effect on the next dictation.

| Key | Default | Notes |
|---|---|---|
| `hotkey` | `{"modifier": "rightalt"}` | Also `rightcmd`, `rightctrl`, `rightshift`, `fn`; or a chord: `{"mods": ["ctrl","alt"], "key": "d"}` |
| `min_seconds` / `max_seconds` | 0.3 / 300 | Shortest press that counts; longest recording |
| `sounds` | true | A "Tink" when recording starts |
| `restore_clipboard_after_seconds` | 0.5 | Raise it if a slow app pastes your old clipboard |
| `overlay` | true | The floating pill; `false` hides it |
| `overlay_position` | `bottom` | `bottom` centre of the screen you're working on, or `mouse` to show it by the pointer |
| `transcribe_url` | `http://127.0.0.1:8178/inference` | Same for whisper.cpp and Parakeet |
| `language` | `en` | Sent to the transcription server |
| `vocabulary` | a few clinical terms | Biases Whisper and is passed to the cleanup model as spelling hints |
| `cleanup` | `"llama"` | `"llama"` (local llama-server), `"apple"` (Apple's on-device model), `"anthropic"` (Claude) or `"none"` (raw transcript) |
| `api_timeout_seconds` | 5 | After this, the raw transcript is pasted. Applies to every backend. |
| `prompt_path` | `~/.config/dictation/prompt.md` | Your cleanup instructions |
| `llama_url` | `http://127.0.0.1:8179/v1/chat/completions` | llama-server's address |
| `apple_helper_path` | `~/.dictation/apple-cleanup` | The built Apple helper |
| `apple_guardrails` | `"permissive"` | `"permissive"` uses Apple's guardrails for text transformation; `"default"` uses the stricter standard ones |
| `claude_model` | `claude-haiku-5-5` | `claude-sonnet-5-5` also works (slower, better at hard cleanups) |
| `effort` | `low` | Claude's effort level; low is fastest |
| `keychain_service` | `anthropic-dictation` | Keychain item holding your Anthropic key |

The default prompt fixes punctuation, removes filler words and false starts, keeps only the corrected version when you correct yourself, handles "new line" and "new paragraph", and refuses to answer questions in the dictation. Edit `prompt.md` to change any of that; every backend gets it as its instructions.

**Drift checks.** Small models follow instructions less reliably than Claude: now and then one rewords your text, answers a question you dictated, or refuses in plain text. For the two local backends, `dictate.sh` strips echoed `<transcript>` tags and `<think>` blocks, then pastes the raw transcript instead if the output is less than a third the length of a transcript of 40 or more characters, or if most of its words weren't in the transcript. For every backend, output more than twice as long as the transcript also falls back. The console line says which check fired. The thresholds are starting guesses; adjust them in `check_local_output` once you see real output.

**Speed.** On Apple silicon, a 4B model at 4 bits should write roughly 40 to 100 words a second depending on the chip, so a typical paragraph adds about a second. The system prompt is cached between calls. Long dictations take longer: a minute or more of speech may pass 5 seconds and paste the raw transcript, so raise `api_timeout_seconds` if you dictate long passages. If the total is over 3 s, the timing line shows whether transcription or cleanup is slow. For transcription, try the smaller `ggml-large-v3-turbo-q5_0.bin` model or Parakeet.

**Trying another model.** Download it once as in step 5 with its own `-hf` name, put the same name on the `-hf` line of `~/Library/LaunchAgents/com.dictation.llama-server.plist`, then rerun the `bootout`, `enable` and `bootstrap` lines from step 5. `dictate.sh` doesn't name the model, so nothing else changes. Names to try:

- `unsloth/gemma-4-E2B-it-GGUF:Q4_K_M`: Gemma 4 E2B, about 3 GB.
- `unsloth/Qwen3-4B-Instruct-2507-GGUF:Q4_K_M`: Qwen3 4B, about 2.5 GB.

Each download stays in `~/.dictation/models/llama` until you delete it.

## Alternative: Apple's on-device model

Set `"cleanup": "apple"` and the cleanup runs on Apple's built-in model through the Foundation Models framework. Like llama.cpp, nothing leaves the Mac. Unlike it, there's no model to download or server to keep running, and no 6 GB of memory held by llama-server; you can stop that agent if you settle on this.

**Requirements**

- macOS 26 or later on Apple silicon.
- Apple Intelligence turned on (System Settings › Apple Intelligence & Siri), with its model finished downloading.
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

Set `"cleanup": "anthropic"` to send the transcript to Claude Haiku 5.5. It follows the prompt more reliably than either local model and handles messy dictation better, at the cost of privacy: the transcript leaves your Mac.

**API key in the Keychain.** Create a key in the Anthropic Console (a separate key with a monthly spend limit is a good idea), then:

```bash
security add-generic-password -s anthropic-dictation -a "$USER" -w
```

It prompts for the key, so the key never lands in your shell history. To replace it later, add `-U`. Then set `"cleanup": "anthropic"`, and the next dictation's timing line reads `cleanup 0.8s (claude-haiku-5-5)`.

**Cost.** Each dictation sends roughly 400 tokens and gets back about 100. At Haiku 5.5's current list price ($0.10 / $0.50 per million tokens) that's around $0.10 per thousand dictations.

**Speed.** Thinking is switched off for Haiku (and set to `between_tools` for Sonnet 5.5, which can't switch it off). A slow call usually means the network.

**Privacy.** The key is read from the Keychain on each run and handed to curl through a file descriptor, so it never appears in `ps` output, a file or the environment. API traffic falls under Anthropic's commercial terms, not consumer terms; check your organization's data-retention settings in the Console if that matters for what you dictate.

## Switching to Parakeet

Install Parakeet. The last line downloads its model once (about 1.2 GB); after that it runs offline.

```bash
brew install ffmpeg python@3.12
/opt/homebrew/bin/python3.12 -m venv ~/.dictation/venv
~/.dictation/venv/bin/pip install parakeet-mlx
HF_HUB_DISABLE_TELEMETRY=1 ~/.dictation/venv/bin/python -c 'from parakeet_mlx import from_pretrained; from_pretrained("mlx-community/parakeet-tdt-0.6b-v2")'
```

Then stop the Whisper server and start Parakeet's in its place:

```bash
launchctl bootout gui/$(id -u)/com.dictation.whisper-server
sed "s|__HOME__|$HOME|g" launchd/com.dictation.parakeet-server.plist > ~/Library/LaunchAgents/com.dictation.parakeet-server.plist
launchctl bootout gui/$(id -u)/com.dictation.parakeet-server 2>/dev/null; sleep 1
launchctl enable gui/$(id -u)/com.dictation.parakeet-server
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.dictation.parakeet-server.plist
```

It listens on the same port, so nothing else changes. Parakeet ignores the vocabulary prompt; the cleanup model still gets the spelling hints. To switch back, `bootout` the Parakeet agent and `bootstrap` the whisper one. Load only one at a time.

## Privacy

- **Network.** With the default llama cleanup, `dictate.sh` makes two requests, both to 127.0.0.1: the clip to whisper-server on port 8178 and the transcript to llama-server on port 8179. Both servers listen on 127.0.0.1 only; llama-server runs in offline mode after the one-time download. Apple cleanup makes only the first request and runs the model inside macOS. Only `"cleanup": "anthropic"` sends anything off the machine, to `https://api.anthropic.com/v1/messages`. Hammerspoon and sox need no network.
- **Nothing kept.** The WAV lives in your private `$TMPDIR` and is deleted after each run. Transcripts go to curl and the helper on stdin, so they never appear in `ps`, and stay in memory; logs show timings and error reasons only.

### LuLu rules

LuLu filters outbound connections per program. With llama or Apple cleanup, every program in the chain can be blocked, so a "block all" rule for each is a complete check that nothing leaves:

| Program | Rule |
|---|---|
| `/opt/homebrew/bin/whisper-server` | Block all |
| `/opt/homebrew/bin/llama-server` | Block all, after the model download in step 5 |
| `~/.dictation/apple-cleanup` | Block all |
| Hammerspoon | Block all |
| `/usr/bin/curl` | Block all; or allow only `api.anthropic.com` port 443 if you use Claude cleanup |
| `~/.dictation/venv/bin/python` (Parakeet only) | Block all, after the model download |

Connections to 127.0.0.1 aren't filtered. curl is signed by Apple, and LuLu allows Apple programs by default; to enforce the curl rule, turn off "Allow Apple programs" in LuLu's settings, and you'll then need rules for the other Apple tools you use.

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
| Right Option types characters you need | Use `rightcmd` or a chord in `hotkey` |

## Tests

These run on Linux or macOS with mocks; no model, API key or microphone needed.

- `tests/test_dictate.sh`, 97 checks: each cleanup backend's request, fallbacks and drift checks, the config switch, the Keychain, and a missing or empty recording.
- `tests/test_dictation.lua`, 52 checks: the hotkey state machine, paste and clipboard restore, the menu bar icons, the settings menu's edits to config.json, and the overlay (sox meter parsing, timer, each end state, clicks passing through, switching it off).
- `tests/test_parakeet_server.py`, 3 checks: multipart handling of the Parakeet server.
- `tests/test_install.sh`, 66 checks: the installer and uninstaller against stand-ins for Homebrew, launchctl, curl and llama-server, in a throwaway home folder, including re-runs, a failed download and shellcheck.

```bash
bash tests/test_install.sh
bash tests/test_dictate.sh
lua tests/test_dictation.lua
python3 tests/test_parakeet_server.py
```

`tests/mock_servers.py` stands in for whisper-server, llama-server and the Anthropic API; `tests/mock_apple_cleanup.sh` stands in for the Apple helper. All pass on Linux (bash 5, Python 3.13, curl 8, jq 1.7).

## What has and hasn't been tested on a Mac

**Works on an Apple silicon Mac** (Nov 30, 2026, installed by hand with the manual steps): Right Option hold-to-talk, recording through Hammerspoon, whisper-server, llama-server with Gemma 4 E4B under launchd, cleanup and paste.

**Not yet run on a Mac**, in rough order of risk:

- **The menu bar microphone, its settings menu and the overlay:** tested against a fake Hammerspoon only. If the microphone doesn't draw, the menu bar falls back to the old `◦` and `●` text. The level comes from sox's progress meter (`rec -S`); if sox doesn't print it when Hammerspoon starts it, the bars stay flat but the timer and states still work. Set `"overlay": false` if the pill gets in the way.
- **install.sh and uninstall.sh:** tested on Linux against stand-ins only. The model download runs llama-server once on port 8199 and waits for the model to load. The first run on a Mac downloaded the model but missed it in the cache, because llama.cpp stores it as a symlink; the check now follows symlinks, and the tests cover that layout. Running `./install.sh` again picks up a model that's already downloaded.
- **The Apple helper has never been compiled.** Its API calls were checked against Apple's current documentation, but a renamed parameter would be a one-line compile fix. Untested too: whether macOS rate-limits a helper started from Hammerspoon, first-run speed after idle, and how often it declines clinical text. Each of these falls back to the raw transcript and says why.
- **Claude:** the request matches the documented Messages API (Haiku 5.5, `anthropic-version: 2026-10-21`, thinking off, effort low) but hasn't been sent to the real API.
- **Gemma 4 E2B and Qwen3:** the alternative model names come from Unsloth's docs and haven't been downloaded.
- **Parakeet:** the HTTP layer is tested; the `parakeet_mlx` calls and model name are from its README.
- **Latency:** watch the timing line in the Hammerspoon console. Long dictations may pass the 5-second cleanup limit; raise `api_timeout_seconds` if they do.

## License

MIT. See [LICENSE](LICENSE).
