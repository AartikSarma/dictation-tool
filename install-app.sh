#!/bin/bash
# Builds Dictation.app from this repository and installs it in /Applications.
#
# Safe to re-run: after `git pull`, run it again to update. It installs
# CMake with Homebrew if it's missing, but nothing else. It asks before
# replacing an app that's already installed. If the older Hammerspoon
# version of this tool is set up, it offers to remove it, keeping your
# models and settings.
#
# Usage: ./install-app.sh
set -euo pipefail

src="$(cd "$(dirname "$0")" && pwd)"
# APPS_DIR, BUILD_APP and BUILT_APP are for tests/test_install_app.sh.
apps="${APPS_DIR:-/Applications}"
build="${BUILD_APP:-$src/mac-app/scripts/build-app.sh}"
built="${BUILT_APP:-$src/mac-app/build/Dictation.app}"
dest="$apps/Dictation.app"
gui="gui/$(id -u)"

say() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf '\nError: %s\n' "$*" >&2; exit 1; }
ask() { # question; yes unless they answer n. Yes without a terminal.
  local answer
  [ -t 0 ] || return 0
  read -r -p "    $1 [Y/n] " answer
  [[ ! $answer =~ ^[Nn] ]]
}
running() { pgrep -f "$dest/Contents/MacOS/Dictation" >/dev/null 2>&1; }

# --- 1. This Mac ----------------------------------------------------------------
say "Checking this Mac"
[ "$(uname -s)" = Darwin ] || die "this installs on macOS only."
# A Terminal running under Rosetta reports x86_64, so ask sysctl too.
[ "$(uname -m)" = arm64 ] || [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] ||
  die "this needs an Apple silicon Mac (M1 or later). Intel Macs aren't supported."
macos="$(sw_vers -productVersion)"
[ "${macos%%.*}" -ge 14 ] || die "the app needs macOS 14 or later; this Mac has $macos."
note "Apple silicon, macOS $macos"

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null; then
  printf '\n    The Xcode command line tools are needed to build the app.\n'
  if ask "Open Apple's installer for them now?"; then
    xcode-select --install || true
  fi
  die "install the Xcode command line tools, then run ./install-app.sh again."
fi
note "Xcode command line tools: $(xcode-select -p)"

if ! command -v brew >/dev/null; then
  [ -x /opt/homebrew/bin/brew ] &&
    die "Homebrew is installed but not on your PATH. Run: eval \"\$(/opt/homebrew/bin/brew shellenv)\", then ./install-app.sh again."
  die "Homebrew isn't installed. It's needed for CMake, which builds the two servers inside the app. Install it from https://brew.sh, open a new Terminal window, and run ./install-app.sh again."
fi
if command -v cmake >/dev/null; then
  note "cmake already installed"
else
  say "Installing CMake with Homebrew"
  brew install cmake
fi

# --- 2. Build -------------------------------------------------------------------
say "Building Dictation.app (a few minutes the first time)"
"$build"
[ -d "$built" ] || die "the build didn't produce $built."

# --- 3. Install -----------------------------------------------------------------
say "Installing in $apps"
if [ -e "$dest" ]; then
  if ! ask "Replace the Dictation.app that's already there?"; then
    note "Left $dest as it was. The new build is in $built."
    exit 0
  fi
  if running; then
    [ -t 0 ] || die "Dictation is running. Quit it from its menu bar icon, then run ./install-app.sh again."
    note "Dictation is running. Choose Quit Dictation from its menu bar icon, then press Return."
    while running; do read -r _ || exit 1; done
  fi
  rm -rf "$dest"
fi
ditto "$built" "$dest"
note "installed $dest"

# --- 4. The older Hammerspoon version ------------------------------------------
# Earlier versions of this repository ran from Hammerspoon, with launchd
# keeping the two servers up. Both would react to the hotkey and paste twice.
# REMOVE_HAMMERSPOON=1 removes it without asking (for the tests).
init="$HOME/.hammerspoon/init.lua"
require_line='dictation = require("dictation").start()'
agents=(whisper-server parakeet-server llama-server)
old_version() {
  grep -qs 'require("dictation")' "$init" && return 0
  local name
  for name in "${agents[@]}"; do
    launchctl print "$gui/com.dictation.$name" >/dev/null 2>&1 && return 0
    [ -e "$HOME/Library/LaunchAgents/com.dictation.$name.plist" ] && return 0
  done
  return 1
}
remove_old_version() {
  local name tmp
  for name in "${agents[@]}"; do
    launchctl bootout "$gui/com.dictation.$name" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/com.dictation.$name.plist"
  done
  rm -f "$HOME/.dictation/dictate.sh" "$HOME/.dictation/parakeet_server.py" "$HOME/.dictation/apple-cleanup"
  rm -f "$HOME/.hammerspoon/dictation.lua" "$HOME/.hammerspoon/dictation_ui.lua"
  if grep -qsxF "$require_line" "$init"; then
    tmp=$(mktemp)
    grep -vxF "$require_line" "$init" > "$tmp" || true
    cat "$tmp" > "$init"
    rm -f "$tmp"
  fi
}
if old_version; then
  say "The older Hammerspoon version is set up too"
  note "Both would react to the hotkey and paste twice."
  if [ "${REMOVE_HAMMERSPOON:-0}" = 1 ] ||
    { [ -t 0 ] && ask "Remove it? Your models, settings and word list stay."; }; then
    remove_old_version
    grep -qs 'require("dictation")' "$init" &&
      note "Remove the line with require(\"dictation\") from ~/.hammerspoon/init.lua by hand."
    note "Removed. Reload Hammerspoon's config, or quit it if you don't use it otherwise."
    note "Homebrew packages (Hammerspoon, sox, whisper-cpp, llama.cpp) stay installed;"
    note "brew uninstall removes any you no longer want."
  else
    note "Left it in place. Run ./install-app.sh again in Terminal to remove it."
    note "Until then, the app uses the servers that version runs."
  fi
fi

# --- 5. Open --------------------------------------------------------------------
say "Opening Dictation"
open "$dest"
cat <<EOF

Done. The setup window asks for the microphone and Accessibility, then
downloads the two models (about 7 GB) unless they're already here.

After an update, if the hotkey stops working, open System Settings ›
Privacy & Security › Accessibility, remove Dictation with the minus button
and add it again. Each build is signed separately, and macOS ties the
permission to the signature.
EOF
