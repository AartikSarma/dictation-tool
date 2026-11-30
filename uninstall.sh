#!/bin/bash
# Removes the dictation tool: stops its background servers and deletes the
# files install.sh put in place. Downloaded models stay unless you ask.
#
# Usage: ./uninstall.sh                  keep models and your config
#        ./uninstall.sh --remove-models  also delete ~/.dictation/models (about 7 GB)
#        ./uninstall.sh --purge          also delete models, your config and the Parakeet venv
#
# Homebrew packages (Hammerspoon, sox, whisper-cpp, llama.cpp) are left
# installed; remove them with brew uninstall if you no longer want them.
set -euo pipefail

remove_models=0
remove_config=0
for arg in "$@"; do
  case $arg in
    --remove-models) remove_models=1 ;;
    --purge) remove_models=1; remove_config=1 ;;
    -h | --help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) printf 'Unknown option: %s (try --help)\n' "$arg" >&2; exit 2 ;;
  esac
done

gui="gui/$(id -u)"
require_line='dictation = require("dictation").start()'

echo "==> Stopping the background servers"
for name in whisper-server parakeet-server llama-server; do
  launchctl bootout "$gui/com.dictation.$name" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/com.dictation.$name.plist"
done

echo "==> Removing installed files"
rm -f "$HOME/.dictation/dictate.sh" "$HOME/.dictation/parakeet_server.py" "$HOME/.dictation/apple-cleanup"
rm -f "$HOME/.hammerspoon/dictation.lua" "$HOME/.hammerspoon/dictation_overlay.lua"

init="$HOME/.hammerspoon/init.lua"
if [ -f "$init" ] && grep -qxF "$require_line" "$init"; then
  tmp=$(mktemp)
  grep -vxF "$require_line" "$init" > "$tmp" || true
  cat "$tmp" > "$init"
  rm -f "$tmp"
  echo "    removed the dictation line from init.lua (reload Hammerspoon's config)"
fi

if [ "$remove_models" = 1 ]; then
  echo "==> Removing downloaded models"
  rm -rf "$HOME/.dictation/models"
else
  echo "    kept the downloaded models in ~/.dictation/models (--remove-models deletes them)"
fi

if [ "$remove_config" = 1 ]; then
  echo "==> Removing your config and the Parakeet environment"
  rm -rf "$HOME/.config/dictation" "$HOME/.dictation/venv"
else
  echo "    kept your config in ~/.config/dictation (--purge deletes it)"
fi

rmdir "$HOME/.dictation" 2>/dev/null || true
echo "==> Done. Your Anthropic key, if you added one, is still in the Keychain as anthropic-dictation."
