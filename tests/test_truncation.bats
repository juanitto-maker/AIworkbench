#!/usr/bin/env bats
# test_truncation.bats - answers cut off at the token limit. Offline: curl is
# replaced by a function that writes FAKE_RESPONSE.

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    mkdir -p "$HOME"
    unset AIWB_HOME

    source "${BATS_TEST_DIRNAME}/../lib/common.sh"
    source "${BATS_TEST_DIRNAME}/../lib/config.sh"
    source "${BATS_TEST_DIRNAME}/../lib/api.sh"

    get_api_key() { echo "not-a-real-key"; }
    curl() {
        local out=""
        while [[ $# -gt 0 ]]; do
            [[ "$1" == "-o" ]] && out="$2"
            shift
        done
        printf '%s' "$FAKE_RESPONSE" > "$out"
    }

    export AIWB_TRUNCATION_FILE="$BATS_TEST_TMPDIR/cut"
    : > "$AIWB_TRUNCATION_FILE"
}

@test "max output comes from the registry, with a fallback" {
    [ "$(max_output_for claude claude-haiku-4-5-20251001)" = "16000" ]
    [ "$(max_output_for gemini gemini-2.5-flash)" = "16000" ]
    [ "$(max_output_for claude claude-unknown-9)" = "8192" ]
    [ "$(max_output_for openai some-model)" = "16000" ]
}

@test "Gemini parts are joined and MAX_TOKENS is noticed" {
    FAKE_RESPONSE='{"candidates":[{"content":{"parts":[{"text":"ab"},{"text":"cd"}]},"finishReason":"MAX_TOKENS"}]}'

    answer=$(call_gemini "hi" gemini-2.5-flash 10 2>/dev/null)

    [ "$answer" = "abcd" ]
    [ -s "$AIWB_TRUNCATION_FILE" ]
}

@test "Claude text blocks are joined and max_tokens is noticed" {
    FAKE_RESPONSE='{"content":[{"type":"text","text":"ab"},{"type":"text","text":"cd"}],"stop_reason":"max_tokens"}'

    answer=$(call_claude "hi" claude-haiku-4-5-20251001 10 2>/dev/null)

    [ "$answer" = "abcd" ]
    [ -s "$AIWB_TRUNCATION_FILE" ]
}

@test "an OpenAI-style answer cut for length is noticed" {
    FAKE_RESPONSE='{"choices":[{"message":{"content":"ab"},"finish_reason":"length"}]}'

    answer=$(call_openai "hi" gpt-4.1-mini 10 2>/dev/null)

    [ "$answer" = "ab" ]
    [ -s "$AIWB_TRUNCATION_FILE" ]
}

@test "a complete answer leaves no note" {
    FAKE_RESPONSE='{"candidates":[{"content":{"parts":[{"text":"ab"}]},"finishReason":"STOP"}]}'

    answer=$(call_gemini "hi" gemini-2.5-flash 10 2>/dev/null)

    [ "$answer" = "ab" ]
    [ ! -s "$AIWB_TRUNCATION_FILE" ]
}

@test "a cut-off edit is not written over the file" {
    source "${BATS_TEST_DIRNAME}/../lib/modes.sh"
    source "${BATS_TEST_DIRNAME}/../lib/editor.sh"
    cd "$BATS_TEST_TMPDIR"
    echo "the whole file" > notes.txt
    call_api() {
        note_truncation claude claude-haiku-4-5-20251001
        echo "half a"
    }
    apply_changes() { echo "$2" > "$1"; }
    ui_blink() { :; }
    ui_clear_line() { :; }
    is_repo_mode() { return 1; }

    run edit_file_with_ai "$BATS_TEST_TMPDIR/notes.txt" "shorten" claude m

    [ "$status" -eq 1 ]
    [ "$(cat notes.txt)" = "the whole file" ]
}
