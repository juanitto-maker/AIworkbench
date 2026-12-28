#!/usr/bin/env bash
# config.sh - Configuration management for AIWB

# Guard: prevent multiple sourcing
[[ -n "${AIWB_LIB_CONFIG_LOADED:-}" ]] && return 0

[[ -z "${AIWB_LIB_COMMON_LOADED:-}" ]] && source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# Model ids, output limits and prices
if [[ -f "$(dirname "${BASH_SOURCE[0]}")/models.conf" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/models.conf"
else
    printf '%s\n' "AIWB: lib/models.conf is missing, please reinstall or copy it next to the other libraries" >&2
fi

# ============================================================================
# CONSTANTS - Centralized configuration values
# ============================================================================

# API Configuration
readonly AIWB_MAX_TOKENS_DEFAULT=16000      # Default max tokens for API calls
readonly AIWB_TEMPERATURE_DEFAULT=0.2       # Default temperature (0.0-1.0, lower = more focused)
readonly AIWB_API_TIMEOUT=300               # API call timeout in seconds (5 minutes)
readonly AIWB_API_CONNECT_TIMEOUT=10        # Connection timeout in seconds
readonly AIWB_HEADLESS_TIMEOUT="${AIWB_HEADLESS_TIMEOUT:-300}"  # Headless pipeline timeout (seconds)

# Logging Configuration
readonly AIWB_LOG_RETENTION=10              # Number of log files to keep
readonly AIWB_MAX_LOG_SIZE=10485760         # Max log file size in bytes (10MB)
readonly AIWB_LOG_ROTATION_LINES=1000       # Lines to keep when rotating logs

# Context Configuration
readonly AIWB_CONTEXT_FILE_PREVIEW_LINES=20 # Lines to show when previewing files in context
readonly AIWB_MAX_FILE_SIZE=100000          # Max file size for context in bytes (100KB)

# UI Configuration
readonly AIWB_UI_MENU_HEIGHT=15             # Default menu height for gum choose
readonly AIWB_UI_SHORT_DELAY=0.1            # Short delay for UI updates (seconds)
readonly AIWB_UI_MEDIUM_DELAY=0.5           # Medium delay for UI updates (seconds)
readonly AIWB_UI_INFINITE_TIMEOUT=999999    # Infinite timeout for background processes (seconds)
readonly AIWB_ERROR_RETRY_DELAY=60          # Delay before retrying on errors (seconds)

# Threshold Configuration
readonly AIWB_RESPONSE_LINES_THRESHOLD=100  # Lines threshold for truncating large responses
readonly AIWB_EDITOR_PREVIEW_THRESHOLD=30   # Lines threshold for showing more/less in editor
readonly AIWB_OUTPUT_PREVIEW_THRESHOLD=20   # Lines threshold for output preview
readonly AIWB_MIN_API_KEY_LENGTH=30         # Minimum length for API key validation
readonly AIWB_CONTEXT_STATE_MAX_AGE_DAYS=7  # Maximum age for context state before warning (days)
readonly AIWB_KEY_DISPLAY_LIMIT=3           # Maximum number of keys to display in security audit

# HTTP Configuration
readonly AIWB_HTTP_ERROR_THRESHOLD=400      # HTTP status code threshold for errors

# Exit Codes
readonly AIWB_EXIT_SUCCESS=0                # Successful execution
readonly AIWB_EXIT_ERROR=1                  # General error
readonly AIWB_EXIT_USAGE=2                  # Usage/syntax error
readonly AIWB_EXIT_TRUNCATED=3              # Headless: output was cut off at the token limit
readonly AIWB_EXIT_SIGINT=130               # Exit code for SIGINT (Ctrl+C)

# ============================================================================
# CONFIGURATION PATHS
# ============================================================================

get_config_file() {
    echo "$(get_aiwb_home)/config.json"
}

get_session_file() {
    echo "$(get_aiwb_home)/.session"
}

get_env_file() {
    echo "$(get_aiwb_home)/.aiwb.env"
}

get_keys_file() {
    echo "$(get_aiwb_home)/.keys.age"
}

# ============================================================================
# WORKSPACE INITIALIZATION
# ============================================================================

init_workspace() {
    local workspace
    workspace="$(get_workspace)"

    debug "Initializing workspace at: $workspace"

    # Function to try creating workspace and subdirectories
    try_create_workspace() {
        local ws="$1"

        # Try to create main workspace directory
        ensure_dir "$ws" || return 1

        # Try to create subdirectories
        ensure_dir "$ws/projects" || return 1
        ensure_dir "$ws/tasks" || return 1
        ensure_dir "$ws/snapshots" || return 1
        ensure_dir "$ws/logs" || return 1
        ensure_dir "$ws/templates" || return 1
        ensure_dir "$ws/history" || return 1

        return 0
    }

    # Try to create workspace structure at configured location
    if ! try_create_workspace "$workspace"; then
        # If workspace creation fails (e.g., Termux storage not accessible),
        # fall back to .aiwb/workspace
        local fallback_workspace
        fallback_workspace="$(get_aiwb_home)/workspace"

        warn "Could not create workspace at: $workspace"
        warn "Falling back to: $fallback_workspace"

        if is_termux; then
            warn "If you want to use external storage, run: termux-setup-storage"
        fi

        workspace="$fallback_workspace"

        # Try fallback location
        if ! try_create_workspace "$workspace"; then
            err "CRITICAL: Cannot create workspace at $workspace"
            err "Please check filesystem permissions"
            return 1
        fi

        # Update config with fallback workspace
        local config_file
        config_file="$(get_config_file)"
        if [[ -f "$config_file" ]]; then
            local tmp
            tmp="$(aiwb_mktemp)"
            jq --arg ws "$workspace" '.workspace = $ws' "$config_file" > "$tmp" && mv "$tmp" "$config_file"
        fi
    fi

    # Create default inbox task if doesn't exist
    local inbox="$workspace/tasks/inbox.prompt.md"
    if [[ ! -f "$inbox" ]]; then
        cat > "$inbox" <<'EOF'
# Inbox

This is your default task workspace. Use this for quick experiments and one-off prompts.

## Current Task

<!-- Describe what you want to accomplish -->

## Context

<!-- Provide any relevant background information -->

## Requirements

<!-- List specific requirements or constraints -->
EOF
        debug "Created default inbox task"
    fi

    # Create AIWB home structure
    local aiwb_home
    aiwb_home="$(get_aiwb_home)"
    ensure_dir "$aiwb_home"

    success "Workspace initialized at: $workspace"
}

# ============================================================================
# CONFIG FILE MANAGEMENT
# ============================================================================

# Get default configuration
get_default_config() {
    cat <<'JSON'
{
  "version": "2.0.0",
  "workspace": "",
  "model_provider": "gemini",
  "model_name": "gemini-2.5-flash",
  "gemini_model": "",
  "claude_model": "",
  "openai_model": "",
  "groq_model": "",
  "xai_model": "",
  "current_task": "",
  "current_project": "",
  "preferences": {
    "auto_estimate": true,
    "confirm_before_generate": true,
    "show_costs": true,
    "stream_output": false,
    "tier_default": "Medium",
    "syntax_highlighting": true
  },
  "cost_tracking": {
    "enabled": true,
    "monthly_budget": 0,
    "currency": "USD"
  },
  "security": {
    "encrypt_keys": false,
    "warn_on_exposure": true
  }
}
JSON
}

# Load or create configuration
load_config() {
    local config_file
    config_file="$(get_config_file)"

    if [[ ! -f "$config_file" ]]; then
        debug "Creating new config file"
        ensure_dir "$(dirname "$config_file")"
        get_default_config > "$config_file"
    fi

    # Set workspace in config if not set
    local workspace
    workspace="$(get_workspace)"
    local current_ws
    current_ws="$(json_get '.workspace' "$config_file")"

    if [[ -z "$current_ws" || "$current_ws" == "null" ]]; then
        local tmp
        tmp="$(aiwb_mktemp)"
        jq --arg ws "$workspace" '.workspace = $ws' "$config_file" > "$tmp" && mv "$tmp" "$config_file"
    fi
}

# Get config value
config_get() {
    local key="$1"
    local default="${2:-}"
    local config_file
    config_file="$(get_config_file)"

    [[ ! -f "$config_file" ]] && load_config

    local value
    value="$(json_get ".$key" "$config_file")"

    if [[ -z "$value" || "$value" == "null" ]]; then
        echo "$default"
    else
        echo "$value"
    fi
}

# Set config value
config_set() {
    local key="$1"
    local value="$2"
    local config_file
    config_file="$(get_config_file)"

    [[ ! -f "$config_file" ]] && load_config

    local tmp
    tmp="$(aiwb_mktemp)"

    # Handle nested keys (e.g., "preferences.auto_estimate")
    if [[ "$key" == *.* ]]; then
        jq --arg v "$value" ".$key = \$v" "$config_file" > "$tmp" && mv "$tmp" "$config_file"
    else
        jq --arg k "$key" --arg v "$value" '.[$k] = $v' "$config_file" > "$tmp" && mv "$tmp" "$config_file"
    fi
}

# ============================================================================
# SESSION MANAGEMENT
# ============================================================================

save_session() {
    local session_file
    session_file="$(get_session_file)"

    local workspace provider model task project
    workspace="$(config_get workspace)"
    provider="$(config_get model_provider 'gemini')"
    model="$(config_get model_name "$(get_default_model "$provider")")"
    task="$(config_get current_task '')"
    project="$(config_get current_project '')"

    cat > "$session_file" <<JSON
{
  "workspace": "$workspace",
  "model_provider": "$provider",
  "model_name": "$model",
  "task": "$task",
  "project": "$project",
  "timestamp": "$(date -Iseconds)"
}
JSON
}

load_session() {
    local session_file
    session_file="$(get_session_file)"

    [[ ! -f "$session_file" ]] && return 0

    # Load session values into config if more recent
    local ws provider model task project
    ws="$(json_get '.workspace' "$session_file")"
    provider="$(json_get '.model_provider' "$session_file")"
    model="$(json_get '.model_name' "$session_file")"
    task="$(json_get '.task' "$session_file")"
    project="$(json_get '.project' "$session_file")"

    # Set config values if they exist (use || true to prevent set -e exit)
    [[ -n "$ws" && "$ws" != "null" ]] && config_set workspace "$ws" || true
    [[ -n "$provider" && "$provider" != "null" ]] && config_set model_provider "$provider" || true
    [[ -n "$model" && "$model" != "null" ]] && config_set model_name "$model" || true
    [[ -n "$task" && "$task" != "null" ]] && config_set current_task "$task" || true
    [[ -n "$project" && "$project" != "null" ]] && config_set current_project "$project" || true
}

# ============================================================================
# MODEL DEFAULTS
# ============================================================================

# The provider's default model: "<provider>_model" from the config if set,
# else the one in lib/models.conf
get_default_model() {
    local provider="${1:-gemini}"
    provider="${provider//[^a-z]/}"

    local configured="" config_file
    config_file="$(get_config_file)"
    if [[ -f "$config_file" ]]; then
        configured="$(json_get ".${provider}_model" "$config_file" 2>/dev/null)" || configured=""
    fi

    if [[ -n "$configured" && "$configured" != "null" ]]; then
        case "$provider" in
            gemini|claude) configured="$provider-${configured#"$provider"-}" ;;
        esac
        echo "$configured"
        return 0
    fi

    local var="AIWB_DEFAULT_MODEL_${provider}"
    echo "${!var:-}"
}

get_available_models() {
    local provider="${1:-gemini}"
    provider="${provider//[^a-z]/}"

    if [[ "$provider" == "ollama" ]] && have ollama; then
        ollama list 2>/dev/null | tail -n +2 | awk '{print $1}' | tr '\n' ' '
        return 0
    fi

    local var="AIWB_MODELS_${provider}"
    local list="${!var:-}" default_model
    [[ -z "$list" ]] && { echo ""; return 0; }

    # A default set in the config is offered even if the registry lacks it
    default_model="$(get_default_model "$provider")"
    if [[ -n "$default_model" && " $list " != *" $default_model "* ]]; then
        list="$default_model $list"
    fi
    echo "$list"
}

# ============================================================================
# MIGRATION OF STORED MODEL NAMES
# ============================================================================

# What a stored model name should be now: full id for Gemini and Claude, the
# provider's default where the name is empty or the model has been retired
current_model_name() {
    local provider="$1" model="$2"

    if [[ -z "$model" || "$model" == "null" ]]; then
        get_default_model "$provider"
        return 0
    fi

    case "$provider" in
        gemini|claude) model="$provider-${model#"$provider"-}" ;;
    esac

    case "$model" in
        gemini-1.*|gemini-2.0-*|claude-3*|claude-*-4-20250514|grok-beta|grok-2*)
            get_default_model "$provider"
            ;;
        *)
            echo "$model"
            ;;
    esac
}

