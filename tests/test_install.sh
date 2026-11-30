#!/bin/bash
# Tests install.sh and uninstall.sh against stand-ins for brew, launchctl,
# curl, llama-server, uname and sleep, in a throwaway home folder.
# Runs on Linux or macOS: bash tests/test_install.sh
# The checks pass "$1" to sh -c on purpose, so single quotes are right here.
# shellcheck disable=SC2016
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
stubs="$work/stubs"
mkdir -p "$stubs" "$work/home"
real_sleep="$(command -v sleep)"
pass=0 fail=0

check() { # description, test command...
  local desc=$1; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $desc"
  else fail=$((fail + 1)); echo "FAIL $desc"; fi
}

# Every stub appends its name and arguments to calls.log.
cat > "$stubs/brew" <<'EOF'
#!/bin/bash
echo "brew $*" >> "$STUB_DIR/calls.log"
case $1 in
  list) pkg=${!#}; [ -e "$STUB_DIR/installed_$pkg" ] ;;
  install)
    pkg=${!#}; touch "$STUB_DIR/installed_$pkg"
    case $pkg in
      sox) ln -sf "$STUB_DIR/true" "$STUB_DIR/rec" ;;
      whisper-cpp) ln -sf "$STUB_DIR/true" "$STUB_DIR/whisper-server" ;;
      jq) ;;
    esac ;;
esac
EOF
cat > "$stubs/launchctl" <<'EOF'
#!/bin/bash
echo "launchctl $*" >> "$STUB_DIR/calls.log"
case $1 in
  print) [[ $2 == */com.dictation.parakeet-server ]] && [ -e "$STUB_DIR/parakeet_loaded" ] && exit 0
         [[ $2 == */com.dictation.whisper-server ]] && exit 0
         exit 1 ;;
  bootout) exit 3 ;;
esac
EOF
cat > "$stubs/curl" <<'EOF'
#!/bin/bash
echo "curl $*" >> "$STUB_DIR/calls.log"
args="$*"
out=""
while [ $# -gt 0 ]; do
  case $1 in -o) out=$2; shift ;; esac
  shift
done
[ -e "$STUB_DIR/servers_down" ] && exit 7
# The download server answers only once its model is written.
case $args in *:8199/*) [ -e "$STUB_DIR/dl_ready" ] || exit 7 ;; esac
if [ -n "$out" ] && [ "$out" != /dev/null ]; then echo model > "$out"; fi
exit 0
EOF
# llama-server, run by install.sh only to download: writes the model into
# LLAMA_CACHE the way llama.cpp does, then serves until killed. Current
# llama.cpp uses the Hugging Face layout (the .gguf in snapshots/ is a
# symlink into blobs/); older versions wrote one flat file.
cat > "$stubs/llama-server" <<EOF
#!/bin/bash
echo "llama-server \$*" >> "\$STUB_DIR/calls.log"
rm -f "\$STUB_DIR/dl_ready"
[ -e "\$STUB_DIR/download_fails" ] && { echo "error: download failed"; exit 1; }
repo=\${2%%:*}; quant=\${2##*:}
file=\${repo##*/}; file=\${file%-GGUF}-\$quant.gguf
if [ -e "\$STUB_DIR/flat_cache" ]; then
  echo gguf > "\$LLAMA_CACHE/\${repo//\//_}_\$file"
else
  dir="\$LLAMA_CACHE/models--\${repo//\//--}"
  mkdir -p "\$dir/blobs" "\$dir/snapshots/0123abc"
  echo gguf > "\$dir/blobs/sha256-0123abc"
  ln -sf ../../blobs/sha256-0123abc "\$dir/snapshots/0123abc/\$file"
