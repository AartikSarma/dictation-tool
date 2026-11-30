#!/bin/bash
# Tests dictate.sh against mock servers (no network, no real API key).
# Run from anywhere: bash tests/test_dictate.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
work=$(mktemp -d)
port=18178
pass=0 fail=0

python3 "$here/mock_servers.py" "$port" "$work" & server=$!
trap 'kill $server 2>/dev/null; rm -rf "$work"' EXIT

# A fake `security` that returns a test key, so the Keychain path is exercised.
mkdir "$work/bin"
cat > "$work/bin/security" <<'EOF'
#!/bin/bash
[ -f "$FAKE_KEYCHAIN_EMPTY" ] && exit 44
echo "sk-ant-test-key"
EOF
chmod +x "$work/bin/security"
export PATH="$work/bin:$PATH" FAKE_KEYCHAIN_EMPTY="$work/no-key"

head -c 32000 /dev/urandom > "$work/clip.wav"
cp "$root/prompt.md" "$work/prompt.md"

# A fake apple-cleanup helper (see mock_apple_cleanup.sh).
cp "$here/mock_apple_cleanup.sh" "$work/bin/apple-cleanup"
chmod +x "$work/bin/apple-cleanup"
export APPLE_WORK="$work"

write_config() { # model cleanup timeout [apple_guardrails]
  jq -n --arg url "http://127.0.0.1:$port/inference" --arg model "$1" \
    --argjson cleanup "$2" --argjson timeout "$3" --arg prompt "$work/prompt.md" \
    --arg helper "$work/bin/apple-cleanup" --arg guardrails "${4:-permissive}" \
    --argjson port "$port" \
    --arg vocab "${VOCAB_PATH:-$work/no-vocab.txt}" --argjson wchars "${WCHARS:-500}" '
    {transcribe_url: $url, language: "en", vocabulary: "ARDS, PEEP",
     vocabulary_path: $vocab, whisper_prompt_chars: $wchars,
     cleanup: $cleanup, claude_model: $model, effort: "low",
     api_timeout_seconds: $timeout, keychain_service: "anthropic-dictation",
     prompt_path: $prompt, apple_helper_path: $helper,
     apple_guardrails: $guardrails,
     llama_url: "http://127.0.0.1:\($port)/v1/chat/completions"}' > "$work/config.json"
}

run() { # scenario [local-model scenario] -> sets out, err, code
  echo "$1" > "$work/scenario"
  echo "${2:-ok}" > "$work/local_scenario"
  rm -f "$work/last_messages.json" "$work/last_chat.json" "$work/apple_args" "$work/apple_stdin"
  out=$(DICTATION_CONFIG="$work/config.json" \
        DICTATION_API_URL="http://127.0.0.1:$port/v1/messages" \
        bash "$root/dictate.sh" "$work/clip.wav" ${CTX:+"$CTX"} 2>"$work/err")
  code=$?
  err=$(cat "$work/err")
}

check() { # description, test command...
  local desc=$1; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $desc"
  else fail=$((fail + 1)); echo "FAIL $desc"; echo "     out=[$out] code=$code err=[$err]"; fi
}
req() { jq -r "$1" "$work/last_messages.json"; }
NL=$'\n'
RAW="Um, so the patient, uh, has ARDS and the the PEEP is ten."
CLEAN="The patient has ARDS, and the PEEP is 10."

for _ in 1 2 3 4 5 6 7 8 9 10; do
  curl -s "http://127.0.0.1:$port/" >/dev/null 2>&1 && break; sleep 0.2
done

write_config claude-haiku-5-5 true 2