# Rewrite the model in one "provider key / model key" pair of a JSON file
_migrate_model_pair() {
    local file="$1" provider_key="$2" model_key="$3" fallback_provider="$4"
    local provider model new full tmp

    provider="$(json_get ".$provider_key" "$file" 2>/dev/null)"
    model="$(json_get ".$model_key" "$file" 2>/dev/null)"
    [[ "$model" == "null" ]] && model=""
    [[ -z "$provider" || "$provider" == "null" ]] && provider="$fallback_provider"

    new="$(current_model_name "$provider" "$model")"
    [[ -z "$new" || "$new" == "$model" ]] && return 0

    tmp="$(aiwb_mktemp)"
    jq --arg p "$provider" --arg m "$new" ".$provider_key = \$p | .$model_key = \$m" "$file" > "$tmp" && mv "$tmp" "$file"

    # Adding the prefix is silent, replacing a model is not
    full="$model"
    case "$provider" in
        gemini|claude) full="$provider-${model#"$provider"-}" ;;
    esac
    if [[ -n "$model" && "$full" != "$new" ]]; then
        warn "Model '$model' is no longer offered, now using '$new'"
    fi
}

# Older configs hold short names, retired ids or (from install.sh) no model
migrate_model_config() {
    local config_file session_file
    config_file="$(get_config_file)"
    session_file="$(get_session_file)"

    if [[ -f "$config_file" ]]; then
        _migrate_model_pair "$config_file" model_provider model_name gemini
        local swarm_key provider_default
        for swarm_key in worker aggregator; do
            provider_default="gemini"
            [[ "$swarm_key" == "aggregator" ]] && provider_default="claude"
            if [[ -n "$(jq -r ".swarm.${swarm_key}_model // empty" "$config_file" 2>/dev/null)" ]]; then
                _migrate_model_pair "$config_file" "swarm.${swarm_key}_provider" "swarm.${swarm_key}_model" "$provider_default"
            fi
        done
    fi

    if [[ -f "$session_file" ]]; then
        _migrate_model_pair "$session_file" model_provider model_name gemini
    fi
}

# ============================================================================
# EXPORTS
# ============================================================================

export AIWB_LIB_CONFIG_LOADED=1