fi
touch "\$STUB_DIR/dl_ready"
exec "$real_sleep" 30
EOF
printf '#!/bin/bash\n[ "$1" = -m ] && echo "${FAKE_ARCH:-arm64}" || echo Darwin\n' > "$stubs/uname"
printf '#!/bin/bash\nexit 0\n' > "$stubs/sleep"
printf '#!/bin/bash\nexit 0\n' > "$stubs/true"
chmod +x "$stubs"/*

run_install() { # extra env assignments... -> sets code, out
  rm -f "$stubs/dl_ready"
  out=$(env HOME="$work/home" STUB_DIR="$stubs" PATH="$stubs:$PATH" "$@" bash "$root/install.sh" 2>&1)
  code=$?
}
run_uninstall() {
  out=$(env HOME="$work/home" STUB_DIR="$stubs" PATH="$stubs:$PATH" bash "$root/uninstall.sh" "$@" 2>&1)
  code=$?
}
calls() { cat "$stubs/calls.log" 2>/dev/null; }
reset_calls() { : > "$stubs/calls.log"; }
H="$work/home"
line='dictation = require("dictation").start()'

# --- Missing Homebrew ----------------------------------------------------------
mv "$stubs/brew" "$stubs/brew.off"
out=$(env HOME="$H" STUB_DIR="$stubs" PATH="$stubs:/usr/bin:/bin" bash "$root/install.sh" 2>&1); code=$?
check "no Homebrew: stops with an error" test "$code" != 0
check "no Homebrew: says where to get it" grep -q "brew.sh" <<<"$out"
check "no Homebrew: copies nothing" test ! -e "$H/.dictation/dictate.sh"
mv "$stubs/brew.off" "$stubs/brew"

# --- Intel Mac: stops before touching anything ------------------------------------
reset_calls
run_install FAKE_ARCH=x86_64
check "Intel Mac fails" test "$code" != 0
check "Intel Mac says why" grep -q "Apple silicon" <<<"$out"
check "Intel Mac installs nothing" sh -c '! grep -q "brew install" "$1"' _ "$stubs/calls.log"
check "Intel Mac writes nothing" test ! -e "$work/home/.dictation"
reset_calls

# --- First install --------------------------------------------------------------
reset_calls
mkdir -p "$H/.hammerspoon"; echo 'hs.alert("hi")' > "$H/.hammerspoon/init.lua"
run_install
check "first run succeeds" test "$code" = 0
[ "$code" = 0 ] || echo "$out"
check "installs hammerspoon" grep -q "brew install --cask hammerspoon" <(calls)
check "installs sox, whisper-cpp and llama.cpp" sh -c 'grep -q "brew install sox" "$1" && grep -q "brew install whisper-cpp" "$1" && grep -q "brew install llama.cpp" "$1"' _ "$stubs/calls.log"
check "dictate.sh copied and executable" test -x "$H/.dictation/dictate.sh"
check "parakeet_server.py copied" test -f "$H/.dictation/parakeet_server.py"
check "dictation.lua copied" cmp -s "$root/dictation.lua" "$H/.hammerspoon/dictation.lua"
check "dictation_ui.lua copied" cmp -s "$root/dictation_ui.lua" "$H/.hammerspoon/dictation_ui.lua"
check "config.json copied" cmp -s "$root/config.json" "$H/.config/dictation/config.json"
check "prompt.md copied" cmp -s "$root/prompt.md" "$H/.config/dictation/prompt.md"
check "vocabulary.txt started from the example" cmp -s "$root/vocabulary.example.txt" "$H/.config/dictation/vocabulary.txt"
check "whisper model downloaded" test -s "$H/.dictation/models/ggml-large-v3-turbo.bin"
check "no partial whisper file left" test ! -e "$H/.dictation/models/ggml-large-v3-turbo.bin.part"
check "llama model downloaded with Gemma 4 E4B" grep -q "llama-server -hf bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M --host 127.0.0.1 --port 8199" <(calls)
check "llama model in the cache (Hugging Face layout, symlinked)" sh -c 'test -L "$1"/models--bartowski--google_gemma-4-E4B-it-GGUF/snapshots/*/google_gemma-4-E4B-it-Q4_K_M.gguf' _ "$H/.dictation/models/llama"
check "finds the symlinked model after downloading" sh -c '! printf "%s" "$1" | grep -q "no matching .gguf"' _ "$out"
check "download server stopped" sh -c '! pgrep -fx "$1 30" >/dev/null' _ "$real_sleep"
for name in whisper-server llama-server; do
  plist="$H/Library/LaunchAgents/com.dictation.$name.plist"
  check "$name plist installed" test -f "$plist"
  check "$name plist has home filled in" sh -c '! grep -q __HOME__ "$1" && grep -q "$2" "$1"' _ "$plist" "$H"
  check "$name: bootout, enable, bootstrap in order" sh -c '
    b=$(grep -n "launchctl bootout gui/[0-9]*/com.dictation.$2\$" "$1" | tail -1 | cut -d: -f1)
    e=$(grep -n "launchctl enable gui/[0-9]*/com.dictation.$2\$" "$1" | tail -1 | cut -d: -f1)
    s=$(grep -n "launchctl bootstrap gui/[0-9]* .*com.dictation.$2.plist" "$1" | tail -1 | cut -d: -f1)
    [ -n "$b" ] && [ -n "$e" ] && [ -n "$s" ] && [ "$b" -lt "$e" ] && [ "$e" -lt "$s" ]' _ "$stubs/calls.log" "$name"
