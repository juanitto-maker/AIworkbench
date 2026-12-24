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

@test "every provider has a default model that its menu offers" {
    for p in gemini claude openai groq xai ollama; do
        list="AIWB_MODELS_$p"
        default_model="$(get_default_model $p)"
        [ -n "$default_model" ]
        [[ " ${!list} " == *" $default_model "* ]]
    done
}

@test "no retired model ids are left in the code paths" {
    cd "${BATS_TEST_DIRNAME}/.."
    # allowed: the pattern that migrates old configs, and price rows
    run bash -c "grep -rnE 'gemini-(1\.5|2\.0)|[^0-9]2\.0-flash|claude-3|3-haiku|3-5-sonnet|gpt-4o|gpt-3\.5|grok-beta|grok-2|-4-20250514' \
        aiwb aiwb_headless lib completions install.sh install-termux.sh scripts/install-termux.sh \
        | grep -v 'grok-beta|grok-2\*)' | grep -vE '^lib/models.conf:[0-9]+: +\"\*'"
    [ -z "$output" ]
}

@test "<provider>_model in the config overrides the registry default" {
    mkdir -p "$HOME/.aiwb"
    echo '{"claude_model": "claude-next-1", "gemini_model": "next-flash"}' > "$HOME/.aiwb/config.json"
    [ "$(get_default_model claude)" = "claude-next-1" ]
    [ "$(get_default_model gemini)" = "gemini-next-flash" ]
    [[ " $(get_available_models claude) " == *" claude-next-1 "* ]]
}

@test "stored short and retired model names are migrated" {
    mkdir -p "$HOME/.aiwb"
    echo '{"model_provider": "gemini", "model_name": "gemini-2.0-flash-exp",
           "swarm": {"worker_provider": "gemini", "worker_model": "2.5-flash"}}' > "$HOME/.aiwb/config.json"
    echo '{"model_provider": "claude", "model_name": "haiku-4-5-20251001"}' > "$HOME/.aiwb/.session"

    migrate_model_config

    [ "$(jq -r .model_name "$HOME/.aiwb/config.json")" = "gemini-2.5-flash" ]
    [ "$(jq -r .swarm.worker_model "$HOME/.aiwb/config.json")" = "gemini-2.5-flash" ]
    [ "$(jq -r .model_name "$HOME/.aiwb/.session")" = "claude-haiku-4-5-20251001" ]
}

@test "a config without a model gets the default" {
    mkdir -p "$HOME/.aiwb"
    echo '{"workspace": {"root": "x"}}' > "$HOME/.aiwb/config.json"

    migrate_model_config

    [ "$(jq -r .model_provider "$HOME/.aiwb/config.json")" = "gemini" ]
    [ "$(jq -r .model_name "$HOME/.aiwb/config.json")" = "gemini-2.5-flash" ]
}

@test "prices come from the registry" {
    [ "$(get_pricing gemini gemini-2.5-flash output)" = "2.50" ]
    [ "$(get_pricing claude claude-haiku-4-5-20251001 input)" = "1.00" ]
    [ "$(get_pricing ollama llama3.2:latest input)" = "0" ]
    [ "$(get_pricing openai gpt-4o-mini-2024-07-18 input)" = "0.15" ]
    [ "$(get_pricing openai gpt-4.1-mini input)" = "0.40" ]
}

@test "the key test uses the default model and accepts any text" {
    source "${BATS_TEST_DIRNAME}/../lib/security.sh"
    call_gemini() {
        echo "$2 $3 ${AIWB_GEMINI_THINKING_BUDGET}" > "$HOME/seen"
        echo "there is no error here"
    }

    run test_api_key gemini
    [ "$status" -eq 0 ]
    [ "$(cat "$HOME/seen")" = "gemini-2.5-flash 64 0" ]

    call_gemini() { return 0; }
    run test_api_key gemini
    [ "$status" -eq 1 ]
}
