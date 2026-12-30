#!/usr/bin/env bash
# Runs every headless module test and prints one summary line per test.
#   bash tools/run_tests.sh [test names...]
cd "$(dirname "$0")/.." || exit 1
mkdir -p .vibe/out/tests
TESTS=("$@")
if [ ${#TESTS[@]} -eq 0 ]; then
	TESTS=(traffic peds police pickups props weapons aircraft ui)
fi
fail=0
for t in "${TESTS[@]}"; do
	log=".vibe/out/tests/$t.log"
	timeout 300 godot --headless --path . "res://tests/${t}_test.tscn" --quit-after 60000 > "$log" 2>&1
	code=$?
	summary=$(grep -E "TEST OK|TEST FAILED|FAIL |SCRIPT ERROR|Parse Error" "$log" | head -n 4 | cut -c1-200 | tr "\n" " ")
	pass=$(grep -c "^PASS" "$log")
	fails=$(grep -c "^FAIL" "$log")
	echo "$t: exit=$code pass=$pass fail=$fails  $summary"
	if [ "$code" -ne 0 ] || [ "$fails" -ne 0 ]; then fail=1; fi
done
exit $fail
