# Dictation.app

A self-contained macOS menu bar app that does what the Hammerspoon setup does, with no Hammerspoon, launchd agents or shell scripts. Hold the key, speak, let go: the text is transcribed, cleaned up and pasted at the cursor, all on your Mac.

## Build and install (recommended)

You need an Apple silicon Mac with macOS 14 or later, Xcode's command line tools (`xcode-select --install`) and Homebrew. From a clone of the repository:

```bash
git clone https://github.com/AartikSarma/dictation-tool.git ~/dictation-tool
cd ~/dictation-tool
./install-app.sh
```

`install-app.sh` checks the Mac, installs CMake with Homebrew if it's missing, runs `scripts/build-app.sh`, copies the app to Applications (asking before it replaces an older copy) and opens it. It doesn't remove the Hammerspoon version; if that's set up, it says so (see [Alongside the Hammerspoon version](#alongside-the-hammerspoon-version)). To update, `git pull` and run it again. macOS doesn't block an app built on the same Mac, so there's no Open Anyway step.

## Download a prebuilt copy

You need an Apple silicon Mac with macOS 14 or later. Nothing else: the servers are inside the app, and it downloads the models itself.

1. Download `Dictation-<version>.zip` from the latest release: https://github.com/AartikSarma/dictation-tool/releases/latest
2. Double-click the zip, then drag Dictation into Applications.
3. Open Dictation. The app isn't signed with an Apple Developer ID, so macOS says it can't check it for malicious software and won't open it. Click **Done** (or **OK**), open **System Settings › Privacy & Security**, scroll down to the message about Dictation and click **Open Anyway**, then confirm with your password. You do this once per version.
4. The setup window asks for the microphone and Accessibility, then downloads the two models (about 7 GB) unless `install.sh` already did.

If you'd rather use Terminal for step 3, this removes the download flag so the app opens normally: `xattr -dr com.apple.quarantine /Applications/Dictation.app`

**After an update:** macOS ties the Accessibility permission to the app's signature, and each unsigned version has a new one. If the hotkey stops working after you install a new version, open System Settings › Privacy & Security › Accessibility, select Dictation, remove it with the minus button, then add it again (or run Set up… from the menu bar icon). The microphone permission may need the same.

To publish a new version, push a tag such as `v0.2.0`; `.github/workflows/release.yml` builds the app with both servers inside, zips it and attaches it to a release.

## What it does

