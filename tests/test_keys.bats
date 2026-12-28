#!/usr/bin/env bats
# test_keys.bats - the key file is read as data, and keys stay off curl's
# command line. Offline: curl is replaced by a function.

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    mkdir -p "$HOME/.aiwb"
    unset AIWB_HOME GEMINI_API_KEY ANTHROPIC_API_KEY

    source "${BATS_TEST_DIRNAME}/../lib/common.sh"
    source "${BATS_TEST_DIRNAME}/../lib/config.sh"
    source "${BATS_TEST_DIRNAME}/../lib/api.sh"
    source "${BATS_TEST_DIRNAME}/../lib/security.sh"

    KEYS="$HOME/.aiwb/.aiwb.env"
}

@test "the key file is parsed, not executed" {
    printf '%s\n' \
        "export GEMINI_API_KEY=\"\$(touch $BATS_TEST_TMPDIR/ran)\"" \
        "ANTHROPIC_API_KEY='abc-123' # a comment" \
        "export OPENAI_API_KEY=plain_value" \
        "touch $BATS_TEST_TMPDIR/ran" > "$KEYS"

    load_env_file "$KEYS"

    [ ! -e "$BATS_TEST_TMPDIR/ran" ]
    [ "$GEMINI_API_KEY" = "\$(touch $BATS_TEST_TMPDIR/ran)" ]
    [ "$ANTHROPIC_API_KEY" = "abc-123" ]
    [ "$OPENAI_API_KEY" = "plain_value" ]
    [ "$(get_api_key claude)" = "abc-123" ]
}

@test "a key with shell characters is not saved" {
    run set_api_key gemini 'abc"$(id)'
    [ "$status" -eq 1 ]
    [ ! -s "$KEYS" ]
}

@test "keys are sent in a header file, never on the command line" {
    printf 'export GEMINI_API_KEY="not-a-real-gemini-key"\n' > "$KEYS"
    printf 'export ANTHROPIC_API_KEY="not-a-real-claude-key"\n' >> "$KEYS"
    export FAKE_LOG="$BATS_TEST_TMPDIR/curl"
    curl() {
        local out=""
        echo "$*" >> "$FAKE_LOG.args"
        while [[ $# -gt 0 ]]; do
            case "$1" in
                -o) out="$2"; shift ;;
                -H) [[ "$2" == @* ]] && cat "${2#@}" >> "$FAKE_LOG.headers"; shift ;;
            esac
            shift
        done
        printf '{"candidates":[{"content":{"parts":[{"text":"ok"}]}}],"content":[{"type":"text","text":"ok"}]}' > "$out"
    }

    [ "$(call_gemini hi gemini-2.5-flash 10)" = "ok" ]
    [ "$(call_claude hi claude-haiku-4-5-20251001 10)" = "ok" ]

    ! grep -q "not-a-real" "$FAKE_LOG.args"
    grep -q "^x-goog-api-key: not-a-real-gemini-key$" "$FAKE_LOG.headers"
    grep -q "^x-api-key: not-a-real-claude-key$" "$FAKE_LOG.headers"
}

@test "a header file left by a cut-short run is removed on exit" {
    export TMPDIR="$BATS_TEST_TMPDIR/tmp"
    local file
    file="$(secret_header_file "x-api-key: not-a-real-key")"
    [ -f "$file" ]
    [[ "$file" == "$TMPDIR/aiwb_curl_hdr_$$_"* ]]

    run_cleanup_handlers

    [ ! -e "$file" ]
}