run ok
check "success pastes Claude's cleanup" test "$out" = "$CLEAN" -a "$code" = 0
check "timings logged to stderr" grep -q 'transcribe .*s, cleanup .*s (claude-haiku-5-5)' "$work/err"
check "audio sent as multipart file field" test "$(jq -r .file "$work/last_inference.json")" = 32000
check "vocabulary sent as whisper prompt" test "$(jq -r .prompt "$work/last_inference.json")" = "ARDS, PEEP"
check "response_format=json requested" test "$(jq -r .response_format "$work/last_inference.json")" = json
check "x-api-key header from Keychain" test "$(req '.headers["x-api-key"]')" = sk-ant-test-key
check "anthropic-version 2026-10-21" test "$(req '.headers["anthropic-version"]')" = 2026-10-21
check "content-type json" test "$(req '.headers["content-type"]')" = application/json
check "model id" test "$(req .body.model)" = claude-haiku-5-5
check "Haiku: thinking disabled" test "$(req .body.thinking.type)" = disabled
check "effort low in output_config" test "$(req .body.output_config.effort)" = low
check "no sampling params (400 on 2026-10-21)" test "$(req '.body | has("temperature") or has("top_p") or has("top_k")')" = false
check "no assistant prefill" test "$(req '.body.messages[-1].role')" = user
check "system prompt is prompt.md" test "$(req .body.system)" = "$(cat "$root/prompt.md")"
check "transcript cleaned of markers and wrapped in tags" \
  test "$(req '.body.messages[0].content')" = "<spelling_hints>ARDS, PEEP</spelling_hints>
<transcript>$RAW</transcript>"
check "max_tokens set" test "$(req .body.max_tokens)" = 4096

run http500
check "HTTP 500 falls back to raw" test "$out" = "$RAW" -a "$code" = 0
check "HTTP 500 reason logged" grep -q 'HTTP 500 boom' "$work/err"

run refusal
check "refusal falls back to raw" test "$out" = "$RAW"

run rambling
check "runaway output falls back to raw" test "$out" = "$RAW"

run timeout
check "timeout falls back to raw" test "$out" = "$RAW" -a "$code" = 0
check "timeout logged" grep -q 'timed out' "$work/err"

touch "$work/no-key"; run ok; rm "$work/no-key"
check "missing Keychain item falls back to raw" test "$out" = "$RAW"
check "missing key: no API call made" test ! -f "$work/last_messages.json"

run silence
check "no speech pastes nothing" test -z "$out" -a "$code" = 0
run blank
check "[BLANK_AUDIO] only pastes nothing" test -z "$out" -a "$code" = 0

write_config claude-haiku-5-5 false 2
run ok
check "cleanup off pastes raw, no API call" test "$out" = "$RAW" -a ! -f "$work/last_messages.json"

write_config claude-sonnet-5-5 true 2
run ok
check "Sonnet 5.5: thinking between_tools" test "$(req .body.thinking.type)" = between_tools
check "Sonnet 5.5: thinking has no other fields" test "$(req '.body.thinking | keys | length')" = 1

write_config claude-opus-5-5 true 2
run ok
check "Opus 5.5: thinking omitted" test "$(req '.body | has("thinking")')" = false

write_config claude-haiku-5-5 '"none"' 2
run ok
check 'cleanup "none" pastes raw, no API call' test "$out" = "$RAW" -a ! -f "$work/last_messages.json"

write_config claude-haiku-5-5 '"anthropic"' 2
run ok
check 'cleanup "anthropic" calls Claude' test "$out" = "$CLEAN" -a -f "$work/last_messages.json"

write_config claude-haiku-5-5 '"bogus"' 2
run ok
check "unknown cleanup value falls back to raw" test "$out" = "$RAW" -a ! -f "$work/apple_args"
check "unknown cleanup value logged" grep -q "unknown cleanup 'bogus'" "$work/err"

# --- cleanup "apple" ---------------------------------------------------------
write_config claude-haiku-5-5 '"apple"' 2

run ok ok
check "apple: pastes the helper's cleanup" test "$out" = "$CLEAN" -a "$code" = 0
check "apple: no API call" test ! -f "$work/last_messages.json"
check "apple: prompt.md passed as instructions, default guardrails off" \
  test "$(cat "$work/apple_args")" = "--instructions${NL}$work/prompt.md"
check "apple: same message Claude gets, on stdin" \
  test "$(cat "$work/apple_stdin")" = "<spelling_hints>ARDS, PEEP</spelling_hints>${NL}<transcript>$RAW</transcript>"