done
check "llama plist names Gemma 4 E4B" grep -q "bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M" "$H/Library/LaunchAgents/com.dictation.llama-server.plist"
check "init.lua gets the require line" grep -qxF "$line" "$H/.hammerspoon/init.lua"
check "init.lua keeps what was there" grep -q 'hs.alert("hi")' "$H/.hammerspoon/init.lua"
check "prints what's left by hand" grep -q "Accessibility" <<<"$out"

# --- Second run: nothing downloaded or installed again ----------------------------
reset_calls
echo '{"cleanup": "apple"}' > "$H/.config/dictation/config.json"
echo "cliff -> CLIF" > "$H/.config/dictation/vocabulary.txt"
run_install
check "second run succeeds" test "$code" = 0
check "second run installs no packages" sh -c '! grep -q "brew install" "$1"' _ "$stubs/calls.log"
check "second run skips the whisper download" sh -c '! grep -q "ggml-large-v3-turbo.bin.part" "$1"' _ "$stubs/calls.log"
check "second run skips the llama download" sh -c '! grep -q "^llama-server" "$1"' _ "$stubs/calls.log"
check "second run reloads the servers" grep -q "launchctl bootstrap" <(calls)
check "your edited config.json is kept" grep -q '"apple"' "$H/.config/dictation/config.json"
check "says it kept your config" grep -q "kept your config.json" <<<"$out"
check "your vocabulary.txt is kept" test "$(cat "$H/.config/dictation/vocabulary.txt")" = "cliff -> CLIF"
check "says it kept your vocabulary" grep -q "kept your vocabulary.txt" <<<"$out"
check "require line appears once" test "$(grep -cxF "$line" "$H/.hammerspoon/init.lua")" = 1

# --- Another model -------------------------------------------------------------------
reset_calls
run_install LLAMA_MODEL=unsloth/gemma-4-E2B-it-GGUF:Q4_K_M
check "LLAMA_MODEL: downloads that model" grep -q "llama-server -hf unsloth/gemma-4-E2B-it-GGUF:Q4_K_M" <(calls)
check "LLAMA_MODEL: plist uses it" grep -q "unsloth/gemma-4-E2B-it-GGUF:Q4_K_M" "$H/Library/LaunchAgents/com.dictation.llama-server.plist"
check "LLAMA_MODEL: plist drops the default" sh -c '! grep -q "gemma-4-E4B" "$1"' _ "$H/Library/LaunchAgents/com.dictation.llama-server.plist"

