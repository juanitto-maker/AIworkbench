#!/usr/bin/env bats
# test_refine.bats - the generate -> verify -> refine loop, offline.
# call_api is replaced by a stub, so no provider is ever contacted.

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    mkdir -p "$HOME"
    unset AIWB_HOME AIWB_DEADLINE

    source "${BATS_TEST_DIRNAME}/../lib/common.sh"
    source "${BATS_TEST_DIRNAME}/../lib/ui.sh"
    source "${BATS_TEST_DIRNAME}/../lib/config.sh"
    source "${BATS_TEST_DIRNAME}/../lib/api.sh"
    source "${BATS_TEST_DIRNAME}/../lib/modes.sh"

    track_usage() { :; }

    # Reviews answer with the next entry of VERDICTS, anything else is a
    # revision. Calls are counted in files: call_api runs in subshells.
    call_api() {
        echo "$2:$3" >> "$BATS_TEST_TMPDIR/calls"
        if [[ "$1" == *'exactly "VERDICT: PASS"'* ]]; then
            echo x >> "$BATS_TEST_TMPDIR/reviews"
            local n
            n=$(wc -l < "$BATS_TEST_TMPDIR/reviews")
            printf 'comment %s\nVERDICT: %s\n' "$n" "${VERDICTS[$((n - 1))]}"
        else
            printf '%s' "$1" > "$BATS_TEST_TMPDIR/revision_prompt"
            echo "revised draft"
        fi
    }

    OUT="$BATS_TEST_TMPDIR/make_x.md"
    echo "first draft" > "$OUT"
}

calls() { wc -l < "$BATS_TEST_TMPDIR/calls" | tr -d ' '; }

run_loop() { # rounds
    refine_loop "the task" "$OUT" gemini gen-model claude check-model "$1" ""
}

@test "loop stops after one review when the verdict is PASS" {
    VERDICTS=(PASS PASS)
    run_loop 2 > /dev/null

    [ "$(calls)" -eq 1 ]
    [ "$REFINE_VERDICT" = "PASS" ]
    [ "$REFINE_REVIEWS" -eq 1 ]
    [ "$REFINE_REVISIONS" -eq 0 ]
    [ "$(cat "$OUT")" = "first draft" ]
    [ -f "${OUT%.md}.iter1.md" ]
    [ -f "${OUT%.md}.iter1.feedback.md" ]
    [ -f "${OUT%.md}.feedback.md" ]
    [ ! -f "${OUT%.md}.iter2.md" ]
}

@test "a FAIL verdict revises the draft, then PASS stops" {
    VERDICTS=(FAIL PASS)
    run_loop 2 > /dev/null

    [ "$(calls)" -eq 3 ]
    [ "$REFINE_REVISIONS" -eq 1 ]
    [ "$REFINE_VERDICT" = "PASS" ]
    [ "$(cat "$OUT")" = "revised draft" ]
    [ "$(cat "${OUT%.md}.iter1.md")" = "first draft" ]
    [ "$(cat "${OUT%.md}.iter2.md")" = "revised draft" ]
}

@test "the revision prompt carries task, draft, feedback and the full-output rule" {
    VERDICTS=(FAIL PASS)
    run_loop 2 > /dev/null

    prompt=$(cat "$BATS_TEST_TMPDIR/revision_prompt")
    [[ "$prompt" == *"the task"* ]]
    [[ "$prompt" == *"first draft"* ]]
    [[ "$prompt" == *"comment 1"* ]]
    [[ "$prompt" == *"complete corrected output, not a diff"* ]]
}

@test "the reviewer model and the generator model are the configured ones" {
    VERDICTS=(FAIL PASS)
    run_loop 2 > /dev/null

    [ "$(sed -n 1p "$BATS_TEST_TMPDIR/calls")" = "claude:check-model" ]
    [ "$(sed -n 2p "$BATS_TEST_TMPDIR/calls")" = "gemini:gen-model" ]
    [ "$(sed -n 3p "$BATS_TEST_TMPDIR/calls")" = "claude:check-model" ]
}

@test "the loop ends after the last round even if every review fails" {
    VERDICTS=(FAIL FAIL FAIL FAIL)
    run_loop 2 > /dev/null

    [ "$(calls)" -eq 4 ]
    [ "$REFINE_REVIEWS" -eq 2 ]
    [ "$REFINE_REVISIONS" -eq 2 ]
    [ "$REFINE_VERDICT" = "FAIL" ]
}

