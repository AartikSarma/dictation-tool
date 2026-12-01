# Dictation.app (native, experimental)

A self-contained macOS menu bar app that does what the Hammerspoon setup does, with no Hammerspoon, launchd agents or shell scripts. Hold the key, speak, let go: the text is transcribed, cleaned up and pasted at the cursor, all on your Mac.

**Status: builds, but not yet run on a real Mac.** GitHub's macOS 15 and macOS 26 runners build the app and the two servers and pass the unit tests on every push (`.github/workflows/mac-app.yml`), but nobody has held the key and dictated with it yet. The Hammerspoon version in the repository root is unchanged and still works.

## What it does

- **Hold to talk:** Right Option by default (Right Command, Right Control, Right Shift or Fn in the menu). Pressing another key while you hold it cancels, so shortcuts that use the key still work.
- **Recording:** AVAudioEngine, converted to 16 kHz mono, with the same floating pill and level bars.
- **Transcription and cleanup:** the app starts `whisper-server` and `llama-server` itself, on 127.0.0.1 ports 8178 and 8179, and stops them when you quit. If something already answers on those ports (the launchd agents from `install.sh`), it uses that instead and leaves it alone.
- **Models:** reuses what `install.sh` downloaded to `~/.dictation/models`. Otherwise the setup window downloads them once, with progress: Whisper large-v3-turbo (about 1.6 GB) and Gemma 4 E4B (about 5.4 GB).
- **Same files:** `~/.config/dictation/config.json`, `prompt.md` and `vocabulary.txt`. Every key the Hammerspoon version reads still works, and the app adds a few of its own (below). Changing a setting from the app rewrites `config.json` with its keys sorted.
- **Same pipeline as `dictate.sh`:** vocabulary in the Whisper prompt, the text before the cursor as context for local cleanup only, the drift checks, and falling back to the raw transcript when the cleanup fails or takes too long.
- **Cleanup choices:** the local model (default), Apple's on-device model on macOS 26, Claude Haiku with the key from the same Keychain item, or off. The text before the cursor is never sent to Claude.
- **Menu and windows:** server status, stop and start the servers, pause, launch at login, cleanup and hotkey choices, a settings window, and a setup window for the microphone, Accessibility and the models.

What it doesn't do: hotkey chords (`{"mods": [...], "key": ...}` in `config.json` falls back to Right Option), Intel Macs, or Parakeet.

## Build it

You need an Apple silicon Mac with macOS 14 or later, Xcode or the Xcode command line tools (Swift 5.9 or newer), and CMake for the servers.

```bash
brew install cmake
cd ~/dictation-tool && git fetch && git checkout claude/swift-app-nysg7y
cd mac-app
./scripts/build-app.sh
```

This builds the app, then compiles whisper.cpp and llama.cpp from pinned releases into two self-contained server programs with Metal built in (a few minutes the first time), puts them in `Dictation.app/Contents/Helpers`, and signs everything ad hoc. The result is `mac-app/build/Dictation.app`.

To build only the app and use Homebrew's `whisper-server` and `llama-server` instead:

```bash
SKIP_SERVERS=1 ./scripts/build-app.sh
```

To run the unit tests for the pipeline, vocabulary and text rules:

```bash
swift test
```

Then install and open it:

```bash
cp -R build/Dictation.app /Applications/
open /Applications/Dictation.app
```

The setup window asks for the microphone and Accessibility. Accessibility lets the app see the hotkey, paste with ⌘V and read the text before the cursor; turn on Dictation in the list that opens.

### Alongside the Hammerspoon version

Don't run both at once: both would react to Right Option and paste twice. Either reload Hammerspoon without `require("dictation")`, or run `./uninstall.sh` from the repository root, which stops the launchd servers and keeps your models and config. With the launchd servers still running, the app uses them and shows "running (started outside the app)".

### After a rebuild

An ad hoc signature changes with every build, and macOS ties the Accessibility and microphone permissions to it. After rebuilding, macOS may treat the app as new: if the hotkey stops working, remove Dictation from Accessibility in System Settings and add it again. A Developer ID signature (below) doesn't have this problem.

## Settings only the app uses

| Key | Default | What it does |
| --- | --- | --- |
| `manage_servers` | `true` | Start and stop the two servers. Set to `false` to run them yourself. |
| `whisper_model_path` | `~/.dictation/models/ggml-large-v3-turbo.bin` | The Whisper model. |
| `whisper_model_url` | Hugging Face, whisper.cpp's repo | Where the setup window downloads it from. |
| `llama_model` | `bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M` | Repo and quantization, as `llama-server -hf` takes them. |
| `llama_model_path` | none | A `.gguf` file to use instead. |

Logs are in `~/Library/Logs/Dictation`: `dictation.log` has timings and fallback reasons (never your words), and each server has its own log.

## Making a downloadable .dmg

`./scripts/build-app.sh --dmg` makes `build/Dictation.dmg`. With the ad hoc signature it runs only on the Mac that built it; on any other Mac, Gatekeeper refuses to open it. To hand out a .dmg that opens normally:

1. **Join the Apple Developer Program** (99 USD a year) and create a **Developer ID Application** certificate in Xcode under Settings › Accounts › Manage Certificates.
2. **Sign with the hardened runtime.** `SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build-app.sh --dmg` signs both helpers and the app with `--options runtime` and a secure timestamp, and adds the one entitlement the app needs, `com.apple.security.device.audio-input` (in `Resources/Dictation.entitlements`). Without it, the hardened runtime blocks the microphone.
3. **Notarize the .dmg:** store a notarytool login once with `xcrun notarytool store-credentials`, then run `xcrun notarytool submit build/Dictation.dmg --keychain-profile <profile> --wait`. Apple scans it and returns Accepted or a log of problems.
4. **Staple the ticket** so it opens offline: `xcrun stapler staple build/Dictation.dmg`.

None of this has been done. The app isn't sandboxed, so it can't go on the Mac App Store as is: the App Sandbox doesn't allow a global keyboard event tap or pasting into other apps.

## Not tested yet

The build and the unit tests run on GitHub's Macs, and the pinned whisper.cpp and llama.cpp releases build into servers that start. Nothing has been used by hand yet: the hotkey, recording, pasting, the pill, the windows and the downloads all need a first real try. In particular:

- The cleanup model's file name: the app asks Hugging Face's API for the `.gguf` in the repo that matches the quantization, because it couldn't be checked from here.
- Apple's on-device model (`FoundationModels` on macOS 26). It compiles with the macOS 26 SDK but hasn't run.
- Launch at login with an ad hoc signature, and how macOS keeps the Accessibility permission across rebuilds.
- Reading the Claude key from a Keychain item that `security add-generic-password` made: macOS may ask once whether Dictation may use it.