# --- Older llama.cpp: one flat .gguf file in the cache ----------------------------------
reset_calls; touch "$stubs/flat_cache"
run_install LLAMA_MODEL=unsloth/Qwen3-4B-Instruct-2507-GGUF:Q4_K_M
check "flat cache file: install succeeds" test "$code" = 0
check "flat cache file: model found" sh -c 'test -f "$1"/unsloth_Qwen3-4B-Instruct-2507-GGUF_Qwen3-4B-Instruct-2507-Q4_K_M.gguf' _ "$H/.dictation/models/llama"
reset_calls
run_install LLAMA_MODEL=unsloth/Qwen3-4B-Instruct-2507-GGUF:Q4_K_M
check "flat cache file: not downloaded again" sh -c '! grep -q "^llama-server" "$1"' _ "$stubs/calls.log"
rm -f "$stubs/flat_cache"

# --- A half-finished download leaves a dangling symlink: download again -----------------
rm -f "$H/.dictation/models/llama/"models--unsloth--gemma-4-E2B-it-GGUF/blobs/*
reset_calls
run_install LLAMA_MODEL=unsloth/gemma-4-E2B-it-GGUF:Q4_K_M
check "dangling symlink: downloads again" grep -q "llama-server -hf unsloth/gemma-4-E2B-it-GGUF:Q4_K_M --host" <(calls)

# --- Failures ---------------------------------------------------------------------
rm -rf "$H/.dictation/models/llama/"*E2B*
touch "$stubs/download_fails"
run_install LLAMA_MODEL=unsloth/gemma-4-E2B-it-GGUF:Q4_K_M
check "failed download stops the install" test "$code" != 0
check "failed download shows llama's error" grep -q "download failed" <<<"$out"
rm -f "$stubs/download_fails"

touch "$stubs/servers_down"
run_install
check "server not answering: exits non-zero" test "$code" != 0
check "server not answering: says so" grep -q "not ready yet" <<<"$out"
rm -f "$stubs/servers_down"

# --- Parakeet in Whisper's place ------------------------------------------------------
reset_calls; touch "$stubs/parakeet_loaded"
run_install
check "Parakeet loaded: Whisper agent left off" sh -c '! grep -q "bootstrap .*whisper-server" "$1"' _ "$stubs/calls.log"
rm -f "$stubs/parakeet_loaded"

# --- Uninstall ------------------------------------------------------------------------
reset_calls
run_uninstall
check "uninstall succeeds" test "$code" = 0
check "uninstall stops all three servers" test "$(grep -c "launchctl bootout" "$stubs/calls.log")" = 3
check "uninstall removes the plists" sh -c '! ls "$1"/com.dictation.* 2>/dev/null' _ "$H/Library/LaunchAgents"
check "uninstall removes dictate.sh" test ! -e "$H/.dictation/dictate.sh"
check "uninstall removes dictation.lua" test ! -e "$H/.hammerspoon/dictation.lua"
check "uninstall removes dictation_ui.lua" test ! -e "$H/.hammerspoon/dictation_ui.lua"
check "uninstall removes the require line" sh -c '! grep -qF "require(\"dictation\")" "$1"' _ "$H/.hammerspoon/init.lua"
check "uninstall keeps the rest of init.lua" grep -q 'hs.alert("hi")' "$H/.hammerspoon/init.lua"
check "uninstall keeps the models" test -s "$H/.dictation/models/ggml-large-v3-turbo.bin"
check "uninstall keeps your config" test -f "$H/.config/dictation/config.json"
run_uninstall
check "uninstall is safe to re-run" test "$code" = 0
run_uninstall --remove-models
check "--remove-models deletes the models" test ! -e "$H/.dictation/models"
check "--remove-models keeps your config" test -f "$H/.config/dictation/config.json"
run_uninstall --purge
check "--purge deletes your config" test ! -e "$H/.config/dictation"
run_uninstall --bogus
check "unknown option is refused" test "$code" = 2

# --- Lint ---------------------------------------------------------------------------
if command -v shellcheck >/dev/null; then
  check "shellcheck install.sh" shellcheck "$root/install.sh"
  check "shellcheck uninstall.sh" shellcheck "$root/uninstall.sh"
  check "shellcheck dictate.sh" shellcheck "$root/dictate.sh"
else
  echo "skip shellcheck (not installed)"
fi

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