check "apple: timing logged" grep -q 'transcribe .*s, cleanup done (Apple on-device)' "$work/err"
check "apple: helper's own timing passed through" grep -q 'apple-cleanup: 0.42s' "$work/err"

touch "$work/no-key"; run ok ok; rm "$work/no-key"
check "apple: needs no Keychain item" test "$out" = "$CLEAN"

run ok tags
check "apple: echoed tags stripped" test "$out" = "$CLEAN"

run ok unavailable
check "apple: model unavailable falls back to raw" test "$out" = "$RAW" -a "$code" = 0
check "apple: unavailable reason logged" grep -q "appleIntelligenceNotEnabled" "$work/err"
check "apple: unavailable fallback logged" grep -q "Apple's model is unavailable" "$work/err"

run ok guardrail
check "apple: guardrail error falls back to raw" test "$out" = "$RAW"
check "apple: guardrail fallback logged" grep -q "failed or declined" "$work/err"

run ok crash
check "apple: unexpected exit falls back to raw" test "$out" = "$RAW"
check "apple: exit status logged" grep -q "exited with status 1" "$work/err"

write_config claude-haiku-5-5 '"apple"' 1
start=$(date +%s)
run ok hang
elapsed=$(( $(date +%s) - start ))
check "apple: timeout falls back to raw" test "$out" = "$RAW" -a "$code" = 0
check "apple: timeout logged" grep -q "timed out after 1s" "$work/err"
check "apple: timeout returns promptly (${elapsed}s)" test "$elapsed" -le 3
write_config claude-haiku-5-5 '"apple"' 2

run ok refusal
check "apple: plain-text refusal falls back to raw" test "$out" = "$RAW"
check "apple: refusal caught as undictated words" grep -q "mostly words that weren't dictated" "$work/err"

run ok answer
check "apple: answering the dictation falls back to raw" test "$out" = "$RAW"

run ok short
check "apple: much shorter output falls back to raw" test "$out" = "$RAW"
check "apple: short output logged" grep -q "much shorter" "$work/err"

run ok rambling
check "apple: runaway output falls back to raw" test "$out" = "$RAW"

run ok empty
check "apple: empty output falls back to raw" test "$out" = "$RAW"

run silence ok
check "apple: no speech pastes nothing, helper not run" test -z "$out" -a ! -f "$work/apple_args"

write_config claude-haiku-5-5 '"apple"' 2 default
run ok ok
check 'apple: apple_guardrails "default" passes --strict-guardrails' \
  grep -qx -- --strict-guardrails "$work/apple_args"

jq --arg h "$work/missing-helper" '.apple_helper_path = $h' "$work/config.json" > "$work/c2" &&
  mv "$work/c2" "$work/config.json"
run ok ok
check "apple: missing helper falls back to raw" test "$out" = "$RAW"
check "apple: missing helper logged" grep -q "no apple-cleanup helper" "$work/err"

# --- cleanup "llama" ---------------------------------------------------------
chat() { jq -r "$1" "$work/last_chat.json"; }
write_config claude-haiku-5-5 '"llama"' 2

run ok ok
check "llama: pastes the local model's cleanup" test "$out" = "$CLEAN" -a "$code" = 0
check "llama: no Anthropic call" test ! -f "$work/last_messages.json"
check "llama: prompt.md as the system message" test "$(chat '.body.messages[0].role')" = system -a \
  "$(chat '.body.messages[0].content')" = "$(cat "$root/prompt.md")"
check "llama: same user message Claude gets" \
  test "$(chat '.body.messages[1].content')" = "<spelling_hints>ARDS, PEEP</spelling_hints>${NL}<transcript>$RAW</transcript>"
check "llama: two messages, ending with the user's" test "$(chat '.body.messages | length')" = 2 -a "$(chat '.body.messages[-1].role')" = user
check "llama: temperature 0" test "$(chat .body.temperature)" = 0
check "llama: thinking off for models that think" test "$(chat .body.chat_template_kwargs.enable_thinking)" = false
check "llama: no API key sent" test "$(chat '.headers | has("x-api-key") or has("authorization")')" = false
check "llama: timing logged" grep -q 'transcribe .*s, cleanup .*s (local model)' "$work/err"

