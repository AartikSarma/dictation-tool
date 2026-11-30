#!/bin/bash
# Installs the dictation tool: README steps 1 to 7 in one go.
#
# Safe to re-run. It installs only the Homebrew packages that are missing,
# downloads each model only once, keeps your config.json and prompt.md if
# you've already got them, and reloads the background servers.
#
# Usage: ./install.sh
# Another cleanup model: LLAMA_MODEL=unsloth/gemma-4-E2B-it-GGUF:Q4_K_M ./install.sh
set -euo pipefail

LLAMA_MODEL="${LLAMA_MODEL:-bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M}"
WHISPER_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin"
DOWNLOAD_PORT=8199
DOWNLOAD_MINUTES="${DOWNLOAD_MINUTES:-60}"

src="$(cd "$(dirname "$0")" && pwd)"
models="$HOME/.dictation/models"
llama_cache="$models/llama"
agents="$HOME/Library/LaunchAgents"
gui="gui/$(id -u)"
require_line='dictation = require("dictation").start()'

say() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf '\nError: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || die "this installs on macOS only."
# Apple silicon only. A Terminal running under Rosetta reports x86_64, so ask sysctl too.
[ "$(uname -m)" = arm64 ] || [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] ||
  die "this needs an Apple silicon Mac (M1 or later). Intel Macs aren't supported."
command -v brew >/dev/null ||
  die "Homebrew isn't installed. Install it from https://brew.sh, open a new Terminal window, and run ./install.sh again."

# --- 1. Packages -------------------------------------------------------------
say "Checking Homebrew packages"
if brew list --cask hammerspoon >/dev/null 2>&1; then
  note "hammerspoon already installed"
else
  brew install --cask hammerspoon
fi
for pkg in sox whisper-cpp llama.cpp; do
  if brew list --formula "$pkg" >/dev/null 2>&1; then
    note "$pkg already installed"
  else
    brew install "$pkg"
  fi
done
command -v jq >/dev/null || brew install jq
for bin in rec whisper-server llama-server jq; do
  command -v "$bin" >/dev/null || die "$bin isn't on your PATH after installing. Open a new Terminal window and run ./install.sh again."
done

# --- 2. Files ----------------------------------------------------------------
say "Copying files"
mkdir -p "$HOME/.dictation" "$llama_cache" "$HOME/.config/dictation" "$HOME/.hammerspoon" "$agents" "$HOME/Library/Logs"
cp "$src/dictate.sh" "$src/parakeet_server.py" "$HOME/.dictation/"
chmod +x "$HOME/.dictation/dictate.sh"
cp "$src/dictation.lua" "$src/dictation_ui.lua" "$HOME/.hammerspoon/"
for f in config.json prompt.md; do
  dest="$HOME/.config/dictation/$f"
  if [ -e "$dest" ]; then
    if cmp -s "$src/$f" "$dest"; then
      note "$f is up to date"
    else
      note "kept your $f; the new default is in $src/$f if you want to compare"
    fi
  else
    cp "$src/$f" "$dest"
    note "added $f"
  fi
done
# Your vocabulary is personal, so it's only ever created, never replaced.
if [ -e "$HOME/.config/dictation/vocabulary.txt" ]; then
  note "kept your vocabulary.txt"
else
  cp "$src/vocabulary.example.txt" "$HOME/.config/dictation/vocabulary.txt"
  note "added vocabulary.txt; put your own terms in it"
fi

# --- 3. Whisper model --------------------------------------------------------
whisper_model="$models/ggml-large-v3-turbo.bin"
if [ -s "$whisper_model" ]; then
  say "Whisper model already downloaded"
else
  say "Downloading the Whisper model (about 1.6 GB)"
  curl -L --fail --progress-bar -o "$whisper_model.part" "$WHISPER_URL"
  mv "$whisper_model.part" "$whisper_model"
fi

# --- Background servers (launchd) --------------------------------------------
# Copies a plist with your home folder filled in, unloads any earlier copy,
# clears a disabled flag (which makes bootstrap fail with error 5), loads it.
load_agent() {
  local name=$1 plist="$agents/com.dictation.$1.plist"
  sed -e "s|__HOME__|$HOME|g" -e "s|bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M|$LLAMA_MODEL|g" \
    "$src/launchd/com.dictation.$name.plist" > "$plist"
  launchctl bootout "$gui/com.dictation.$name" 2>/dev/null || true
  sleep 1
  launchctl enable "$gui/com.dictation.$name"
  launchctl bootstrap "$gui" "$plist" ||
    die "couldn't start $name. See Troubleshooting in the README, and check System Settings > General > Login Items & Extensions > Allow in the Background."
  note "started $name"
}

