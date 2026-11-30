#!/bin/bash
# Stand-in for the apple-cleanup helper, for tests. Saves its arguments and
# stdin to $APPLE_WORK, then acts out the scenario in $APPLE_WORK/local_scenario.
printf '%s\n' "$@" > "$APPLE_WORK/apple_args"
cat > "$APPLE_WORK/apple_stdin"
case $(cat "$APPLE_WORK/local_scenario") in
  ok)
    printf 'The patient has ARDS, and the PEEP is 10.'
    echo "apple-cleanup: 0.42s" >&2 ;;
  tags) printf '<transcript>The patient has ARDS, and the PEEP is 10.</transcript>\n' ;;
  unavailable)
    echo "apple-cleanup: model unavailable: appleIntelligenceNotEnabled" >&2
    exit 3 ;;
  guardrail)
    echo "apple-cleanup: guardrailViolation" >&2
    exit 4 ;;
  crash) exit 1 ;;
  hang) exec sleep 10 ;;
  refusal) printf "Sorry, I can't help with that request." ;;
  answer) printf 'Sure! ARDS is acute respiratory distress syndrome, a form of lung injury.' ;;
  short) printf 'The patient.' ;;
  rambling) for _ in 1 2 3 4 5 6 7 8 9 10; do printf 'The patient has ARDS and the PEEP is ten. '; done ;;
  empty) ;;
esac