touch "$work/no-key"; run ok ok; rm "$work/no-key"
check "llama: needs no Keychain item" test "$out" = "$CLEAN"

run ok tags
check "llama: echoed tags stripped" test "$out" = "$CLEAN"
run ok think
check "llama: <think> block dropped" test "$out" = "$CLEAN"

run ok loading
check "llama: model still loading (503) falls back to raw" test "$out" = "$RAW" -a "$code" = 0
check "llama: 503 reason logged" grep -q "HTTP 503 Loading model" "$work/err"

run ok length
check "llama: hit max_tokens falls back to raw" test "$out" = "$RAW"
check "llama: finish reason logged" grep -q "stopped with 'length'" "$work/err"

write_config claude-haiku-5-5 '"llama"' 1
start=$(date +%s)
run ok hang
elapsed=$(( $(date +%s) - start ))
check "llama: timeout falls back to raw" test "$out" = "$RAW" -a "$code" = 0
check "llama: timeout logged" grep -q "local model timed out after 1s" "$work/err"
check "llama: timeout returns promptly (${elapsed}s)" test "$elapsed" -le 3
write_config claude-haiku-5-5 '"llama"' 2

run ok refusal
check "llama: plain-text refusal falls back to raw" test "$out" = "$RAW"
check "llama: refusal caught as undictated words" grep -q "mostly words that weren't dictated" "$work/err"
run ok answer
check "llama: answering the dictation falls back to raw" test "$out" = "$RAW"
run ok short
check "llama: much shorter output falls back to raw" test "$out" = "$RAW"
run ok rambling
check "llama: runaway output falls back to raw" test "$out" = "$RAW"
run ok empty
check "llama: empty output falls back to raw" test "$out" = "$RAW"

jq '.llama_url = "http://127.0.0.1:1/v1/chat/completions"' "$work/config.json" > "$work/c2" &&
  mv "$work/c2" "$work/config.json"
run ok ok
check "llama: server not running falls back to raw" test "$out" = "$RAW" -a "$code" = 0
check "llama: server not running logged" grep -q "local model server not running" "$work/err"

jq 'del(.cleanup)' "$work/config.json" > "$work/c2" && mv "$work/c2" "$work/config.json"
run ok ok
check "no cleanup key defaults to llama" grep -q "local model server not running" "$work/err"

# --- Vocabulary file -----------------------------------------------------------------
printf '%s\r\n' "# my terms" "" "  CLIF  " "cliff -> CLIF" "SOFA" "  # indented comment" "tok -> " "ARDS" > "$work/vocab.txt"
printf 'qSOFA' >> "$work/vocab.txt"   # last line without a newline
VOCAB_PATH="$work/vocab.txt" write_config claude-haiku-5-5 '"llama"' 2
run ok
check "vocab file: run succeeds" test "$code" = 0
check "vocab file: whisper gets plain terms in file order, deduped, config string merged" \
  test "$(jq -r .prompt "$work/last_inference.json")" = "CLIF, SOFA, ARDS, qSOFA, PEEP"
check "vocab file: arrow line's heard word stays out of the whisper prompt" \
  sh -c '! jq -r .prompt "$1" | grep -qi cliff' _ "$work/last_inference.json"
check "vocab file: comments and CR stay out of the whisper prompt" \
  sh -c '! jq -r .prompt "$1" | grep -q "#\|$(printf "\r")\|tok"' _ "$work/last_inference.json"
check "vocab file: hints carry the terms and the mishearing" \
  test "$(chat '.body.messages[1].content')" = "<spelling_hints>CLIF, SOFA, ARDS, qSOFA, PEEP
CLIF is often misheard as \"cliff\"; write CLIF when context fits.</spelling_hints>${NL}<transcript>$RAW</transcript>"