# Waits up to SECS seconds for URL to answer. With "any", any HTTP reply
# counts (whisper-server has no health page); otherwise it must be a 2xx.
wait_for() {
  local url=$1 secs=$2 mode=${3:-ok} i fail=-f
  [ "$mode" = any ] && fail=""
  for ((i = 0; i < secs; i += 2)); do
    # shellcheck disable=SC2086
    curl -s --max-time 2 -o /dev/null $fail "$url" && return 0
    sleep 2
  done
  return 1
}

# --- 4. Transcription server ---------------------------------------------------
if launchctl print "$gui/com.dictation.parakeet-server" >/dev/null 2>&1; then
  say "Parakeet is running in Whisper's place, so the Whisper server is left off"
else
  say "Starting the Whisper server"
  load_agent whisper-server
fi

# --- 5. Cleanup model ------------------------------------------------------------
# The model's file name in the cache follows the repo and quantization in
# LLAMA_MODEL, e.g. ...gemma-4-E4B-it...Q4_K_M....gguf.
repo=${LLAMA_MODEL%%:*}
quant=${LLAMA_MODEL##*:}
[ "$quant" = "$LLAMA_MODEL" ] && quant=""
model_stem=${repo##*/}
model_stem=${model_stem%-GGUF}
model_stem=${model_stem#google_}
model_cached() {
  find -L "$llama_cache" -type f -iname "*${model_stem}*${quant}*.gguf" 2>/dev/null | grep -q .
}

if model_cached; then
  say "Cleanup model $LLAMA_MODEL already downloaded"
else
  say "Downloading the cleanup model $LLAMA_MODEL (a few GB; Gemma 4 E4B is about 5.4 GB)"
  note "This runs llama-server once on port $DOWNLOAD_PORT until the model has loaded."
  launchctl bootout "$gui/com.dictation.llama-server" 2>/dev/null || true
  dl_log="$HOME/Library/Logs/dictation-llama-download.log"
  LLAMA_CACHE="$llama_cache" llama-server -hf "$LLAMA_MODEL" --host 127.0.0.1 --port "$DOWNLOAD_PORT" --no-webui > "$dl_log" 2>&1 &
  dl_pid=$!
  trap 'kill "$dl_pid" 2>/dev/null || true' EXIT
  ok=0
  for ((i = 0; i < DOWNLOAD_MINUTES * 6; i++)); do
    if ! kill -0 "$dl_pid" 2>/dev/null; then
      tail -n 20 "$dl_log" >&2
      die "the model download stopped. The log above (also in $dl_log) says why."
    fi
    if curl -s --max-time 2 -f "http://127.0.0.1:$DOWNLOAD_PORT/health" >/dev/null; then
      ok=1
      break
    fi
    note "downloading... $(du -sh "$llama_cache" 2>/dev/null | cut -f1) so far"
    sleep 10
  done
  kill "$dl_pid" 2>/dev/null || true
  wait "$dl_pid" 2>/dev/null || true
  trap - EXIT
  [ "$ok" = 1 ] || die "the model didn't finish downloading in $DOWNLOAD_MINUTES minutes. Run ./install.sh again to resume."
  model_cached || die "the download finished but no matching .gguf file is in $llama_cache. See $dl_log."
fi

say "Starting the cleanup server"
load_agent llama-server

# --- 7. Hammerspoon ----------------------------------------------------------------
say "Hooking dictation into Hammerspoon"
init="$HOME/.hammerspoon/init.lua"
if [ -f "$init" ] && grep -qxF "$require_line" "$init"; then
  note "init.lua already loads it"
else
  printf '%s\n' "$require_line" >> "$init"
  note "added it to init.lua"
fi

# --- Checks ------------------------------------------------------------------------
say "Checking the servers"
failed=0
if launchctl print "$gui/com.dictation.parakeet-server" >/dev/null 2>&1 ||
  launchctl print "$gui/com.dictation.whisper-server" >/dev/null 2>&1; then
  if wait_for "http://127.0.0.1:8178/" 60 any; then
    note "transcription server: answering on port 8178"
  else
    note "transcription server: not answering yet; see ~/Library/Logs/dictation-whisper-server.log"
    failed=1
  fi
fi
if wait_for "http://127.0.0.1:8179/health" 120; then
  note "cleanup server: ready on port 8179"
else
  note "cleanup server: not ready yet; see ~/Library/Logs/dictation-llama-server.log"
  failed=1
fi

cat <<'EOF'

==> What's left to do by hand
    1. Open Hammerspoon.
    2. System Settings > Privacy & Security > Accessibility: turn on Hammerspoon.
    3. Hammerspoon menu > Reload Config. A small microphone appears in the menu bar.
    4. Hold Right Option, say a sentence, let go. Allow the microphone prompt.
    For Apple's on-device model or Claude Haiku instead, see the README.
EOF
if [ "$failed" = 1 ]; then
  printf '\nA server isn'"'"'t answering yet. Give it a minute, then run ./install.sh again.\n'
  exit 1
fi
