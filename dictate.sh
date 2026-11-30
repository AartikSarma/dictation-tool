#!/bin/bash
# dictate.sh: turn one recorded clip into text and print it on stdout.
#
#   1. Send the WAV to the local transcription server (127.0.0.1 only).
#   2. Clean up the transcript with the backend set by "cleanup" in config:
#        "llama"      a small local model in llama.cpp's llama-server
#                     (127.0.0.1 only); nothing leaves the machine
#        "apple"      Apple's on-device model through the apple-cleanup
#                     helper; nothing leaves the machine
#        "anthropic"  Claude through api.anthropic.com (the only option
#                     that leaves the machine)
#        "none"       no cleanup
#   3. If step 2 fails for any reason, print the raw transcript instead.
#
# Usage: dictate.sh /path/to/clip.wav [/path/to/context.txt]
# The optional second file holds the text just before the cursor, read by
# Hammerspoon when recording started. It helps Whisper and the local cleanup
# models with names, casing and unfinished sentences, and is never sent to
# Claude.
# Exit 0 with text (or nothing, if no speech) on stdout; exit 2 if
# transcription failed. Timings and errors go to stderr, which Hammerspoon
# prints in its console. Transcripts are never written to disk or logs.
#
# Written for the bash 3.2 that ships with macOS. Needs curl and jq (macOS 15
# includes both) and /usr/bin/security for the Keychain.

set -u
PATH="/usr/bin:/bin:/usr/sbin:/opt/homebrew/bin:/usr/local/bin:$PATH"

CONFIG="${DICTATION_CONFIG:-$HOME/.config/dictation/config.json}"
API_URL="${DICTATION_API_URL:-https://api.anthropic.com/v1/messages}" # override only for tests

NL=$'\n'
log() { printf 'dictate: %s\n' "$*" >&2; }
wav="${1:?usage: dictate.sh clip.wav [context.txt]}"
context_file="${2:-}"

