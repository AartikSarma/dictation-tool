# Dictation

An open-source wrapper for dictation models that can be configured to run entirely locally on an Apple Silicon Mac. The speech is transcribed on your Mac, cleaned up by a language model, and pasted at the cursor. It's a native menu bar app, Dictation.app, built from this repository. Requires an Apple Silicon Mac with macOS 14 or later, <a href="https://brew.sh">Homebrew</a>, and Xcode's command line tools (<code>xcode-select --install</code>).

<h3 align = "center">
  🔨 <a href="#install">Install the app</a>
</h3>

**Contents**

- [How it works](#how-it-works)
- [Install](#install)
- [Using it](#using-it)
- [Configuration](#configuration)
- [Cleanup levels](#cleanup-levels)
- [Choosing a cleanup backend](#choosing-a-cleanup-backend)
  - [Alternative: Apple's on-device model](#alternative-apples-on-device-model)
  - [Alternative: Claude Haiku](#alternative-claude-haiku)
  - [Setting up Parakeet](#setting-up-parakeet)
- [Privacy](#privacy)
- [Troubleshooting](#troubleshooting)
- [Uninstall](#uninstall)
- [License](#license)

## How it works

```
hold Right Option ─► Dictation.app records 16 kHz mono audio in memory
release           ─► 1. clip ─► Parakeet, or whisper-server, on 127.0.0.1:8178 (model stays loaded)
                     2. cleanup, set in the menu bar menu:
                        local model ─► llama-server on 127.0.0.1:8179 (default; no network)
                        Apple       ─► Apple's on-device model (no network)
                        Claude      ─► api.anthropic.com (Claude Haiku 5.5)
                        Off         ─► skip
                        any failure, timeout or drift ─► raw transcript instead
                  ─► pastes with ⌘V, then restores your clipboard
```

- **Parakeet** is NVIDIA's English speech recognition model, run through Apple's MLX. Once you've [set it up](#setting-up-parakeet), it's the default: it's fast and accurate for English.
- **whisper.cpp** runs OpenAI's Whisper speech recognition model, which the app uses until Parakeet is set up, and whenever you choose it. It's built into the app, handles other languages and takes your word list as a hint. Its **whisper-server** keeps the model loaded, so each clip doesn't wait for it to start.
- **llama.cpp** runs open language models on your Mac. Its **llama-server** runs **Gemma**, a small open model from Google, which fixes punctuation, removes filler words and applies your word list, at the [level](#cleanup-levels) you choose for each app. Apple's on-device model or Claude Haiku can do this step instead (see [Choosing a cleanup backend](#choosing-a-cleanup-backend)).
- whisper-server and llama-server are built into the app; Parakeet runs under a Python you install once. The app starts the servers when it opens and stops them when you quit.
- **Accessibility permission** is the macOS setting (System Settings › Privacy & Security › Accessibility) that lets the app see a held key and paste into other apps. The app needs it, along with the microphone permission.

| File | What it does |
|---|---|
| [`mac-app/`](mac-app) | The app's Swift source, tests and build scripts. Its [README](mac-app/README.md) covers building by hand, prebuilt downloads and signing. |
| `install-app.sh` | Builds the app and installs it in Applications |
| `prompt.md` | The Standard cleanup instructions every backend follows. Edit your copy freely. |
| `prompt-formal.md`, `prompt-casual.md` | The Formal and Casual levels' instructions (see [Cleanup levels](#cleanup-levels)) |
| `vocabulary.example.txt` | A starter word list; the app copies it to `~/.config/dictation/vocabulary.txt` |
| `parakeet_server.py` | The Parakeet transcription server, shipped inside the app |
| `tests/` | Tests for the installer and the Parakeet server that run on any Unix box |

## Install

**Requirements:** macOS 14 or later, Xcode's command line tools (`xcode-select --install`) and Homebrew (from [brew.sh](https://brew.sh)). The script installs CMake with Homebrew if you don't have it.

Clone the repository and run the installer:

```bash
git clone https://github.com/AartikSarma/dictation-tool.git ~/dictation-tool
cd ~/dictation-tool
./install-app.sh
```

The script checks your Mac, installs CMake if it's missing, builds the app (a few minutes the first time, while it compiles the two servers), copies it to Applications and opens it. If an older copy is there, it asks before replacing it. The app then asks for the microphone and Accessibility and downloads Whisper and Gemma (about 7 GB). To make Parakeet the speech model, [set it up](#setting-up-parakeet) once in Terminal; the app switches to it by itself. To update, run `git pull`, then `./install-app.sh` again.

If you set up the older Hammerspoon version of this tool, the script offers to remove it, keeping your models, settings and word list.

macOS doesn't warn about an app your own Mac built. If you'd rather not build it, an unsigned copy is on the [latest release](https://github.com/AartikSarma/dictation-tool/releases/latest). See [mac-app/README.md](mac-app/README.md) for how to open an unsigned app on macOS.

## Using it

- **Hold Right Option** to talk; release to paste. Presses under 0.3 s are ignored.
- **The menu bar microphone** is an outline when idle, solid red while recording and solid amber while it transcribes and cleans up. It fades while dictation is paused.
- **Its menu** switches the transcription model, the cleanup backend, the [cleanup level](#cleanup-levels), the hotkey, sounds and the overlay. A choice is written to `config.json` straight away and takes effect at once. Apple's model is greyed out where it can't run.
- **Servers.** The top of the menu says whether the background servers are running, stopped, or half up (for example "cleanup model stopped"). **Stop servers** shuts down the transcription server and the cleanup model and frees their memory (about 8 GB with Gemma 4 E4B) until you choose **Start servers** or reopen the app. While they're stopped, pressing the hotkey just flashes "Servers stopped".
- **Pause dictation** turns the hotkey off, so Right Option behaves normally, until you untick it. It stays paused across restarts. The servers keep running; stop them too if you want the memory back.
- **Launch at login** starts the app, and with it dictation, when you log in.
- **The pill** near the bottom of the screen shows a red dot, your audio level and a timer while you talk, then "Working". It flashes "Done", "Raw text" (the cleanup was skipped), "No speech", "Failed" or "Servers stopped" and fades out. It never takes focus, and clicks go straight through it.
- **Text before the cursor.** When you start talking, the app reads up to 1,000 characters before the cursor through macOS Accessibility, so the cleanup model can match names and casing and carry on an unfinished sentence without a stray capital. Whisper also gets the last few words if the vocabulary leaves room in its prompt. It never touches the clipboard or presses keys, and skips password fields. It should work in apps built on Apple's standard text views, such as Mail, Notes, Pages and TextEdit. Where an app doesn't expose its text this way, which includes many browsers and Electron apps such as Slack, it's silently skipped. The text stays on your Mac: it's off whenever the cleanup is Claude Haiku, and **Use text before cursor** in the menu turns it off altogether.
- **Right Option plus another key** (a shortcut or a typed character) cancels the recording, so Option still works normally.
- If the cleanup is slow (over 5 s), unavailable or drifts from what you said, you get the raw transcript instead of nothing.
- The text is marked "transient" on the clipboard so clipboard managers skip it, and your previous clipboard comes back half a second later.

## Configuration

The microphone menu covers the common settings, and **Settings…** in the menu covers the rest; every change applies at once. Everything is kept in `~/.config/dictation/config.json`, which **Open config** opens. The app reads the file on every dictation, so a change you make by hand takes effect on the next one.

| Key | Default | Notes |
|---|---|---|
| `hotkey` | `{"modifier": "rightalt"}` | Also `rightcmd`, `rightctrl`, `rightshift`, `fn` |
| `min_seconds` / `max_seconds` | 0.3 / 300 | Shortest press that counts; longest recording |
| `sounds` | true | A "Tink" when recording starts |
| `restore_clipboard_after_seconds` | 0.5 | Raise it if a slow app pastes your old clipboard |
| `overlay` | true | The floating pill; `false` hides it |
| `overlay_position` | `bottom` | `bottom` centre of the screen you're working on, or `mouse` to show it by the pointer |
| `transcriber` | Parakeet once it's set up, Whisper until then | `"parakeet"` or `"whisper"`. Choosing one in the menu writes it here, and then it stays (see [Setting up Parakeet](#setting-up-parakeet)) |
| `transcribe_url` | `http://127.0.0.1:8178/inference` | Same for whisper.cpp and Parakeet |
| `language` | `en` | Sent to the transcription server |
| `cursor_context` | true | Read the text before the cursor for Whisper and the local cleanup models; never used with Claude |
| `vocabulary_path` | `~/.config/dictation/vocabulary.txt` | Your word list (see below) |
| `whisper_prompt_chars` | 500 | How much of the word list goes to Whisper; it keeps only about 224 tokens of prompt |
| `vocabulary` | none | Optional comma-separated terms, added after the file's |
| `cleanup` | `"llama"` | `"llama"` (local llama-server), `"apple"` (Apple's on-device model), `"anthropic"` (Claude) or `"none"` (raw transcript) |
| `api_timeout_seconds` | 5 | After this, the raw transcript is pasted. Applies to every backend. |
| `prompt_path` | `~/.config/dictation/prompt.md` | Your Standard cleanup instructions |
| `prompt_formal_path` / `prompt_casual_path` | `~/.config/dictation/prompt-formal.md` / `prompt-casual.md` | The Formal and Casual instructions |
| `cleanup_level` | `"standard"` | The level for apps not in `app_levels`: `"standard"`, `"formal"` or `"casual"` |
| `app_levels` | none | Levels for particular apps by bundle identifier, such as `{"com.tinyspeck.slackmacgap": "casual"}`. Settings fills this in for you |
| `llama_url` | `http://127.0.0.1:8179/v1/chat/completions` | llama-server's address |
| `apple_guardrails` | `"permissive"` | `"permissive"` uses Apple's guardrails for text transformation; `"default"` uses the stricter standard ones |
| `claude_model` | `claude-haiku-5-5` | `claude-sonnet-5-5` also works (slower, better at hard cleanups) |
| `effort` | `low` | Claude's effort level; low is fastest |
| `keychain_service` | `anthropic-dictation` | Keychain item holding your Anthropic key |

The settings for the models and the servers themselves (`llama_model`, `whisper_model_path`, `manage_servers` and others) are listed in [mac-app/README.md](mac-app/README.md#settings-only-the-app-uses).

**Vocabulary.** `~/.config/dictation/vocabulary.txt` holds the names, acronyms and jargon you say often, one per line; **Edit vocabulary** in the menu opens it. Lines starting with `#` are comments. A line such as `cliff -> CLIF` says Whisper tends to write the first when you mean the second. The terms go to Whisper as a prompt, in file order, until `whisper_prompt_chars` is reached, so put the ones Whisper gets wrong at the top. Every term, and each `->` correction, also goes to the cleanup model as spelling hints, and it fixes a misheard word only when the context fits. The file sits in `~/.config/dictation`, outside the repo, and `vocabulary.txt` is in `.gitignore` too, so your list never ends up on GitHub. Changes take effect on the next dictation.

The default prompt fixes punctuation, joins sentences that a pause split with a stray period, removes filler words and false starts, keeps only the corrected version when you correct yourself, handles "new line" and "new paragraph", and refuses to answer questions in the dictation. Edit `~/.config/dictation/prompt.md` (**Edit cleanup prompt › Standard** in the menu) to change any of that; every backend gets it as its instructions. The Formal and Casual levels have their own prompts (see [Cleanup levels](#cleanup-levels)).

**Drift checks.** Small models follow instructions less reliably than Claude: now and then one rewords your text, answers a question you dictated, or refuses in plain text. For the two local backends, the app strips echoed `<transcript>` tags and `<think>` blocks, then pastes the raw transcript instead if the output is less than a third the length of a transcript of 40 or more characters, or if most of its words weren't in the transcript.

**Speed.** On Apple silicon, a 4B model at 4 bits should write roughly 40 to 100 words a second depending on the chip, so a typical paragraph adds about a second. The system prompt is cached between calls. Long dictations take longer: a minute or more of speech may pass 5 seconds and paste the raw transcript, so raise `api_timeout_seconds` if you dictate long passages. `~/Library/Logs/Dictation/dictation.log` (**Open logs** in the menu) shows whether transcription or cleanup is slow. For transcription, Parakeet is usually faster than Whisper.

**Trying another model.** Set `llama_model` in `config.json` to its name, then choose **Set up…** in the menu to download it once. Names to try:

- `unsloth/gemma-4-E2B-it-GGUF:Q4_K_M`: Gemma 4 E2B, about 3 GB.
- `unsloth/Qwen3-4B-Instruct-2507-GGUF:Q4_K_M`: Qwen3 4B, about 2.5 GB.

Each download stays in `~/.dictation/models/llama` until you delete it.

## Cleanup levels

Every level removes filler words, stutters and false starts, keeps only your correction when you correct yourself, and keeps your meaning. They differ in how much they change your wording:

| Level | What it does | Good for |
|---|---|---|
| Standard (default) | Your words and tone, with punctuation fixed | Most writing |
| Formal | Complete sentences; writes out contractions and replaces slang with plain standard English | Grant text, email to people you don't know |
| Casual | Keeps contractions and your informal words; splits long run-on sentences | Slack, texts |

**Per app.** **Settings… › Cleanup level** sets the default level and keeps a table of apps with their own level. **Add an app** lists the apps that are open, or **Choose from Applications…** picks any other. Apps not in the table use the default.

**From the menu.** The menu bar menu shows the level the app in front will get, such as **Cleanup level: Casual in Slack**. Its submenu sets a level for the **next dictation only** (it goes back to the app's level afterwards) or **always** for that app.

**Your own wording.** Each level is a plain text prompt in `~/.config/dictation` (`prompt.md`, `prompt-formal.md`, `prompt-casual.md`), opened from **Edit cleanup prompt** in the menu. Edit them freely; the app never overwrites them, and changes take effect on the next dictation. The levels work with every cleanup backend; with cleanup off, you get the raw transcript whatever the level. The Formal and Casual prompts are new and haven't yet been tried against a model on a Mac.

## Choosing a cleanup backend

| Backend | Extra RAM while idle | Download | Privacy | Notes |
|---|---|---|---|---|
| Gemma 4 E4B (default) | about 6 GB | about 5.4 GB | Stays on the Mac | Best local cleanup here; suits 16 GB or more |
| Gemma 4 E2B | about 3.5 GB | about 3 GB | Stays on the Mac | For 8 GB Macs; a little less careful |
| Qwen3 4B | about 3 GB | about 2.5 GB | Stays on the Mac | Another small local option |
| Apple on-device | small, managed by macOS: loaded on demand, not held by this tool | none for this tool; Apple Intelligence's own models take several GB of disk | Stays on the Mac | Needs macOS 26 with Apple Intelligence on, and its safety filters may refuse clinical text. Not yet tested on a real Mac. |
| Claude Haiku | none | none | Transcript goes to Anthropic | Needs an API key and network; costs about $0.10 per thousand dictations. Not yet tested on a Mac. |
| `"none"` (raw transcript) | none | none | Stays on the Mac | No cleanup at all |

If memory is tight, as on an 8 GB MacBook Air, try Apple's on-device model; otherwise keep Gemma 4 E4B. The app runs llama-server only while the cleanup is set to the local model, so choosing another backend frees its memory and keeps Whisper running.

## Alternative: Apple's on-device model

Not yet tested.

Choose **Cleanup › Apple's on-device model** in the menu (or set `"cleanup": "apple"`) and the cleanup runs on Apple's built-in model through the Foundation Models framework, inside the app. Like llama.cpp, nothing leaves the Mac. Unlike it, there's no model for this tool to download and no server to keep running. The model does use memory while it runs, but macOS loads it on demand and can page it out, so nothing holds about 6 GB the way llama-server does.

**Requirements**

- macOS 26 or later.
- Apple Intelligence turned on (System Settings › Apple Intelligence & Siri), with its models finished downloading. They take several GB of disk.
- An app built with the macOS 26 SDK (Xcode 26 or the Command Line Tools for macOS 26). Otherwise the menu shows Apple as "not available" and says why.

**How it works.** The app sends the model the same message the other backends get (spelling hints plus the transcript), with `prompt.md` as its instructions. It uses the permissive guardrails Apple provides for transforming text, because the standard ones can block clinical or otherwise sensitive words in what you dictate. Temperature is 0, so the same transcript gives the same result. You get the raw transcript whenever the model is unavailable, generation fails (a guardrail, the context limit, rate limiting), it takes longer than `api_timeout_seconds`, or a drift check fires.

## Alternative: Claude Haiku

Not yet tested on a real Mac.

Choose **Cleanup › Claude Haiku** in the menu (or set `"cleanup": "anthropic"`) to send the transcript to Claude Haiku 5.5.

**API key in the Keychain.** Create a key in the Anthropic Console (a separate key with a monthly spend limit is a good idea), then:

```bash
security add-generic-password -s anthropic-dictation -a "$USER" -w
```

It prompts for the key, so the key never lands in your shell history. To replace it later, add `-U`. macOS may ask once whether Dictation may read the item.

**Cost.** Each dictation sends roughly 400 tokens and gets back about 100. At Haiku 5.5's current list price ($0.10 / $0.50 per million tokens) that's around $0.10 per thousand dictations.

**Speed.** Thinking is switched off for Haiku (and set to `between_tools` for Sonnet 5.5, which can't switch it off). A slow call usually means the network.

**Privacy.** The key is read from the Keychain for each call and never written to a file or the logs. The text before the cursor is never sent. API traffic falls under Anthropic's commercial terms, not consumer terms; check your organization's data-retention settings in the Console if that matters for what you dictate.

## Setting up Parakeet

Parakeet is NVIDIA's English speech model, run here through MLX. It's the default once it's set up: fast, and accurate for English. It ignores the vocabulary prompt and the language setting; the cleanup model still gets your spelling hints. For other languages, choose Whisper.

Install Parakeet once. The last line downloads its model once (about 1.2 GB); after that it runs offline.

```bash
brew install ffmpeg python@3.12
/opt/homebrew/bin/python3.12 -m venv ~/.dictation/venv
~/.dictation/venv/bin/pip install parakeet-mlx
HF_HUB_DISABLE_TELEMETRY=1 ~/.dictation/venv/bin/python -c 'from parakeet_mlx import from_pretrained; from_pretrained("mlx-community/parakeet-tdt-0.6b-v2")'
```

If you haven't picked a speech model in the menu, the app switches from Whisper to Parakeet by itself once it finds Parakeet, using the Python in `~/.dictation/venv`. If you have, choose **Transcription › Parakeet** in the menu bar menu (or in Settings). Choose Whisper to switch back; your choice is saved and stays. The setup window shows these commands if Parakeet isn't installed yet. `parakeet_python` and `parakeet_model` in `config.json` point it elsewhere.

## Privacy

- **Network.** With the default local cleanup, the app makes two requests, both to 127.0.0.1: the clip to whisper-server on port 8178 and the transcript to llama-server on port 8179. Both servers listen on 127.0.0.1 only. Apple cleanup makes only the first request and runs the model inside macOS. Only the Claude backend sends anything off the machine, to `https://api.anthropic.com/v1/messages`. Apart from that, the app goes online only to download the models in the setup window.
- **Text before the cursor.** Read only for the local backends and never sent off the Mac.
- **Nothing kept.** The recording stays in memory and is dropped after each dictation. The logs show timings and error reasons only, never your words.

## Troubleshooting

| Symptom | Check |
|---|---|
| Nothing happens on the key | Accessibility permission for Dictation. After an update, remove Dictation from the Accessibility list with the minus button and add it again (or choose **Set up…**): macOS ties the permission to each build's signature |
| Always "No speech" | Microphone permission for Dictation (System Settings › Privacy & Security › Microphone) |
| "Servers stopped" or the menu says a server is stopped | **Start servers** in the menu; if one won't start, its log in `~/Library/Logs/Dictation` says why |
| Raw text pasted instead of cleaned | `dictation.log` says why: timeout, server error, a drift check, or (Apple) model unavailable or a guardrail, or (Claude) no Keychain item or HTTP error |
| Your old clipboard got pasted | Raise `restore_clipboard_after_seconds` |
| Right Option types characters you need | Choose another key under **Hotkey** in the menu |

## Uninstall

Quit Dictation from its menu bar icon and drag it from Applications to the Bin. The models stay in `~/.dictation` (about 7 GB) and your settings in `~/.config/dictation`; delete those folders too if you don't want them. If you added an Anthropic key, it's in the Keychain as `anthropic-dictation`.

## License

MIT. See [LICENSE](LICENSE).
