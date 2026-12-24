#!/usr/bin/env bats
# test_models.bats - model names on their way to the providers. Offline:
# the provider functions are stubs.

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    mkdir -p "$HOME"
    unset AIWB_HOME

    source "${BATS_TEST_DIRNAME}/../lib/common.sh"
    source "${BATS_TEST_DIRNAME}/../lib/config.sh"
    source "${BATS_TEST_DIRNAME}/../lib/api.sh"

    call_gemini() { echo "$2"; }
    call_claude() { echo "$2"; }
    call_gemini_vision() { echo "$2"; }
    call_claude_vision() { echo "$2"; }
    call_openai() { echo "$2"; }
}

@test "normalize_model accepts short and full Gemini names" {
    [ "$(normalize_model gemini 2.5-flash)" = "gemini-2.5-flash" ]
    [ "$(normalize_model gemini gemini-2.5-flash)" = "gemini-2.5-flash" ]
}

@test "normalize_model accepts short and full Claude names" {
    [ "$(normalize_model claude some-model-1)" = "claude-some-model-1" ]
    [ "$(normalize_model claude claude-some-model-1)" = "claude-some-model-1" ]
}

@test "normalize_model repairs an already doubled prefix" {
    [ "$(normalize_model gemini gemini-gemini-2.5-flash)" = "gemini-2.5-flash" ]
}

@test "normalize_model leaves other providers alone" {
    [ "$(normalize_model openai gpt-4.1-mini)" = "gpt-4.1-mini" ]
    [ "$(normalize_model ollama llama3.2:latest)" = "llama3.2:latest" ]
}

@test "call_api sends one prefix for both name forms" {
    [ "$(call_api hi gemini 2.5-flash)" = "gemini-2.5-flash" ]
    [ "$(call_api hi gemini gemini-2.5-flash)" = "gemini-2.5-flash" ]
    [ "$(call_api hi claude claude-some-model-1)" = "claude-some-model-1" ]
}

@test "call_api_with_images sends one prefix for both name forms" {
    [ "$(call_api_with_images hi gemini gemini-2.5-flash "" x.png)" = "gemini-2.5-flash" ]
    [ "$(call_api_with_images hi claude some-model-1 "" x.png)" = "claude-some-model-1" ]
}