# Read every setting in one jq call; @sh quotes each value for eval.
# "cleanup" was true/false in the first version: true means "anthropic".
# With no "cleanup" key, the default is the local llama-server.
settings=$(jq -r '
  @sh "TRANSCRIBE_URL=\(.transcribe_url // "http://127.0.0.1:8178/inference")",
  @sh "LANGUAGE=\(.language // "en")",
  @sh "VOCAB=\(.vocabulary // "")",
  @sh "VOCAB_FILE=\(.vocabulary_path // "~/.config/dictation/vocabulary.txt")",
  @sh "WHISPER_PROMPT_CHARS=\(.whisper_prompt_chars // 500)",
  @sh "CURSOR_CONTEXT=\(if .cursor_context == false then "off" else "on" end)",
  @sh "CLEANUP=\(.cleanup | if . == false then "none" elif . == true then "anthropic" elif . == null then "llama" else . end)",
  @sh "MODEL=\(.claude_model // "claude-haiku-5-5")",
  @sh "EFFORT=\(.effort // "low")",
  @sh "TIMEOUT=\(.api_timeout_seconds // 5)",
  @sh "KEYCHAIN_SERVICE=\(.keychain_service // "anthropic-dictation")",
  @sh "PROMPT_FILE=\(.prompt_path // "~/.config/dictation/prompt.md")",
  @sh "APPLE_HELPER=\(.apple_helper_path // "~/.dictation/apple-cleanup")",
  @sh "APPLE_GUARDRAILS=\(.apple_guardrails // "permissive")",
  @sh "LLAMA_URL=\(.llama_url // "http://127.0.0.1:8179/v1/chat/completions")"
' "$CONFIG") || { log "cannot read $CONFIG"; exit 2; }
eval "$settings"
PROMPT_FILE="${PROMPT_FILE/#\~/$HOME}"
VOCAB_FILE="${VOCAB_FILE/#\~/$HOME}"
APPLE_HELPER="${APPLE_HELPER/#\~/$HOME}"

# --- Text before the cursor --------------------------------------------------
# Hammerspoon sends at most 1,000 characters; this caps it again in bytes,
# as a guard. Only the local backends get it: with "anthropic" it would
# leave the Mac, so it's dropped there.
context=""
if [ -n "$context_file" ] && [ -r "$context_file" ] && [ "$CURSOR_CONTEXT" = on ] &&
   [ "$CLEANUP" != anthropic ]; then
  context=$(cat "$context_file")
  [ ${#context} -le 4000 ] || { context=${context: -4000}; context=${context#*[[:space:]]}; }
fi

# --- Vocabulary --------------------------------------------------------------
# vocabulary.txt holds one term per line; blank lines and lines starting with
# # are skipped. "heard -> written" marks a known mishearing (cliff -> CLIF).
# Whisper gets the terms, in file order, up to WHISPER_PROMPT_CHARS (500 by
# default, cut between terms): whisper.cpp keeps only the last 224 tokens of
# a prompt, and acronyms cost about a token per 2 to 3 characters, so the
# top of the file matters most. The cleanup model gets every term and mishearing.
# An older "vocabulary" string in config.json still counts, after the file.
# trim sets REPLY to its argument without leading or trailing whitespace
# (no subshell, so a long list adds next to no time).
trim() { REPLY=${1#"${1%%[![:space:]]*}"}; REPLY=${REPLY%"${REPLY##*[![:space:]]}"}; }
terms="" fixes=""
add_term() {
  [ -n "$1" ] || return 0
  case "$NL$terms" in *"$NL$1$NL"*) return 0 ;; esac
  terms="$terms$1$NL"
}
read_vocab_line() {
  local line heard written
  trim "${1%$'\r'}"; line=$REPLY
  case $line in
    '' | '#'*) ;;
    *'->'*)
      trim "${line%%->*}"; heard=$REPLY
      trim "${line#*->}"; written=$REPLY
      if [ -n "$heard" ] && [ -n "$written" ]; then
        fixes="$fixes$written is often misheard as \"$heard\"; write $written when context fits.$NL"
        add_term "$written"
      fi ;;
    *) add_term "$line" ;;
  esac
}
if [ -r "$VOCAB_FILE" ]; then
  while IFS= read -r l || [ -n "$l" ]; do read_vocab_line "$l"; done < "$VOCAB_FILE"
fi
while IFS= read -r l; do read_vocab_line "$l"; done <<< "$(printf '%s' "$VOCAB" | tr ',' '\n')"

whisper_prompt="" hint_terms="" whisper_full=0
while IFS= read -r t; do
  [ -n "$t" ] || continue
  hint_terms="${hint_terms:+$hint_terms, }$t"
  [ "$whisper_full" = 0 ] || continue
  next="${whisper_prompt:+$whisper_prompt, }$t"
  if [ ${#next} -le "$WHISPER_PROMPT_CHARS" ]; then whisper_prompt=$next; else whisper_full=1; fi
done <<< "$terms"
hints="$hint_terms"
# Whatever room the vocabulary leaves goes to the last ~200 characters before
# the cursor, starting at a word, so Whisper hears the dictation as a
# continuation. The vocabulary always comes first.
if [ -n "$context" ]; then
  room=$(( WHISPER_PROMPT_CHARS - ${#whisper_prompt} - 1 ))
  [ "$room" -le 200 ] || room=200
  if [ "$room" -ge 20 ]; then
    tail_text=${context//$NL/ }
    if [ ${#tail_text} -gt "$room" ]; then
      tail_text=${tail_text: -$room}
      case $tail_text in *' '*) tail_text=${tail_text#* } ;; esac
    fi
    trim "$tail_text"
    [ -z "$REPLY" ] || whisper_prompt="${whisper_prompt:+$whisper_prompt }$REPLY"
  fi
fi
[ -n "$fixes" ] && hints="${hints:+$hints$NL}${fixes%"$NL"}"

# --- 1. Transcribe locally -------------------------------------------------
# Check the clip first, so a bad recording isn't reported as a server problem.
if [ ! -r "$wav" ]; then
  log "audio file missing or unreadable: $wav"; exit 2
elif [ ! -s "$wav" ]; then
  log "audio file is empty: $wav"; exit 2
fi
rc=0
resp=$(curl -sS --max-time 60 -w '\n%{time_total}' \
  -F "file=@$wav" \
  --form-string response_format=json \
  --form-string temperature=0 \
  --form-string "language=$LANGUAGE" \
  --form-string "prompt=$whisper_prompt" \
  "$TRANSCRIBE_URL") || rc=$?
case $rc in
  0) ;;
  7) log "transcription server not reachable at $TRANSCRIBE_URL"; exit 2 ;;
  26) log "curl could not read the audio file: $wav"; exit 2 ;;
  28) log "transcription timed out after 60s at $TRANSCRIBE_URL"; exit 2 ;;
  *) log "transcription request failed (curl error $rc) at $TRANSCRIBE_URL"; exit 2 ;;
esac
t_transcribe=${resp##*"$NL"}
resp=${resp%"$NL"*}

# Keep the text, drop markers like [BLANK_AUDIO], collapse whitespace.
raw=$(printf '%s' "$resp" | jq -r '.text // empty' 2>/dev/null |
  tr '\n' ' ' | sed -E 's/\[[A-Z_ ]+\]//g; s/[[:space:]]+/ /g; s/^ //; s/ $//')

if [ -z "$raw" ]; then
  log "no speech found (transcribe ${t_transcribe}s)"
  exit 0
fi

fallback() { # print the raw transcript and say why
  log "$1; pasting raw transcript (transcribe ${t_transcribe}s)"
  printf '%s' "$raw"
  exit 0
}

case "$CLEANUP" in
  none) fallback "cleanup is off" ;;
  llama | apple | anthropic) ;;
  *) fallback "unknown cleanup '$CLEANUP' in config (use llama, apple, anthropic or none)" ;;
esac
[ -r "$PROMPT_FILE" ] || fallback "cannot read $PROMPT_FILE"

# Every backend gets prompt.md as instructions and this as the message.
message="<transcript>$raw</transcript>"
[ -n "$context" ] && message="<preceding_text>$context</preceding_text>$NL$message"
[ -n "$hints" ] && message="<spelling_hints>$hints</spelling_hints>$NL$message"

# --- 2a. Clean up with Claude ----------------------------------------------
clean_with_claude() { # sets clean and t_cleanup, or falls back
  local key body resp status_line http_code msg stop_reason
  key=$(security find-generic-password -s "$KEYCHAIN_SERVICE" -a "${USER:-$(id -un)}" -w 2>/dev/null)
  [ -n "$key" ] || fallback "no API key in Keychain item '$KEYCHAIN_SERVICE'"

  # Thinking adds latency and this task doesn't need it. Haiku 5.5 turns it
  # off with "disabled"; Sonnet 5.5 rejects "disabled" and uses
  # "between_tools"; Opus 5.5 and Fable can't turn it off, so they rely on
  # low effort alone.
  body=$(jq -n \
    --arg model "$MODEL" --arg effort "$EFFORT" --arg content "$message" \
    --rawfile system "$PROMPT_FILE" '
    {
      model: $model,
      max_tokens: 4096,
      system: $system,
      output_config: {effort: $effort},
      messages: [{role: "user", content: $content}]
    }
    + (if ($model | startswith("claude-haiku-5")) then {thinking: {type: "disabled"}}
       elif ($model | startswith("claude-sonnet-5-5")) then {thinking: {type: "between_tools"}}
       else {} end)') || fallback "could not build request"

  # The key goes in through a file descriptor and the body through stdin, so
  # neither shows up in `ps`. No retries: a slow call falls back to raw text.
  resp=$(printf '%s' "$body" | curl -sS --max-time "$TIMEOUT" \
    -w '\n%{http_code} %{time_total}' \
    -H @<(printf 'x-api-key: %s\n' "$key") \
    -H 'anthropic-version: 2026-10-21' \
    -H 'content-type: application/json' \
    --data-binary @- \
    "$API_URL") || fallback "Claude call failed or timed out after ${TIMEOUT}s"

  status_line=${resp##*"$NL"}
  resp=${resp%"$NL"*}
  http_code=${status_line%% *}
  t_cleanup="${status_line##* }s"

  if [ "$http_code" != 200 ]; then
    msg=$(printf '%s' "$resp" | jq -r '.error.message // empty' 2>/dev/null)
    fallback "Claude returned HTTP $http_code ${msg}"
  fi

  stop_reason=$(printf '%s' "$resp" | jq -r '.stop_reason // empty')
  [ "$stop_reason" = end_turn ] || fallback "Claude stopped with '$stop_reason'"

  clean=$(printf '%s' "$resp" | jq -r '[.content[] | select(.type == "text") | .text] | join("")')
}

# --- 2b. Clean up with the local llama-server -------------------------------
clean_with_llama() { # sets clean and t_cleanup, or falls back
  local body resp rc status_line http_code msg finish
  # Temperature 0: the same transcript gives the same cleanup.
  # enable_thinking=false matters only if you swap in a model that "thinks".
  body=$(jq -n --arg content "$message" --rawfile system "$PROMPT_FILE" '
    {
      messages: [{role: "system", content: $system}, {role: "user", content: $content}],
      temperature: 0,
      max_tokens: 2048,
      cache_prompt: true,
      chat_template_kwargs: {enable_thinking: false}
    }') || fallback "could not build request"

  resp=$(printf '%s' "$body" | curl -sS --max-time "$TIMEOUT" \
    -w '\n%{http_code} %{time_total}' \
    -H 'content-type: application/json' \
    --data-binary @- \
    "$LLAMA_URL" 2>/dev/null)
  rc=$?
  case $rc in
    0) ;;
    28) fallback "local model timed out after ${TIMEOUT}s" ;;
    7) fallback "local model server not running at $LLAMA_URL" ;;
    *) fallback "local model call failed (curl error $rc)" ;;
  esac

  status_line=${resp##*"$NL"}
  resp=${resp%"$NL"*}
  http_code=${status_line%% *}
  t_cleanup="${status_line##* }s"

  if [ "$http_code" != 200 ]; then # 503 while the model is still loading
    msg=$(printf '%s' "$resp" | jq -r '.error.message // empty' 2>/dev/null)
    fallback "local model returned HTTP $http_code ${msg}"
  fi

  finish=$(printf '%s' "$resp" | jq -r '.choices[0].finish_reason // empty' 2>/dev/null)
  [ "$finish" = stop ] || fallback "local model stopped with '$finish'"

  # Drop any <think> block a reasoning model might add.
  clean=$(printf '%s' "$resp" |
    jq -r '.choices[0].message.content // "" | gsub("<think>.*?</think>"; ""; "m")')
}

# --- 2c. Clean up with Apple's on-device model -----------------------------
with_timeout() { # seconds command...: run it with stdin from fd 3, kill it after that long
  local secs=$1 pid watcher rc
  shift
  "$@" <&3 3<&- & # explicit stdin: background jobs otherwise get /dev/null
  pid=$!
  (sleep "$secs" && kill "$pid") >/dev/null 2>&1 &
  watcher=$!
  wait "$pid"
  rc=$?
  kill "$watcher" 2>/dev/null
  wait "$watcher" 2>/dev/null
  return "$rc"
}

clean_with_apple() { # sets clean and t_cleanup, or falls back
  local strict="" rc
  [ -x "$APPLE_HELPER" ] || fallback "no apple-cleanup helper at $APPLE_HELPER (see README to build it)"
  [ "$APPLE_GUARDRAILS" = default ] && strict=--strict-guardrails

  # The message goes in on stdin, so the transcript never appears in `ps`.
  # The helper prints its own timing line on stderr.
  clean=$(printf '%s' "$message" |
    with_timeout "$TIMEOUT" "$APPLE_HELPER" --instructions "$PROMPT_FILE" ${strict:+"$strict"} 3<&0)
  rc=$?
  case $rc in
    0) ;;
    3) fallback "Apple's model is unavailable" ;;
    4) fallback "Apple's model failed or declined" ;;
    143) fallback "Apple's model timed out after ${TIMEOUT}s" ;;
    *) fallback "apple-cleanup exited with status $rc" ;;
  esac
  t_cleanup="done"
}