VOCAB_PATH="$work/vocab.txt" WCHARS=16 write_config claude-haiku-5-5 '"llama"' 2
run ok
check "whisper prompt is capped at a term boundary" \
  test "$(jq -r .prompt "$work/last_inference.json")" = "CLIF, SOFA, ARDS"
check "capped terms still reach the cleanup hints" \
  sh -c 'jq -r ".body.messages[1].content" "$1" | grep -q "^<spelling_hints>CLIF, SOFA, ARDS, qSOFA, PEEP$"' _ "$work/last_chat.json"


# --- Text before the cursor -------------------------------------------------------
printf 'Notes for Dr. Okafor:\nthe patient on ECMO' > "$work/ctx.txt"
write_config claude-haiku-5-5 '"llama"' 2
CTX="$work/ctx.txt" run ok
check "context: run succeeds" test "$code" = 0 -a "$out" = "$CLEAN"
check "context: whisper prompt is vocabulary, then the text before the cursor" \
  test "$(jq -r .prompt "$work/last_inference.json")" = "ARDS, PEEP Notes for Dr. Okafor: the patient on ECMO"
check "context: local model sees it as preceding text, before the transcript" \
  test "$(chat '.body.messages[1].content')" = "<spelling_hints>ARDS, PEEP</spelling_hints>
<preceding_text>Notes for Dr. Okafor:
the patient on ECMO</preceding_text>${NL}<transcript>$RAW</transcript>"

WCHARS=40 write_config claude-haiku-5-5 '"llama"' 2
CTX="$work/ctx.txt" run ok
check "context: whisper gets only the last whole words that fit after the vocabulary" \
  test "$(jq -r .prompt "$work/last_inference.json")" = "ARDS, PEEP Okafor: the patient on ECMO"
WCHARS=20 write_config claude-haiku-5-5 '"llama"' 2
CTX="$work/ctx.txt" run ok
check "context: no room left means the vocabulary alone" \
  test "$(jq -r .prompt "$work/last_inference.json")" = "ARDS, PEEP"

write_config claude-haiku-5-5 '"apple"' 2
CTX="$work/ctx.txt" run ok
check "context: Apple's model gets it too" grep -q "<preceding_text>Notes for Dr. Okafor:" "$work/apple_stdin"

write_config claude-haiku-5-5 true 2
CTX="$work/ctx.txt" run ok
check "context: never sent to Claude" sh -c '! grep -q "Okafor" "$1"' _ "$work/last_messages.json"
check "context: not in the whisper prompt with Claude either" \
  test "$(jq -r .prompt "$work/last_inference.json")" = "ARDS, PEEP"

write_config claude-haiku-5-5 '"llama"' 2
jq '.cursor_context = false' "$work/config.json" > "$work/c2" && mv "$work/c2" "$work/config.json"
CTX="$work/ctx.txt" run ok
check "context: cursor_context false ignores the file" \
  sh -c '! grep -q "Okafor" "$1" "$2"' _ "$work/last_chat.json" "$work/last_inference.json"

write_config claude-haiku-5-5 '"llama"' 2
CTX="$work/missing.txt" run ok
check "context: a missing file is fine" test "$code" = 0 -a "$out" = "$CLEAN"


kill $server; wait $server 2>/dev/null
write_config claude-haiku-5-5 true 2
run ok
check "transcription server down exits 2" test "$code" = 2 -a -z "$out"
check "transcription server down logged" grep -q "transcription server not reachable" "$work/err"

mv "$work/clip.wav" "$work/clip.saved"
run ok
check "missing clip exits 2" test "$code" = 2 -a -z "$out"
check "missing clip logged, not blamed on the server" sh -c 'grep -q "audio file missing or unreadable" "$1" && ! grep -q "not reachable" "$1"' _ "$work/err"
: > "$work/clip.wav"
run ok
check "empty clip exits 2" test "$code" = 2 -a -z "$out"
check "empty clip logged" grep -q "audio file is empty" "$work/err"
mv "$work/clip.saved" "$work/clip.wav"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
