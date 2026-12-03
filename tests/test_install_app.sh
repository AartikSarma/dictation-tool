#!/bin/bash
# Tests install-app.sh against stand-ins for uname, sw_vers, xcode-select,
# swift, brew, cmake, the build, launchctl, pgrep, ditto and open, with a
# throwaway home and Applications folder.
# Runs on Linux or macOS: bash tests/test_install_app.sh
# The checks pass "$1" to sh -c on purpose, so single quotes are right here.
# shellcheck disable=SC2016
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
stubs="$work/stubs"
H="$work/home"
A="$work/Applications"
built="$work/build/Dictation.app"
tools="$work/tools"
mkdir -p "$stubs" "$tools" "$H" "$A"
# Only these real programs are on the PATH, so a cmake on this machine
# doesn't hide the install step.
for t in bash cat chmod cp dirname grep id ln mkdir mktemp rm; do ln -s "$(PATH=/usr/bin:/bin command -v "$t")" "$tools/$t"; done
pass=0 fail=0

check() { # description, test command...
  local desc=$1; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $desc"
  else fail=$((fail + 1)); echo "FAIL $desc"; fi
}

# Every stub appends its name and arguments to calls.log.
stub() { # name, body
  printf '#!/bin/bash\necho "%s $*" >> "$STUB_DIR/calls.log"\n%s\n' "$1" "$2" > "$stubs/$1"
  chmod +x "$stubs/$1"
}
stub uname '[ "$1" = -m ] && echo "${FAKE_ARCH:-arm64}" || echo Darwin'
stub sysctl 'echo 0'
stub sw_vers 'echo "${FAKE_MACOS:-15.1}"'
stub xcode-select '[ "$1" = -p ] && { [ -e "$STUB_DIR/no_clt" ] && exit 2; echo /Library/Developer/CommandLineTools; }; exit 0'
stub swift 'exit 0'
stub brew '[ "$1" = install ] && ln -sf "$STUB_DIR/swift" "$STUB_DIR/cmake"; exit 0'
stub launchctl 'exit 1'
stub pgrep '[ -e "$STUB_DIR/app_running" ]'
stub ditto 'cp -R "$1" "$2"'
stub open 'exit 0'
stub build 'mkdir -p "$BUILT_APP/Contents"; echo new > "$BUILT_APP/Contents/version"'

lacks() { ! grep -q "$1" <<<"$out"; }
calls() { cat "$stubs/calls.log" 2>/dev/null; }
reset() { : > "$stubs/calls.log"; rm -rf "$built"; }
run() { # extra env assignments... -> sets code, out
  out=$(env HOME="$H" STUB_DIR="$stubs" PATH="$stubs:$tools" APPS_DIR="$A" \
    BUILD_APP="$stubs/build" BUILT_APP="$built" "$@" bash "$root/install-app.sh" </dev/null 2>&1)
  code=$?
}

# --- Stops early on the wrong Mac -------------------------------------------------
reset; run FAKE_ARCH=x86_64
check "Intel Mac: stops" test "$code" != 0
check "Intel Mac: says why" grep -q "Apple silicon" <<<"$out"
check "Intel Mac: builds nothing" sh -c '! grep -q "^build" "$1"' _ "$stubs/calls.log"

reset; run FAKE_MACOS=13.6
check "macOS 13: stops" test "$code" != 0
check "macOS 13: says why" grep -q "macOS 14 or later" <<<"$out"

touch "$stubs/no_clt"; reset; run
check "no command line tools: stops" test "$code" != 0
check "no command line tools: says what to install" grep -q "xcode-select\|Xcode command line tools" <<<"$out"
check "no command line tools: builds nothing" sh -c '! grep -q "^build" "$1"' _ "$stubs/calls.log"
rm "$stubs/no_clt"

mv "$stubs/brew" "$stubs/brew.off"; reset; run
check "no Homebrew: stops" test "$code" != 0
check "no Homebrew: says where to get it" grep -q "brew.sh" <<<"$out"
check "no Homebrew: installs nothing" test ! -e "$A/Dictation.app"
mv "$stubs/brew.off" "$stubs/brew"

