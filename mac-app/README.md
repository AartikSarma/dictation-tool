# Dictation.app

A self-contained macOS menu bar app for private dictation. Hold the key, speak, let go: the text is transcribed, cleaned up and pasted at the cursor, all on your Mac.

## Build and install (recommended)

You need an Apple silicon Mac with macOS 14 or later, Xcode's command line tools (`xcode-select --install`) and Homebrew. From a clone of the repository:

```bash
git clone https://github.com/AartikSarma/dictation-tool.git ~/dictation-tool
cd ~/dictation-tool
./install-app.sh
```

`install-app.sh` checks the Mac, installs CMake with Homebrew if it's missing, runs `scripts/build-app.sh`, copies the app to Applications (asking before it replaces an older copy) and opens it. If the older Hammerspoon version of this tool is set up, it offers to remove it. To update, `git pull` and run it again. macOS doesn't block an app built on the same Mac, so there's no Open Anyway step.

## Download a prebuilt copy

You need an Apple silicon Mac with macOS 14 or later. Nothing else: the servers are inside the app, and it downloads the models itself.

1. Download `Dictation-<version>.zip` from the latest release: https://github.com/AartikSarma/dictation-tool/releases/latest
2. Double-click the zip, then drag Dictation into Applications.
3. Open Dictation. The app isn't signed with an Apple Developer ID, so macOS says it can't check it for malicious software and won't open it. Click **Done** (or **OK**), open **System Settings › Privacy & Security**, scroll down to the message about Dictation and click **Open Anyway**, then confirm with your password. You do this once per version.
4. The setup window asks for the microphone and Accessibility, then downloads the two models (about 7 GB) unless they're already in `~/.dictation/models`.

If you'd rather use Terminal for step 3, this removes the download flag so the app opens normally: `xattr -dr com.apple.quarantine /Applications/Dictation.app`

**After an update:** macOS ties the Accessibility permission to the app's signature, and each unsigned version has a new one. If the hotkey stops working after you install a new version, open System Settings › Privacy & Security › Accessibility, select Dictation, remove it with the minus button, then add it again (or run Set up… from the menu bar icon). The microphone permission may need the same.

To publish a new version, push a tag such as `v0.2.0`; `.github/workflows/release.yml` builds the app with both servers inside, zips it and attaches it to a release.

## What it does

- **Hold to talk:** Right Option by default (Right Command, Right Control, Right Shift or Fn in the menu). Pressing another key while you hold it cancels, so shortcuts that use the key still work.
- **Recording:** AVAudioEngine, converted to 16 kHz mono, with the same floating pill and level bars.
- **Transcription and cleanup:** the app starts `whisper-server` and `llama-server` itself, on 127.0.0.1 ports 8178 and 8179, and stops them when you quit. If something already answers on those ports (a server you started yourself), it uses that instead and leaves it alone.
- **Models:** reuses what's already in `~/.dictation/models`. Otherwise the setup window downloads them once, with progress: Whisper large-v3-turbo (about 1.6 GB) and Gemma 4 E4B (about 5.4 GB).
- **Settings files:** `~/.config/dictation/config.json`, the three cleanup prompts (`prompt.md`, `prompt-formal.md`, `prompt-casual.md`) and `vocabulary.txt`. The main keys are in the [top-level README](../README.md#configuration); the app-only ones are below. Changing a setting from the app rewrites `config.json` with its keys sorted.
- **Pipeline:** vocabulary in the Whisper prompt, the text before the cursor as context for local cleanup only, the drift checks, and falling back to the raw transcript when the cleanup fails or takes too long.
- **Transcription choices:** Parakeet or Whisper, under Transcription in the menu. Parakeet runs `parakeet_server.py`, which ships inside the app, under the Python you installed `parakeet-mlx` into (`~/.dictation/venv` by default, as in [Setting up Parakeet](../README.md#setting-up-parakeet)); the setup window shows the commands. Bundling Python and MLX would add gigabytes to the app, so it doesn't, and Whisper is what works straight after install. Until you choose one in the menu, the app uses Parakeet whenever it's set up and Whisper otherwise, and switches by itself (between dictations) when you finish setting Parakeet up. Switching stops one server and starts the other on the same port.
- **Cleanup choices:** the local model (Gemma 4 E4B), Apple's on-device model on macOS 26, Claude Haiku with the key from the same Keychain item, or off. The text before the cursor is never sent to Claude.
- **Cleanup levels:** Standard, Formal or Casual, each with its own prompt file. The default level and a table of per-app levels are in Settings; the menu shows the level for the app in front, sets it for that app, or overrides it for the next dictation only. See [Cleanup levels](../README.md#cleanup-levels).
- **Menu and windows:** server status, stop and start the servers, pause, launch at login, cleanup and hotkey choices, a settings window, and a setup window for the microphone, Accessibility and the models.

What it doesn't do: hotkey chords (`{"mods": [...], "key": ...}` in an older `config.json` falls back to Right Option) or Intel Macs.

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

### After a rebuild

An ad hoc signature changes with every build, and macOS ties the Accessibility and microphone permissions to it. After rebuilding, macOS may treat the app as new: if the hotkey stops working, remove Dictation from Accessibility in System Settings and add it again. A Developer ID signature (below) doesn't have this problem.

## Settings only the app uses

| Key | Default | What it does |
| --- | --- | --- |
| `manage_servers` | `true` | Start and stop the two servers. Set to `false` to run them yourself. |
| `whisper_model_path` | `~/.dictation/models/ggml-large-v3-turbo.bin` | The Whisper model. |
| `whisper_model_url` | Hugging Face, whisper.cpp's repo | Where the setup window downloads it from. |
| `llama_model` | `bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M` | Repo and quantization, as `llama-server -hf` takes them. A file that still names MedGemma, which the app no longer offers, goes back to Gemma and the app removes the key. |
| `llama_model_path` | none | A `.gguf` file to use instead. |
| `transcriber` | none: Parakeet if it's set up, otherwise Whisper | `"parakeet"` or `"whisper"`, written when you choose one in the menu. |
| `parakeet_python` | `~/.dictation/venv/bin/python` | The Python with `parakeet-mlx` installed. |
| `parakeet_model` | `mlx-community/parakeet-tdt-0.6b-v2` | The Parakeet model, downloaded once into Hugging Face's cache (`~/.cache/huggingface`). |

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
- Cleanup levels and the per-app table. The unit tests cover the settings and check the three prompt files, but the Formal and Casual prompts haven't run against a model, and the Settings table and menu haven't been opened on a Mac.
- Claude Haiku. Reading the key from a Keychain item that `security add-generic-password` made may make macOS ask once whether Dictation may use it.