- **Hold to talk:** Right Option by default (Right Command, Right Control, Right Shift or Fn in the menu). Pressing another key while you hold it cancels, so shortcuts that use the key still work.
- **Recording:** AVAudioEngine, converted to 16 kHz mono, with the same floating pill and level bars.
- **Transcription and cleanup:** the app starts `whisper-server` and `llama-server` itself, on 127.0.0.1 ports 8178 and 8179, and stops them when you quit. If something already answers on those ports (the launchd agents from `install.sh`), it uses that instead and leaves it alone.
- **Models:** reuses what `install.sh` downloaded to `~/.dictation/models`. Otherwise the setup window downloads them once, with progress: Whisper large-v3-turbo (about 1.6 GB) and Gemma 4 E4B (about 5.4 GB).
- **Same files:** `~/.config/dictation/config.json`, `prompt.md` and `vocabulary.txt`. Every key the Hammerspoon version reads still works, and the app adds a few of its own (below). Changing a setting from the app rewrites `config.json` with its keys sorted.
- **Same pipeline as `dictate.sh`:** vocabulary in the Whisper prompt, the text before the cursor as context for local cleanup only, the drift checks, and falling back to the raw transcript when the cleanup fails or takes too long.
- **Transcription choices:** Whisper (default), or Parakeet under Transcription in the menu. Parakeet runs `parakeet_server.py`, which ships inside the app, under the Python you installed `parakeet-mlx` into (`~/.dictation/venv` by default, as in [Switching to Parakeet](../README.md#switching-to-parakeet)); the setup window shows the commands. Bundling Python and MLX would add gigabytes to an app most people use with Whisper, so the app doesn't. Switching stops one server and starts the other on the same port.
- **Cleanup choices:** the local model (default), Apple's on-device model on macOS 26, Claude Haiku with the key from the same Keychain item, or off. The text before the cursor is never sent to Claude.
- **Menu and windows:** server status, stop and start the servers, pause, launch at login, cleanup and hotkey choices, a settings window, and a setup window for the microphone, Accessibility and the models.

What it doesn't do: hotkey chords (`{"mods": [...], "key": ...}` in `config.json` falls back to Right Option) or Intel Macs.

## Build it by hand

You need an Apple silicon Mac with macOS 14 or later, Xcode or the Xcode command line tools (Swift 5.9 or newer), and Homebrew for CMake, which builds the servers. With `SKIP_SERVERS=1` (below) you need Homebrew's `whisper-cpp` and `llama.cpp` instead of CMake.

```bash
brew install cmake
git clone https://github.com/AartikSarma/dictation-tool.git ~/dictation-tool
cd ~/dictation-tool/mac-app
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

An ad hoc signature changes with every build, and macOS ties the Accessibility and microphone permissions to it. After rebuilding, macOS may treat the app as new: if the hotkey stops working, remove Dictation from Accessibility in System Settings and add it again. The same goes for Full Disk Access if you transcribe voice memos from the Voice Memos app. A Developer ID signature (below) doesn't have this problem.

## Settings only the app uses

| Key | Default | What it does |
| --- | --- | --- |
| `manage_servers` | `true` | Start and stop the two servers. Set to `false` to run them yourself. |
| `whisper_model_path` | `~/.dictation/models/ggml-large-v3-turbo.bin` | The Whisper model. |
| `whisper_model_url` | Hugging Face, whisper.cpp's repo | Where the setup window downloads it from. |
| `llama_model` | `bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M` | Repo and quantization, as `llama-server -hf` takes them. |
| `llama_model_path` | none | A `.gguf` file to use instead. |
| `transcriber` | `"whisper"` | `"parakeet"` runs Parakeet on the transcription port instead. |
| `parakeet_python` | `~/.dictation/venv/bin/python` | The Python with `parakeet-mlx` installed. |
| `parakeet_model` | `mlx-community/parakeet-tdt-0.6b-v2` | The Parakeet model, downloaded once into Hugging Face's cache (`~/.cache/huggingface`). |
| `memos_enabled`, `memos_source`, `memos_folder`, `memos_output_dir`, `memos_append_file`, `memos_cleanup` | | Voice memos; see [Voice memos](../README.md#voice-memos) and the table in [Configuration](../README.md#configuration). |

Logs are in `~/Library/Logs/Dictation`: `dictation.log` has timings and fallback reasons (never your words), and each server has its own log.

## Making a downloadable .dmg

`./scripts/build-app.sh --dmg` makes `build/Dictation.dmg`. With the ad hoc signature, like the releases, other Macs block it until you click Open Anyway, and permissions reset with each version. To hand out a .dmg that opens normally:

1. **Join the Apple Developer Program** (99 USD a year) and create a **Developer ID Application** certificate in Xcode under Settings › Accounts › Manage Certificates.
2. **Sign with the hardened runtime.** `SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build-app.sh --dmg` signs both helpers and the app with `--options runtime` and a secure timestamp, and adds the one entitlement the app needs, `com.apple.security.device.audio-input` (in `Resources/Dictation.entitlements`). Without it, the hardened runtime blocks the microphone.
3. **Notarize the .dmg:** store a notarytool login once with `xcrun notarytool store-credentials`, then run `xcrun notarytool submit build/Dictation.dmg --keychain-profile <profile> --wait`. Apple scans it and returns Accepted or a log of problems.
4. **Staple the ticket** so it opens offline: `xcrun stapler staple build/Dictation.dmg`.

None of this has been done. The app isn't sandboxed, so it can't go on the Mac App Store as is: the App Sandbox doesn't allow a global keyboard event tap or pasting into other apps.

## Not yet tested

- Apple's on-device model (`FoundationModels` on macOS 26). It compiles with the macOS 26 SDK but hasn't run.
- Parakeet in the app. The unit tests cover its settings and model lookup, but it hasn't run in the app on a Mac.
- Claude Haiku. Reading the key from a Keychain item that `security add-generic-password` made may make macOS ask once whether Dictation may use it.
- Voice memos. The unit tests cover which files are picked up, the record of what's done, splitting the audio at pauses, the paragraphs and the saved file, but the feature hasn't run on a Mac: reading the Voice Memos folder with Full Disk Access, the titles from Voice Memos' database, decoding .qta files, iCloud Drive downloads and the menu are all untried.