# --- First install ------------------------------------------------------------------
reset; run
check "first install succeeds" test "$code" = 0
[ "$code" = 0 ] || echo "$out"
check "installs cmake when missing" grep -q "brew install cmake" <(calls)
check "builds the app" grep -q "^build" <(calls)
check "app is in Applications" test -e "$A/Dictation.app/Contents/version"
check "opens the app" grep -q "^open $A/Dictation.app" <(calls)
check "no Hammerspoon warning without it" lacks "Hammerspoon version"

# --- Update ----------------------------------------------------------------------------
echo old > "$A/Dictation.app/Contents/version"
reset; run
check "update succeeds" test "$code" = 0
[ "$code" = 0 ] || echo "$out"
check "cmake not reinstalled" sh -c '! grep -q "brew install" "$1"' _ "$stubs/calls.log"
check "replaces the installed app" grep -qx new "$A/Dictation.app/Contents/version"

echo old > "$A/Dictation.app/Contents/version"
touch "$stubs/app_running"; reset; run
check "running app, no terminal: stops" test "$code" != 0
check "running app: says to quit it" grep -q "Quit it from its menu bar icon" <<<"$out"
check "running app: left in place" grep -qx old "$A/Dictation.app/Contents/version"
rm "$stubs/app_running"

# --- The older Hammerspoon version -------------------------------------------------------
old_setup() { # puts the Hammerspoon version's files in the throwaway home
  mkdir -p "$H/.hammerspoon" "$H/.dictation/models" "$H/.config/dictation" "$H/Library/LaunchAgents"
  printf 'hs.alert("hi")\ndictation = require("dictation").start()\n' > "$H/.hammerspoon/init.lua"
  touch "$H/.hammerspoon/dictation.lua" "$H/.hammerspoon/dictation_ui.lua" "$H/.dictation/dictate.sh" \
    "$H/.dictation/models/ggml-large-v3-turbo.bin" "$H/.config/dictation/config.json" \
    "$H/Library/LaunchAgents/com.dictation.whisper-server.plist" \
    "$H/Library/LaunchAgents/com.dictation.llama-server.plist"
}

old_setup
cp "$H/.hammerspoon/init.lua" "$work/init.before"
reset; run
check "with Hammerspoon, no terminal: still installs" test "$code" = 0
check "with Hammerspoon: warns" grep -q "Hammerspoon version is set up" <<<"$out"
check "with Hammerspoon, no terminal: says how to remove it" grep -q "again in Terminal to remove it" <<<"$out"
check "with Hammerspoon, no terminal: init.lua untouched" cmp -s "$H/.hammerspoon/init.lua" "$work/init.before"
check "with Hammerspoon, no terminal: servers left running" sh -c '! grep -q "^launchctl bootout" "$1"' _ "$stubs/calls.log"
check "never mentions uninstall.sh" lacks "uninstall.sh"

reset; run REMOVE_HAMMERSPOON=1
check "removing Hammerspoon version: succeeds" test "$code" = 0
[ "$code" = 0 ] || echo "$out"
check "removing: stops the servers" grep -q "^launchctl bootout gui/.*/com.dictation.llama-server" <(calls)
check "removing: deletes the launchd agents" test ! -e "$H/Library/LaunchAgents/com.dictation.whisper-server.plist"
check "removing: deletes the Lua and shell files" sh -c '[ ! -e "$1/.hammerspoon/dictation.lua" ] && [ ! -e "$1/.dictation/dictate.sh" ]' _ "$H"
check "removing: drops only the dictation line from init.lua" grep -qx 'hs.alert("hi")' "$H/.hammerspoon/init.lua"
check "removing: no dictation line left" sh -c '! grep -q "require(\"dictation\")" "$1"' _ "$H/.hammerspoon/init.lua"
check "removing: keeps the models" test -e "$H/.dictation/models/ggml-large-v3-turbo.bin"
check "removing: keeps the settings" test -e "$H/.config/dictation/config.json"
check "removing: still opens the app" grep -q "^open $A/Dictation.app" <(calls)

reset; run
check "after removal: no Hammerspoon warning" lacks "Hammerspoon version"

if command -v shellcheck >/dev/null; then
  check "shellcheck install-app.sh" shellcheck "$root/install-app.sh"
else
  echo "skip shellcheck (not installed)"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