@test "a failed review keeps the draft and is not an error" {
    call_api() { return 1; }
    run run_loop 2
    [ "$status" -eq 0 ]
    [ "$(cat "$OUT")" = "first draft" ]
}

@test "a failed revision keeps the draft" {
    call_api() {
        if [[ "$1" == *'exactly "VERDICT: PASS"'* ]]; then
            echo "VERDICT: FAIL"
        else
            return 1
        fi
    }
    run run_loop 2
    [ "$status" -eq 0 ]
    [ "$(cat "$OUT")" = "first draft" ]
}

@test "no revision is started when the headless deadline is too close" {
    VERDICTS=(FAIL FAIL)
    MODE_LAST_GEN_SECONDS=100
    AIWB_DEADLINE=$((SECONDS + 60))
    run_loop 2 > /dev/null 2>&1

    [ "$(calls)" -eq 1 ]
    [ "$REFINE_REVISIONS" -eq 0 ]
    [ "$(cat "$OUT")" = "first draft" ]
}

@test "verdict_of reads the verdict line, with or without markdown" {
    [ "$(verdict_of $'fine\nVERDICT: PASS')" = "PASS" ]
    [ "$(verdict_of $'fine\n**VERDICT: PASS**\n')" = "PASS" ]
    [ "$(verdict_of $'fine\nverdict: pass.\r')" = "PASS" ]
    [ "$(verdict_of $'VERDICT: PASS\nsecond thoughts\nVERDICT: FAIL')" = "FAIL" ]
}

@test "verdict_of counts a missing or inline verdict as FAIL" {
    [ "$(verdict_of "looks good to me")" = "FAIL" ]
    [ "$(verdict_of "I cannot write VERDICT: PASS yet")" = "FAIL" ]
    [ "$(verdict_of 'End with VERDICT: PASS or VERDICT: FAIL')" = "FAIL" ]
    [ "$(verdict_of "")" = "FAIL" ]
}

@test "set_verifier_from_spec accepts the forms headless callers use" {
    set_verifier_from_spec "auto"
    [ "$MODE_CHECK_PROVIDER/$MODE_CHECK_MODEL" = "auto/auto" ]
    set_verifier_from_spec "claude:auto"
    [ "$MODE_CHECK_PROVIDER/$MODE_CHECK_MODEL" = "claude/auto" ]
    set_verifier_from_spec "gemini"
    [ "$MODE_CHECK_PROVIDER/$MODE_CHECK_MODEL" = "gemini/auto" ]
    set_verifier_from_spec "ollama:llama3.2:latest"
    [ "$MODE_CHECK_PROVIDER/$MODE_CHECK_MODEL" = "ollama/llama3.2:latest" ]
    set_verifier_from_spec "none"
    [ -z "$MODE_CHECK_PROVIDER$MODE_CHECK_MODEL" ]
    set_verifier_from_spec "nonsense:x" 2> /dev/null
    [ -z "$MODE_CHECK_PROVIDER$MODE_CHECK_MODEL" ]
}

@test "auto picks the other of Gemini and Claude, else the generator's provider" {
    has_api_key() { [[ "$1" == "claude" || "$1" == "gemini" ]]; }
    [ "$(resolve_auto_verifier gemini)" = "claude" ]
    [ "$(resolve_auto_verifier claude)" = "gemini" ]
    [ "$(resolve_auto_verifier openai)" = "gemini" ]
    has_api_key() { [[ "$1" == "openai" ]]; }
    [ "$(resolve_auto_verifier openai)" = "openai" ]
}

@test "a cut revision does not replace a complete draft" {
    VERDICTS=(FAIL PASS)
    call_api() {
        if [[ "$1" == *'exactly "VERDICT: PASS"'* ]]; then
            printf 'comment\nVERDICT: FAIL\n'
        else
            echo "claude cut-model" >> "$AIWB_TRUNCATION_FILE"
            echo "half a dra"
        fi
    }

    run_loop 2 > /dev/null 2>&1

    [ "$(cat "$OUT")" = "first draft" ]
    [ "$(cat "${OUT%.md}.iter2.cut.md")" = "half a dra" ]
    [ ! -f "$OUT.truncated" ]
}