# Small local models follow instructions less reliably than Claude: they may
# echo the tags, answer the dictation, or refuse in plain text instead of
# cleaning it up. A cleanup keeps most of the speaker's words and much of
# their length, so fall back when the output is far shorter than the
# transcript or uses mostly words the speaker never said.
check_local_output() {
  clean=$(jq -rn --arg c "$clean" \
    '$c | gsub("</?(transcript|spelling_hints|preceding_text)>"; "") | sub("^\\s+"; "") | sub("\\s+$"; "")')
  if [ "${#raw}" -ge 40 ] && [ $(( ${#clean} * 3 )) -lt "${#raw}" ]; then
    fallback "$backend cleanup was much shorter than the transcript"
  fi
  if jq -en --arg raw "$raw" --arg clean "$clean" '
      def words: ascii_downcase | [scan("[a-z0-9]+")];
      ($raw | words | map({(.): true}) | add // {}) as $said
      | ($clean | words) as $out
      | ($out | length) >= 4 and ([$out[] | select($said[.])] | length) < ($out | length) / 2
    ' >/dev/null; then
    fallback "$backend cleanup used mostly words that weren't dictated"
  fi
}

# --- 2. Clean up, then check the result --------------------------------------
case "$CLEANUP" in
  llama)
    backend="local model"
    clean_with_llama
    check_local_output ;;
  apple)
    backend="Apple on-device"
    clean_with_apple
    check_local_output ;;
  anthropic)
    backend=$MODEL
    clean_with_claude ;;
esac

[ -n "$clean" ] || fallback "cleanup returned no text"

# A cleanup should be about as long as the transcript. Much longer output
# means the model answered or expanded the text instead of cleaning it.
if [ "${#clean}" -gt $(( ${#raw} * 2 + 80 )) ]; then
  fallback "cleanup was much longer than the transcript"
fi

log "transcribe ${t_transcribe}s, cleanup ${t_cleanup} ($backend)"
printf '%s' "$clean"
