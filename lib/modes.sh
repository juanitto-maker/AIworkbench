#!/usr/bin/env bash
# modes.sh - Mode-based workflow system (/make, /tweak, /debug)

[[ -z "${AIWB_LIB_COMMON_LOADED:-}" ]] && source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
[[ -z "${AIWB_LIB_UI_LOADED:-}" ]] && source "$(dirname "${BASH_SOURCE[0]}")/ui.sh"
[[ -z "${AIWB_LIB_CONFIG_LOADED:-}" ]] && source "$(dirname "${BASH_SOURCE[0]}")/config.sh"

# Load swarm.sh with error checking
if [[ -z "${AIWB_LIB_SWARM_LOADED:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/swarm.sh" || {
        echo "ERROR: Failed to load swarm.sh!" >&2
    }
fi

# ============================================================================
# MODE STATE MANAGEMENT
# ============================================================================

# Global mode state variables
MODE_CURRENT=""
MODE_PROMPT=""
MODE_INSTRUCT_FILE=""
MODE_MODEL_PROVIDER=""
MODE_MODEL_NAME=""
MODE_UPLOADS=()
MODE_CHECK_PROVIDER=""
MODE_CHECK_MODEL=""
MODE_CHECK_INSTRUCT=""
# Verify-and-refine rounds used when a reviewer is set (0 = no verification)
MODE_ITERATIONS_DEFAULT=2
MODE_ITERATIONS=""
# Newest output file written by this run
MODE_LAST_OUTPUT_FILE=""

#############################
# Add file or directory to context with size validation
#
# Validates file/directory size before adding to MODE_UPLOADS.
# Skips files that exceed AIWB_MAX_FILE_SIZE.
#
# Arguments:
#   $1 - file or directory path to add
# Returns:
#   0 if added successfully, 1 if skipped
# Example:
#   add_to_context "/path/to/file.txt"
#############################
add_to_context() {
    local path="$1"

    # Check if path exists
    if [[ ! -e "$path" ]]; then
        warn "Path not found: $path"
        return 1
    fi

    # If it's a directory, add it directly (size check happens during API call)
    if [[ -d "$path" ]]; then
        MODE_UPLOADS+=("$path")
        return 0
    fi

    # For files, check size
    if [[ -f "$path" ]]; then
        local size
        size=$(stat -f%z "$path" 2>/dev/null || stat -c%s "$path" 2>/dev/null || echo "0")

        if [[ $size -gt $AIWB_MAX_FILE_SIZE ]]; then
            local size_kb=$((size / 1024))
            local limit_kb=$((AIWB_MAX_FILE_SIZE / 1024))
            warn "File too large (${size_kb}KB > ${limit_kb}KB): $path"
            warn "Consider splitting the file or using /scanrepo for large files"
            return 1
        fi

        MODE_UPLOADS+=("$path")
        return 0
    fi

    return 1
}

# ============================================================================
# PROMPT BUILDING WITH CONTEXT
# ============================================================================

# Build a complete prompt including all context (MODE_UPLOADS, instructions, etc.)
# This ensures context consistency across all API call entry points
# Usage: build_prompt_with_context "base prompt text" [include_mode_prefix]
build_prompt_with_context() {
    local base_prompt="$1"
    local include_mode_prefix="${2:-false}"

    local final_prompt=""

    # Add mode-specific prefix if requested
    if [[ "$include_mode_prefix" == "true" && -n "$MODE_CURRENT" ]]; then
        case "$MODE_CURRENT" in
            make)
                final_prompt="Generate code from scratch:

$base_prompt"
                ;;
            tweak)
                final_prompt="Modify/update the following code:

$base_prompt"
                ;;
            debug)
                final_prompt="Find and fix errors in the code:

$base_prompt"
                ;;
            *)
                final_prompt="$base_prompt"
                ;;
        esac
    else
        final_prompt="$base_prompt"
    fi

    # Add uploaded files context
    if [[ ${#MODE_UPLOADS[@]} -gt 0 ]]; then
        local has_text_context=false
        local context_images=()

        # First pass: identify images vs text files
        for item in "${MODE_UPLOADS[@]}"; do
            if [[ -f "$item" ]] && is_image_file "$item"; then
                context_images+=("$item")
            elif [[ -f "$item" ]] || [[ -d "$item" ]]; then
                has_text_context=true
            fi
        done

        # Second pass: add text content to prompt
        if [[ "$has_text_context" = true ]]; then
            final_prompt="$final_prompt

=== CONTEXT FILES ===
"
            for item in "${MODE_UPLOADS[@]}"; do
                # Skip images - they'll be sent separately
                if [[ -f "$item" ]] && is_image_file "$item"; then
                    final_prompt="$final_prompt

--- Image: $item ---
[Image will be analyzed by vision model]
"
                    continue
                fi

                if [[ -f "$item" ]]; then
                    # Check file size before reading
                    local file_size
                    file_size=$(stat -f%z "$item" 2>/dev/null || stat -c%s "$item" 2>/dev/null || echo "0")

                    if [[ $file_size -gt $AIWB_MAX_FILE_SIZE ]]; then
                        local size_kb=$((file_size / 1024))
                        local limit_kb=$((AIWB_MAX_FILE_SIZE / 1024))
                        final_prompt="$final_prompt

--- File: $item (SKIPPED - too large: ${size_kb}KB > ${limit_kb}KB) ---
[File skipped due to size limit. Consider using /scanrepo or splitting the file]
"
                    else
                        final_prompt="$final_prompt

--- File: $item ---
$(cat "$item")
"
                    fi
                elif [[ -d "$item" ]]; then
                    final_prompt="$final_prompt

--- Directory: $item ---
$(find "$item" -type f -name "*.sh" -o -name "*.py" -o -name "*.js" -o -name "*.md" 2>/dev/null | head -5 | while read f; do
                        echo "File: $f"
                        head -"$AIWB_CONTEXT_FILE_PREVIEW_LINES" "$f"
                        echo "..."
                    done)
"
                fi
            done
        fi

        # If we have images, add a note
        if [[ ${#context_images[@]} -gt 0 ]]; then
            final_prompt="$final_prompt

=== CONTEXT IMAGES (${#context_images[@]}) ===
"
            for img in "${context_images[@]}"; do
                final_prompt="$final_prompt- $img
"
            done
        fi
    fi

    echo "$final_prompt"
}

# Get context images from MODE_UPLOADS
# Returns array of image file paths
get_context_images() {
    local images=()
    for item in "${MODE_UPLOADS[@]}"; do
        if [[ -f "$item" ]] && is_image_file "$item"; then
            images+=("$item")
        fi
    done
    printf '%s\n' "${images[@]}"
}

# Clear all MODE state variables
# This ensures complete context clearing
clear_all_mode_state() {
    MODE_CURRENT=""
    MODE_PROMPT=""
    MODE_INSTRUCT_FILE=""
    MODE_UPLOADS=()
    # Note: Don't clear model settings as they're configuration, not context
    # MODE_MODEL_PROVIDER and MODE_MODEL_NAME are preserved
    MODE_CHECK_PROVIDER=""
    MODE_CHECK_MODEL=""
    MODE_CHECK_INSTRUCT=""
}

# Initialize mode
init_mode() {
    local mode="$1"
    MODE_CURRENT="$mode"

    # Keep model settings from last run or use defaults
    if [[ -z "$MODE_MODEL_PROVIDER" ]]; then
        MODE_MODEL_PROVIDER="$(config_get model_provider)"
        MODE_MODEL_NAME="$(config_get model_name)"
    fi

    # Don't clear state - persist across menu visits
}

# Reset mode state
reset_mode() {
    MODE_CURRENT=""
    MODE_PROMPT=""
    MODE_INSTRUCT_FILE=""
    MODE_UPLOADS=()
    MODE_CHECK_PROVIDER=""
    MODE_CHECK_MODEL=""
    MODE_CHECK_INSTRUCT=""
    # Keep model settings for next time
}

# Get current instruction display
get_instruction_display() {
    if [[ -n "$MODE_PROMPT" ]]; then
        echo "Text: ${MODE_PROMPT:0:30}..."
    elif [[ -n "$MODE_INSTRUCT_FILE" ]]; then
        echo "File: $(basename "$MODE_INSTRUCT_FILE")"
    else
        echo "(not set)"
    fi
}

# Get model display
get_model_display() {
    echo "$MODE_MODEL_PROVIDER $MODE_MODEL_NAME"
}

# Get uploads display
get_uploads_display() {
    if [[ ${#MODE_UPLOADS[@]} -gt 0 ]]; then
        echo "${#MODE_UPLOADS[@]} items"
    else
        echo "(none)"
    fi
}

# Get check display
get_check_display() {
    if [[ -n "$MODE_CHECK_PROVIDER" ]]; then
        if [[ "$MODE_CHECK_PROVIDER" == "auto" ]]; then
            echo "Auto"
        else
            echo "$MODE_CHECK_PROVIDER $MODE_CHECK_MODEL"
        fi
    else
        echo "(not set)"
    fi
}

# ============================================================================
# MODE MENU FUNCTIONS
# ============================================================================

# Prompt menu (text instruction)
menu_prompt() {
    local text
    text=$(ui_input "Enter instructions:")

    if [[ -n "$text" ]]; then
        MODE_PROMPT="$text"
        MODE_INSTRUCT_FILE=""  # Clear file if text is set
        success "Prompt set (${#text} characters)"
    fi
}

# URL input and download menu
menu_url_input() {
    local mode="$1"  # "upload" or "instruct"
    local url
    url=$(ui_input "Enter URL (GitHub repo, raw file, etc.):")

    if [[ -z "$url" ]]; then
        return 0
    fi

    local workspace download_dir
    workspace="$(get_workspace)"
    download_dir="$workspace/downloads"
    ensure_dir "$download_dir"

    # Check if it's a GitHub repo URL
    if [[ "$url" =~ github\.com.*\.git$ ]] || [[ "$url" =~ ^https://github\.com/[^/]+/[^/]+/?$ ]]; then
        # Clone GitHub repository
        msg "Cloning repository from $url..."
        local repo_name=$(basename "$url" .git)
        local target_dir="$download_dir/$repo_name"

        if [[ -d "$target_dir" ]]; then
            warn "Repository already exists: $target_dir"
            if ui_confirm "Use existing repository?" "yes"; then
                if [[ "$mode" == "upload" ]]; then
                    MODE_UPLOADS+=("$target_dir")
                    success "Added repository: $target_dir"
                else
                    err "Cannot use directory as instruction file. Please select a specific file."
                fi
                return 0
            else
                msg "Removing existing repository..."
                rm -rf "$target_dir"
            fi
        fi

        if git clone "$url" "$target_dir" 2>/dev/null; then
            success "Repository cloned to: $target_dir"
            if [[ "$mode" == "upload" ]]; then
                MODE_UPLOADS+=("$target_dir")
                success "Added repository as context"
            else
                # For instruct mode, let user browse the cloned repo
                local selected_file
                selected_file=$(menu_file_browser "$target_dir")
                if [[ -f "$selected_file" ]]; then
                    MODE_INSTRUCT_FILE="$selected_file"
                    MODE_PROMPT=""
                    local size=$(wc -w < "$selected_file" 2>/dev/null || echo 0)
                    success "Instructions loaded from file ($size words)"
                fi
            fi
        else
            err "Failed to clone repository"
        fi
    else
        # Download direct file
        msg "Downloading file from $url..."
        local filename=$(basename "$url" | cut -d'?' -f1)
        [[ -z "$filename" ]] && filename="downloaded_file"
        local target_file="$download_dir/$filename"

        if curl -fsSL "$url" -o "$target_file" 2>/dev/null; then
            success "File downloaded to: $target_file"
            if [[ "$mode" == "upload" ]]; then
                MODE_UPLOADS+=("$target_file")
                success "Added file as context"
            else
                MODE_INSTRUCT_FILE="$target_file"
                MODE_PROMPT=""
                local size=$(wc -w < "$target_file" 2>/dev/null || echo 0)
                success "Instructions loaded from file ($size words)"
            fi
        else
            err "Failed to download file from URL"
        fi
    fi
}

# Instruct menu (file-based instruction)
menu_instruct() {
    while true; do
        local choice
        local current_file="${MODE_INSTRUCT_FILE:-None}"
        local current_display="Current: $current_file"

        choice=$(ui_choose "Instruction File ($current_display)" \
            "Browse files" \
            "Browse outputs" \
            "Type path manually" \
            "From URL" \
            "View current file" \
            "Clear" \
            "Back")

        case "$choice" in
            "Browse files")
                # Storage location selection
                local storage_choice
                storage_choice=$(ui_choose "Select Storage Location" \
                    "Internal Storage ($HOME)" \
                    "External Storage (SD Card)" \
                    "Current Directory (.)" \
                    "Back")

                case "$storage_choice" in
                    "Internal Storage"*)
                        local selected_file
                        selected_file=$(menu_file_browser "$HOME")
                        if [[ -f "$selected_file" ]]; then
                            MODE_INSTRUCT_FILE="$selected_file"
                            MODE_PROMPT=""  # Clear text if file is set
                            local size=$(wc -w < "$selected_file" 2>/dev/null || echo 0)
                            success "Instructions loaded from file ($size words)"
                        fi
                        ;;
                    "External Storage"*)
                        local ext_path=""
                        if [[ -d "$HOME/storage/shared" ]]; then
                            ext_path="$HOME/storage/shared"
                        elif [[ -d "/storage/emulated/0" ]]; then
                            ext_path="/storage/emulated/0"
                        elif [[ -d "/sdcard" ]]; then
                            ext_path="/sdcard"
                        else
                            warn "Auto-detection failed. Common paths not found."
                            local custom_path
                            custom_path=$(ui_input "Enter external storage path (or leave empty to cancel):")
                            if [[ -n "$custom_path" ]] && [[ -d "$custom_path" ]]; then
                                ext_path="$custom_path"
                            fi
                        fi
                        if [[ -n "$ext_path" ]]; then
                            local selected_file
                            selected_file=$(menu_file_browser "$ext_path")
                            if [[ -f "$selected_file" ]]; then
                                MODE_INSTRUCT_FILE="$selected_file"
                                MODE_PROMPT=""
                                local size=$(wc -w < "$selected_file" 2>/dev/null || echo 0)
                                success "Instructions loaded from file ($size words)"
                            fi
                        fi
                        ;;
                    "Current Directory"*)
                        local selected_file
                        selected_file=$(menu_file_browser ".")
                        if [[ -f "$selected_file" ]]; then
                            MODE_INSTRUCT_FILE="$selected_file"
                            MODE_PROMPT=""
                            local size=$(wc -w < "$selected_file" 2>/dev/null || echo 0)
                            success "Instructions loaded from file ($size words)"
                        fi
                        ;;
                esac
                ;;
            "Browse outputs")
                local workspace output_dir
                workspace="$(get_workspace)"
                output_dir="$workspace/outputs"
                local selected_file
                selected_file=$(menu_file_browser "$output_dir")
                if [[ -f "$selected_file" ]]; then
                    MODE_INSTRUCT_FILE="$selected_file"
                    MODE_PROMPT=""
                    local size=$(wc -w < "$selected_file" 2>/dev/null || echo 0)
                    success "Instructions loaded from file ($size words)"
                fi
                ;;
            "Type path manually")
                local file
                file=$(ui_input "Instruction file path:" "$MODE_INSTRUCT_FILE")
                if [[ -n "$file" ]]; then
                    if [[ -f "$file" ]]; then
                        MODE_INSTRUCT_FILE="$file"
                        MODE_PROMPT=""
                        local size=$(wc -w < "$file" 2>/dev/null || echo 0)
                        success "Instructions loaded from file ($size words)"
                    else
                        err "File not found: $file"
                    fi
                fi
                ;;
            "From URL")
                menu_url_input "instruct"
                ;;
            "View current file")
                if [[ -n "$MODE_INSTRUCT_FILE" ]] && [[ -f "$MODE_INSTRUCT_FILE" ]]; then
                    clear 2>/dev/null || true
                    ui_header "Instruction File: $MODE_INSTRUCT_FILE"
                    echo ""
                    display_code_file "$MODE_INSTRUCT_FILE"
                    echo ""
                    ui_confirm "Press enter to continue..."
                else
                    warn "No instruction file set"
                fi
                ;;
            "Clear")
                MODE_INSTRUCT_FILE=""
                success "Instruction file cleared"
                ;;
            "Back"|"")
                return 0
                ;;
        esac
    done
}

# Model menu - nested navigation
menu_model() {
    while true; do
        local choice
        choice=$(ui_choose "Model Selection" \
            "Choose provider" \
            "Use default ($(config_get model_provider) $(config_get model_name))" \
            "Back")

        case "$choice" in
            "Choose provider")
                menu_model_provider && return 0
                ;;
            "Use default"*)
                MODE_MODEL_PROVIDER="$(config_get model_provider)"
                MODE_MODEL_NAME="$(config_get model_name)"
                success "Using default: $MODE_MODEL_PROVIDER $MODE_MODEL_NAME"
                return 0
                ;;
            "Back"|"")
                return 0
                ;;
        esac
    done
}

# Provider selection submenu
menu_model_provider() {
    while true; do
        local provider
        provider=$(ui_choose "Select Provider" \
            "gemini" \
            "claude" \
            "openai" \
            "groq" \
            "xai" \
            "ollama" \
            "Back")

        case "$provider" in
            "Back"|"")
                return 1
                ;;
            *)
                menu_model_specific "$provider" && return 0
                ;;
        esac
    done
}

# Model selection submenu for specific provider
menu_model_specific() {
    local provider="$1"

    while true; do
        local available
        available=$(get_available_models "$provider")

        local model
        model=$(ui_choose "Select Model for $provider" $available "Back")

        case "$model" in
            "Back"|"")
                return 1
                ;;
            *)
                MODE_MODEL_PROVIDER="$provider"
                MODE_MODEL_NAME="$model"
                success "Model set to: $provider $model"
                return 0
                ;;
        esac
    done
}

# Uploads menu
menu_uploads() {
    while true; do
        local choice
        local current_display=$(get_uploads_display)

        choice=$(ui_choose "Context Files ($current_display)" \
            "Current repo/folder" \
            "Browse files" \
            "Browse outputs" \
            "Type path manually" \
            "From URL" \
            "List uploads" \
            "Clear all" \
            "Back")

        case "$choice" in
            "Current repo/folder")
                # Add current directory to uploads
                local current_dir="$(safe_cwd)"
                MODE_UPLOADS+=("$current_dir")
                success "Added current directory: $current_dir"
                ;;
            "Browse files")
                # Storage location selection
                local storage_choice
                storage_choice=$(ui_choose "Select Storage Location" \
                    "Internal Storage ($HOME)" \
                    "External Storage (SD Card)" \
                    "Current Directory (.)" \
                    "Back")

                case "$storage_choice" in
                    "Internal Storage"*)
                        menu_file_browser "$HOME"
                        ;;
                    "External Storage"*)
                        # Try common Android/Termux external storage paths
                        local ext_path=""
                        if [[ -d "$HOME/storage/shared" ]]; then
                            ext_path="$HOME/storage/shared"
                        elif [[ -d "/storage/emulated/0" ]]; then
                            ext_path="/storage/emulated/0"
                        elif [[ -d "/sdcard" ]]; then
                            ext_path="/sdcard"
                        else
                            warn "Auto-detection failed. Common paths not found."
                            local custom_path
                            custom_path=$(ui_input "Enter external storage path (or leave empty to cancel):")
                            if [[ -n "$custom_path" ]]; then
                                if [[ -d "$custom_path" ]]; then
                                    ext_path="$custom_path"
                                else
                                    err "Directory not found: $custom_path"
                                fi
                            fi
                        fi
                        [[ -n "$ext_path" ]] && menu_file_browser "$ext_path"
                        ;;
                    "Current Directory"*)
                        menu_file_browser "."
                        ;;
                    "Back"|"")
                        # Do nothing, return to menu
                        ;;
                esac
                ;;
            "Browse outputs")
                menu_outputs_browser
                ;;
            "Type path manually")
                local items
                items=$(ui_input "Enter file/directory paths (space-separated):")
                if [[ -n "$items" ]]; then
                    local added=0
                    for item in $items; do
                        if [[ -e "$item" ]]; then
                            MODE_UPLOADS+=("$item")
                            ((added++))
                        else
                            warn "Not found: $item"
                        fi
                    done
                    [[ $added -gt 0 ]] && success "Added $added item(s)"
                fi
                ;;
            "From URL")
                menu_url_input "upload"
                ;;
            "List uploads")
                if [[ ${#MODE_UPLOADS[@]} -gt 0 ]]; then
                    echo ""
                    msg "Uploaded files:"
                    for item in "${MODE_UPLOADS[@]}"; do
                        if [[ -f "$item" ]]; then
                            local size=$(stat -f%z "$item" 2>/dev/null || stat -c%s "$item" 2>/dev/null || echo 0)
                            local size_kb=$((size / 1024))
                            echo "  - $item (${size_kb} KB)"
                        elif [[ -d "$item" ]]; then
                            local count=$(find "$item" -type f 2>/dev/null | wc -l | tr -d ' ')
                            echo "  - $item/ ($count files)"
                        fi
                    done
                    echo ""
                    ui_confirm "Press enter to continue..."
                else
                    info "No files uploaded yet"
                fi
                ;;
            "Clear all")
                if ui_confirm "Clear all uploaded files?" "no"; then
                    MODE_UPLOADS=()
                    success "Cleared all uploads"
                fi
                ;;
            "Back"|"")
                return 0
                ;;
        esac
    done
}

# Check menu - verification configuration
menu_check() {
    while true; do
        local choice
        choice=$(ui_choose "Check/Verification" \
            "Choose check model" \
            "Use auto (different from main)" \
            "Add custom instructions" \
            "Disable check" \
            "Back")

        case "$choice" in
            "Choose check model")
                menu_check_model && return 0
                ;;
            "Use auto"*)
                MODE_CHECK_PROVIDER="auto"
                MODE_CHECK_MODEL="auto"
                success "Auto-check enabled"
                return 0
                ;;
            "Add custom instructions")
                local instruct
                instruct=$(ui_input "Check instructions:" "$MODE_CHECK_INSTRUCT")
                if [[ -n "$instruct" ]]; then
                    MODE_CHECK_INSTRUCT="$instruct"
                    success "Custom instructions set"
                fi
                ;;
            "Disable check")
                MODE_CHECK_PROVIDER=""
                MODE_CHECK_MODEL=""
                MODE_CHECK_INSTRUCT=""
                success "Check/verification disabled"
                return 0
                ;;
            "Back"|"")
                return 0
                ;;
        esac
    done
}

# Check model selection submenu
menu_check_model() {
    while true; do
        local provider
        provider=$(ui_choose "Select Check Provider" \
            "gemini" \
            "claude" \
            "openai" \
            "groq" \
            "xai" \
            "ollama" \
            "Back")

        case "$provider" in
            "Back"|"")
                return 1
                ;;
            *)
                menu_check_model_specific "$provider" && return 0
                ;;
        esac
    done
}

# Check model specific selection
menu_check_model_specific() {
    local provider="$1"

    while true; do
        local available
        available=$(get_available_models "$provider")

        local model
        model=$(ui_choose "Select Check Model for $provider" $available "Back")

        case "$model" in
            "Back"|"")
                return 1
                ;;
            *)
                MODE_CHECK_PROVIDER="$provider"
                MODE_CHECK_MODEL="$model"
                success "Check model set to: $provider $model"
                return 0
                ;;
        esac
    done
}

# Status menu - display current configuration
menu_status() {
    clear 2>/dev/null || true
    ui_header "$MODE_CURRENT Mode Status"

    echo "Instructions:"
    if [[ -n "$MODE_PROMPT" ]]; then
        echo "  Type: Text (${#MODE_PROMPT} chars)"
        echo "  Preview: ${MODE_PROMPT:0:60}..."
    elif [[ -n "$MODE_INSTRUCT_FILE" ]]; then
        echo "  Type: File"
        echo "  File: $MODE_INSTRUCT_FILE"
    else
        echo "  $(ui_style '(not set)' 'yellow')"
    fi
    echo ""

    echo "Model:"
    echo "  Provider: $MODE_MODEL_PROVIDER"
    echo "  Model: $MODE_MODEL_NAME"
    echo ""

    echo "Context/Uploads:"
    if [[ ${#MODE_UPLOADS[@]} -gt 0 ]]; then
        for item in "${MODE_UPLOADS[@]}"; do
            echo "  - $item"
        done
    else
        echo "  $(ui_style '(none)' 'dim')"
    fi
    echo ""

    echo "Check/Verify:"
    if [[ -n "$MODE_CHECK_PROVIDER" ]]; then
        if [[ "$MODE_CHECK_PROVIDER" == "auto" ]]; then
            echo "  Mode: Auto (cross-provider)"
        else
            echo "  Provider: $MODE_CHECK_PROVIDER"
            echo "  Model: $MODE_CHECK_MODEL"
        fi
        [[ -n "$MODE_CHECK_INSTRUCT" ]] && echo "  Custom instructions: ${MODE_CHECK_INSTRUCT:0:50}..."
    else
        echo "  $(ui_style '(not configured)' 'dim')"
    fi
    echo ""

    ui_confirm "Press enter to continue..."
}

# File browser for uploads
menu_file_browser() {
    local current_dir="${1:-.}"

    while true; do
        # Get list of files and directories
        local items=()

        # Add parent directory option if not at root
        if [[ "$current_dir" != "/" ]]; then
            items+=(".. (parent directory)")
        fi

        # Add directories first
        while IFS= read -r dir; do
            [[ -z "$dir" ]] && continue
            items+=("📁 $(basename "$dir")/")
        done < <(find "$current_dir" -maxdepth 1 -type d ! -path "$current_dir" 2>/dev/null | sort)

        # Add files
        while IFS= read -r file; do
            [[ -z "$file" ]] && continue
            items+=("📄 $(basename "$file")")
        done < <(find "$current_dir" -maxdepth 1 -type f 2>/dev/null | sort)

        items+=("✓ Select current directory")
        items+=("Back")

        local choice
        choice=$(ui_choose "Browse: $current_dir" "${items[@]}")

        case "$choice" in
            ".. (parent directory)")
                current_dir="$(dirname "$current_dir")"
                ;;
            "📁 "*)
                local dirname="${choice#📁 }"
                dirname="${dirname%/}"
                current_dir="$current_dir/$dirname"
                ;;
            "📄 "*)
                local filename="${choice#📄 }"
                MODE_UPLOADS+=("$current_dir/$filename")
                success "Added: $current_dir/$filename"
                return 0
                ;;
            "✓ Select current directory")
                MODE_UPLOADS+=("$current_dir")
                success "Added directory: $current_dir"
                return 0
                ;;
            "Back"|"")
                return 0
                ;;
        esac
    done
}

# Outputs browser for uploads
menu_outputs_browser() {
    local workspace output_dir
    workspace="$(get_workspace)"
    output_dir="$workspace/outputs"

    if [[ ! -d "$output_dir" ]]; then
        err "No outputs directory found"
        return 1
    fi

    # Get list of output files sorted by modification time (newest first)
    local files=()
    while IFS= read -r file; do
        [[ -z "$file" ]] && continue
        local basename=$(basename "$file")
        local timestamp=$(stat -f%Sm -t "%Y-%m-%d %H:%M" "$file" 2>/dev/null || stat -c%y "$file" 2>/dev/null | cut -d'.' -f1)
        files+=("$basename ($timestamp)")
    done < <(find "$output_dir" -name "*.md" ! -name "*.feedback.md" ! -name "*.iter*.md" -type f -printf "%T@ %p\n" 2>/dev/null | sort -rn | cut -d' ' -f2- || find "$output_dir" -name "*.md" ! -name "*.feedback.md" ! -name "*.iter*.md" -type f 2>/dev/null | sort -r)

    if [[ ${#files[@]} -eq 0 ]]; then
        info "No output files found"
        return 0
    fi

    files+=("Back")

    while true; do
        local choice
        choice=$(ui_choose "Select Output to Add" "${files[@]}")

        case "$choice" in
            "Back"|"")
                return 0
                ;;
            *)
                # Extract filename from choice (remove timestamp)
                local filename="${choice%% (*}"
                local filepath="$output_dir/$filename"

                if [[ -f "$filepath" ]]; then
                    MODE_UPLOADS+=("$filepath")
                    success "Added output: $filename"
                    return 0
                fi
                ;;
        esac
    done
}

# View output browser
menu_view_outputs() {
    local workspace output_dir
    workspace="$(get_workspace)"
    output_dir="$workspace/outputs"

    if [[ ! -d "$output_dir" ]]; then
        err "No outputs directory found"
        return 1
    fi

    # Get list of output files sorted by modification time (newest first)
    local files=()
    while IFS= read -r file; do
        [[ -z "$file" ]] && continue
        local basename=$(basename "$file")
        local timestamp=$(stat -f%Sm -t "%Y-%m-%d %H:%M" "$file" 2>/dev/null || stat -c%y "$file" 2>/dev/null | cut -d'.' -f1)
        files+=("$basename ($timestamp)")
    done < <(find "$output_dir" -name "*.md" ! -name "*.feedback.md" ! -name "*.iter*.md" -type f -printf "%T@ %p\n" 2>/dev/null | sort -rn | cut -d' ' -f2- || find "$output_dir" -name "*.md" ! -name "*.feedback.md" ! -name "*.iter*.md" -type f 2>/dev/null | sort -r)

    if [[ ${#files[@]} -eq 0 ]]; then
        info "No output files found"
        return 0
    fi

    files+=("Back")

    while true; do
        local choice
        choice=$(ui_choose "View Outputs" "${files[@]}")

        case "$choice" in
            "Back"|"")
                return 0
                ;;
            *)
                # Extract filename from choice (remove timestamp)
                local filename="${choice%% (*}"
                local filepath="$output_dir/$filename"

                if [[ -f "$filepath" ]]; then
                    clear 2>/dev/null || true
                    ui_header "Output: $filename"
                    echo ""

                    display_code_file "$filepath"

                    echo ""
                    echo "File location: $filepath"

                    # Calculate and display total cost
                    local workspace logs_dir usage_log
                    workspace="$(get_workspace)"
                    logs_dir="$workspace/logs"
                    usage_log="$logs_dir/usage.jsonl"

                    if [[ -f "$usage_log" ]]; then
                        local total_cost=0
                        while IFS= read -r line; do
                            local cost=$(echo "$line" | jq -r '.cost // 0' 2>/dev/null)
                            total_cost=$(awk "BEGIN {printf \"%.6f\", $total_cost + $cost}")
                        done < "$usage_log"
                        echo "Total cost (all operations): \$${total_cost}"
                    fi
                    echo ""

                    # Add clipboard option if available
                    if has_clipboard; then
                        if ui_confirm "Copy to clipboard?" "no"; then
                            if copy_to_clipboard "$(cat "$filepath")"; then
                                success "Output copied to clipboard!"
                            else
                                err "Failed to copy to clipboard"
                            fi
                        fi
                    fi

                    ui_confirm "Press enter to continue..."
                fi
                ;;
        esac
    done
}

# ============================================================================
# GENERATE -> VERIFY -> REFINE
# ============================================================================

# Pick the reviewer for "auto": the other one of Gemini/Claude when it has a
# key, otherwise the generator's own provider.
resolve_auto_verifier() {
    local gen_provider="$1" candidate
    case "$gen_provider" in
        gemini) candidate="claude" ;;
        *) candidate="gemini" ;;
    esac
    if [[ -n "$gen_provider" ]] && ! has_api_key "$candidate"; then
        candidate="$gen_provider"
    fi
    echo "$candidate"
}

# Set the reviewer from "none", "auto", "provider", "provider:auto" or
# "provider:model" (the form used by headless callers)
set_verifier_from_spec() {
    local spec="$1" provider model
    MODE_CHECK_PROVIDER=""
    MODE_CHECK_MODEL=""

    case "$spec" in
        ""|none) return 0 ;;
        auto) provider="auto"; model="auto" ;;
        *:*) provider="${spec%%:*}"; model="${spec#*:}" ;;
        *) provider="$spec"; model="auto" ;;
    esac

    case "$provider" in
        auto|gemini|claude|openai|groq|xai|ollama) ;;
        *)
            warn "Unknown verifier '$spec' - verification is off for this run"
            return 0
            ;;
    esac

    MODE_CHECK_PROVIDER="$provider"
    MODE_CHECK_MODEL="$model"
}

# Review prompt. $1 = task, $2 = draft, $3 = custom review instructions
build_verify_prompt() {
    local task="$1" draft="$2"
    local instructions="${3:-Review the following code for quality, security, and best practices:}"

    printf '%s\n\n=== ORIGINAL TASK ===\n%s\n\n=== GENERATED CODE ===\n%s\n\n=== INSTRUCTIONS ===\n%s\n%s\n' \
        "$instructions" "$task" "$draft" \
        "Provide specific, actionable feedback." \
        'End your answer with one line, exactly "VERDICT: PASS" if the result can be used as it is, or "VERDICT: FAIL" if it needs changes.'
}

# The reviewer's verdict: the last line that is only "VERDICT: PASS" or
# "VERDICT: FAIL". No such line counts as FAIL.
verdict_of() {
    local line
    line=$(printf '%s\n' "$1" |
        sed -e 's/[*_`#>]//g' -e 's/^[[:space:]-]*//' -e 's/[[:space:]]*$//' |
        grep -iE '^VERDICT:[[:space:]]*(PASS|FAIL)[.!]?$' | tail -n 1)

    case "$line" in
        *[Pp][Aa][Ss][Ss]*) echo "PASS" ;;
        *) echo "FAIL" ;;
    esac
}

# $1 = task, $2 = previous draft, $3 = reviewer feedback
build_revision_prompt() {
    printf '%s\n\n=== YOUR PREVIOUS DRAFT ===\n%s\n\n=== REVIEWER FEEDBACK ===\n%s\n\n=== INSTRUCTIONS ===\n%s\n' \
        "$1" "$2" "$3" \
        "Fix the problems the reviewer found. Return the complete corrected output, not a diff."
}

# Cut-off answers: truncation_reset starts watching, truncation_seen tells
# whether a call since then stopped at the token limit
truncation_reset() {
    [[ -z "${AIWB_TRUNCATION_FILE:-}" ]] && AIWB_TRUNCATION_FILE="$(aiwb_mktemp)"
    export AIWB_TRUNCATION_FILE
    : > "$AIWB_TRUNCATION_FILE"
}

truncation_seen() {
    [[ -n "${AIWB_TRUNCATION_FILE:-}" && -s "$AIWB_TRUNCATION_FILE" ]]
}

# The sidecar "<output>.truncated" exists exactly when the output is incomplete
mark_truncation() {
    if [[ "$2" == "true" ]]; then
        printf 'TRUNCATED\n' > "$1.truncated"
    else
        rm -f "$1.truncated"
    fi
}

# True when another call of about $1 seconds still fits before the headless
# deadline. Always true without a deadline (interactive use).
refine_time_left() {
    [[ -z "${AIWB_DEADLINE:-}" ]] && return 0
    (( SECONDS + $1 < AIWB_DEADLINE ))
}

# Running total: previous total + the cost of one prompt/answer pair
refine_add_cost() {
    local total="$1" provider="$2" model="$3" cost
    cost=$(calculate_cost "$provider" "$model" "$(estimate_tokens "$4")" "$(estimate_tokens "$5")")
    awk "BEGIN {printf \"%.6f\", $total + ${cost:-0}}"
}

# Review the draft held in a file and rewrite it until the reviewer passes it
# or the rounds are used up. The file always holds the newest complete draft.
# Writes <name>.iterN.md, <name>.iterN.feedback.md and <name>.feedback.md.
#
# Usage: refine_loop TASK OUTPUT_FILE GEN_PROVIDER GEN_MODEL CHECK_PROVIDER \
#                    CHECK_MODEL ROUNDS CHECK_INSTRUCTIONS [IMAGE...]
# Sets: REFINE_VERDICT (PASS|FAIL|NONE), REFINE_REVIEWS, REFINE_REVISIONS,
#       REFINE_GEN_COST, REFINE_CHECK_COST
# Returns 130 when an interactive user interrupts, otherwise 0: a failed review
# or revision keeps the draft that is already there.
refine_loop() {
    local task="$1" output_file="$2" gen_provider="$3" gen_model="$4"
    local check_provider="$5" check_model="$6" rounds="$7" instructions="$8"
    shift 8
    local images=()
    local image
    for image in "$@"; do
        [[ -n "$image" ]] && images+=("$image")
    done

    local stem="${output_file%.md}"
    local draft feedback review_prompt revision_prompt revised rc round started
    local gen_secs="${MODE_LAST_GEN_SECONDS:-0}"
    local check_secs=$(( ${MODE_LAST_GEN_SECONDS:-0} / 2 ))
    local unreviewed=false

    REFINE_VERDICT="NONE"
    REFINE_REVIEWS=0
    REFINE_REVISIONS=0
    REFINE_GEN_COST="0"
    REFINE_CHECK_COST="0"

    draft=$(cat "$output_file")

    for ((round = 1; round <= rounds; round++)); do
        if ! refine_time_left "$check_secs"; then
            warn "Not enough time left for another review - keeping the current draft"
            break
        fi

        printf '%s\n' "$draft" > "${stem}.iter${round}.md"
        review_prompt=$(build_verify_prompt "$task" "$draft" "$instructions")

        echo ""
        msg "Running verification $round/$rounds with $check_provider ($check_model)..."
        started=$SECONDS
        feedback=$(call_api "$review_prompt" "$check_provider" "$check_model")
        rc=$?
        check_secs=$(( SECONDS - started ))

        if [[ $rc -eq $AIWB_EXIT_SIGINT && "${AIWB_HEADLESS:-0}" != "1" ]]; then
            return 130
        fi
        if [[ $rc -ne 0 || -z "$feedback" ]]; then
            warn "Verification failed (exit $rc) - generator output preserved"
            break
        fi

        REFINE_REVIEWS=$round
        unreviewed=false
        printf '%s\n' "$feedback" > "${stem}.iter${round}.feedback.md"
        printf '%s\n' "$feedback" > "${stem}.feedback.md"
        REFINE_CHECK_COST=$(refine_add_cost "$REFINE_CHECK_COST" "$check_provider" "$check_model" "$review_prompt" "$feedback")
        track_usage "$check_provider" "$check_model" "$review_prompt" "$feedback"

        echo ""
        ui_info_box "VERIFICATION FEEDBACK ($round/$rounds)" "info"
        echo ""
        echo "$feedback"
        echo ""
        success "Feedback saved to: ${stem}.feedback.md"

        REFINE_VERDICT=$(verdict_of "$feedback")
        if [[ "$REFINE_VERDICT" == "PASS" ]]; then
            success "Verdict: PASS"
            break
        fi

        if [[ -z "$gen_provider" || -z "$gen_model" ]]; then
            warn "Verdict: FAIL - no generator model is configured, so the draft is not revised"
            break
        fi
        if ! refine_time_left "$gen_secs"; then
            warn "Verdict: FAIL - not enough time left for a revision, keeping the current draft"
            break
        fi

        msg "Verdict: FAIL - revising with $gen_provider ($gen_model)..."
        revision_prompt=$(build_revision_prompt "$task" "$draft" "$feedback")
        truncation_reset
        started=$SECONDS
        if [[ ${#images[@]} -gt 0 ]]; then
            revised=$(call_api_with_images "$revision_prompt" "$gen_provider" "$gen_model" "" "${images[@]}")
        else
            revised=$(call_api "$revision_prompt" "$gen_provider" "$gen_model")
        fi
        rc=$?
        gen_secs=$(( SECONDS - started ))

        if [[ $rc -eq $AIWB_EXIT_SIGINT && "${AIWB_HEADLESS:-0}" != "1" ]]; then
            return 130
        fi
        if [[ $rc -ne 0 || -z "$revised" ]]; then
            warn "Revision failed (exit $rc) - keeping the current draft"
            break
        fi

        if truncation_seen && [[ ! -f "$output_file.truncated" ]]; then
            printf '%s\n' "$revised" > "${stem}.iter$((round + 1)).cut.md"
            warn "The revision was cut off - keeping the complete draft (cut revision: ${stem}.iter$((round + 1)).cut.md)"
            break
        fi

        draft="$revised"
        printf '%s\n' "$draft" > "$output_file"
        if truncation_seen; then
            mark_truncation "$output_file" true
        else
            mark_truncation "$output_file" false
        fi
        REFINE_REVISIONS=$((REFINE_REVISIONS + 1))
        unreviewed=true
        REFINE_GEN_COST=$(refine_add_cost "$REFINE_GEN_COST" "$gen_provider" "$gen_model" "$revision_prompt" "$revised")
        track_usage "$gen_provider" "$gen_model" "$revision_prompt" "$revised"
        success "Revised output saved to: $output_file"
    done

    echo ""
    msg "Verify and refine: $REFINE_REVIEWS review(s), $REFINE_REVISIONS revision(s), last verdict: $REFINE_VERDICT"
    if [[ "$unreviewed" == "true" ]]; then
        info "The last revision was not reviewed again"
    fi
    return 0
}

# Run mode execution
mode_run() {
    # Validate required fields
    if [[ -z "$MODE_PROMPT" && -z "$MODE_INSTRUCT_FILE" ]]; then
        err "No instructions set. Use 'Prompt' or 'Instruct' first."
        return 1
    fi

    # Build base prompt
    local base_prompt=""
    if [[ -n "$MODE_INSTRUCT_FILE" ]]; then
        base_prompt=$(cat "$MODE_INSTRUCT_FILE")
    else
        base_prompt="$MODE_PROMPT"
    fi

    # Build final prompt with all context using centralized function
    local final_prompt
    final_prompt=$(build_prompt_with_context "$base_prompt" "true")

    # Get context images for vision models
    local context_images=()
    if [[ ${#MODE_UPLOADS[@]} -gt 0 ]]; then
        while IFS= read -r img; do
            [[ -n "$img" ]] && context_images+=("$img")
        done < <(get_context_images)
    fi

    # Estimate cost
    ui_header "Cost Estimation"

    local input_tokens
    input_tokens=$(estimate_tokens "$final_prompt")
    local output_tokens=$((input_tokens * 2))  # Rough estimate

    local gen_cost
    local swarm_cost="0"

    # Check if swarm mode is enabled
    if [[ "$SWARM_ENABLED" = "true" ]]; then
        swarm_display_cost "$final_prompt" "$SWARM_STRATEGY"
        echo ""
        swarm_cost=$(swarm_estimate_cost "$final_prompt" "$SWARM_STRATEGY")

        # If swarm returns 0, it means context is too small, use standard mode
        if [[ "$swarm_cost" = "0" || "$swarm_cost" = "0.0000" ]]; then
            # Validate that model is configured for fallback
            if [[ -z "$MODE_MODEL_PROVIDER" || -z "$MODE_MODEL_NAME" ]]; then
                echo ""
                err "Swarm mode requires fallback, but no standard model is configured"
                err "Please configure a model in the 'Model' menu"
                return 1
            fi
            gen_cost=$(calculate_cost "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME" "$input_tokens" "$output_tokens")
            echo "Standard Generation (context too small for swarm):"
            echo "  Provider: $MODE_MODEL_PROVIDER ($MODE_MODEL_NAME)"
            echo "  Input tokens: $input_tokens"
            echo "  Output tokens (est): $output_tokens"
            echo "  Estimated cost: \$${gen_cost}"
            echo ""
        else
            gen_cost="$swarm_cost"
        fi
    else
        # Validate that model is configured
        if [[ -z "$MODE_MODEL_PROVIDER" || -z "$MODE_MODEL_NAME" ]]; then
            echo ""
            err "No model configured"
            err "Please configure a model in the 'Model' menu"
            return 1
        fi
        gen_cost=$(calculate_cost "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME" "$input_tokens" "$output_tokens")
        echo "Generation:"
        echo "  Provider: $MODE_MODEL_PROVIDER ($MODE_MODEL_NAME)"
        echo "  Input tokens: $input_tokens"
        echo "  Output tokens (est): $output_tokens"
        echo "  Estimated cost: \$${gen_cost}"
        echo ""
    fi

    local check_cost="0"
    local revise_cost="0"
    local rounds="${MODE_ITERATIONS:-$MODE_ITERATIONS_DEFAULT}"
    local check_provider="" check_model=""
    if [[ -n "$MODE_CHECK_PROVIDER" && "$rounds" -gt 0 ]]; then
        check_provider="$MODE_CHECK_PROVIDER"
        check_model="$MODE_CHECK_MODEL"

        if [[ "$check_provider" == "auto" ]]; then
            check_provider=$(resolve_auto_verifier "$MODE_MODEL_PROVIDER")
            check_model="auto"
        fi
        if [[ -z "$check_model" || "$check_model" == "auto" ]]; then
            check_model=$(get_default_model "$check_provider")
        fi

        local check_input=$((output_tokens + input_tokens))
        local check_output=$((output_tokens / 4))
        check_cost=$(calculate_cost "$check_provider" "$check_model" "$check_input" "$check_output")
        revise_cost=$(calculate_cost "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME" "$((check_input + check_output))" "$output_tokens")

        echo "Verification and refinement:"
        echo "  Provider: $check_provider ($check_model)"
        echo "  Rounds: up to $rounds (stops at the first PASS)"
        echo "  Estimated cost per review: \$${check_cost}"
        echo "  Estimated cost per revision: \$${revise_cost}"
        echo ""
    else
        rounds=0
    fi

    local total_cost=$(awk "BEGIN {printf \"%.4f\", $gen_cost + ($rounds > 0 ? $check_cost : 0)}")
    local max_cost=$(awk "BEGIN {printf \"%.4f\", $gen_cost + $rounds * ($check_cost + $revise_cost)}")
    echo "Total estimated cost: \$${total_cost}"
    if [[ "$rounds" -gt 0 ]]; then
        echo "Highest estimate (every round fails the review): \$${max_cost}"
    fi
    echo ""

    # In headless mode skip the interactive confirmation
    if [[ "${AIWB_HEADLESS:-0}" != "1" ]]; then
        if ! ui_confirm "Proceed with execution?" "yes"; then
            msg "Cancelled"
            return 0
        fi
    fi

    # Execute generation
    echo ""

    local output
    local gen_exit=0
    local gen_started=$SECONDS
    MODE_LAST_OUTPUT_FILE=""
    truncation_reset

    # Check if swarm mode should be used
    if [[ "$SWARM_ENABLED" = "true" ]]; then
        echo "DEBUG: SWARM_ENABLED=true, calling swarm_execute..." >&2
        echo "DEBUG: final_prompt length=${#final_prompt}, MODE_CURRENT=$MODE_CURRENT" >&2

        # Check if swarm_execute function exists
        if ! type swarm_execute &>/dev/null; then
            echo "ERROR: swarm_execute function not found!" >&2
            echo "DEBUG: AIWB_LIB_SWARM_LOADED=${AIWB_LIB_SWARM_LOADED:-not set}" >&2
            return 1
        fi
        echo "DEBUG: swarm_execute function found" >&2

        # Try swarm execution
        output=$(swarm_execute "$final_prompt" "$MODE_CURRENT")
        gen_exit=$?

        echo "DEBUG: swarm_execute returned with exit code: $gen_exit" >&2
        echo "DEBUG: output length: ${#output}" >&2

        # If swarm returns non-zero, fall back to standard mode
        if [[ $gen_exit -ne 0 ]]; then
            warn "Swarm execution failed or not applicable, falling back to standard mode"

            # Validate that model is configured for fallback
            if [[ -z "$MODE_MODEL_PROVIDER" || -z "$MODE_MODEL_NAME" ]]; then
                err "Cannot fall back to standard mode: No model configured"
                err "Please configure a model in the 'Model' menu before running"
                return 1
            fi

            msg "Generating with $MODE_MODEL_PROVIDER ($MODE_MODEL_NAME)..."
            ui_blink "Generating response..."

            if [[ ${#context_images[@]} -gt 0 ]]; then
                output=$(call_api_with_images "$final_prompt" "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME" "" "${context_images[@]}")
            else
                output=$(call_api "$final_prompt" "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME")
            fi
            gen_exit=$?
            ui_clear_line
        fi
    else
        # Standard mode execution
        # Validate that model is configured
        if [[ -z "$MODE_MODEL_PROVIDER" || -z "$MODE_MODEL_NAME" ]]; then
            err "No model configured"
            err "Please configure a model in the 'Model' menu before running"
            return 1
        fi

        msg "Generating with $MODE_MODEL_PROVIDER ($MODE_MODEL_NAME)..."
        ui_blink "Generating response..."

        if [[ ${#context_images[@]} -gt 0 ]]; then
            output=$(call_api_with_images "$final_prompt" "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME" "" "${context_images[@]}")
        else
            output=$(call_api "$final_prompt" "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME")
        fi
        gen_exit=$?
        ui_clear_line
    fi

    echo ""

    # Check if interrupted
    if [[ $gen_exit -eq $AIWB_EXIT_SIGINT ]]; then
        echo ""
        return 130
    fi

    if [[ $gen_exit -ne 0 ]]; then
        err "Generation failed"
        return 1
    fi

    # Save output
    local workspace output_dir
    workspace="$(get_workspace)"
    output_dir="$workspace/outputs"
    ensure_dir "$output_dir"

    # Create filename with model information
    local model_slug="${MODE_MODEL_PROVIDER}_${MODE_MODEL_NAME}"
    # Replace spaces and special characters with underscores
    model_slug=$(echo "$model_slug" | tr ' /' '_' | tr -cd '[:alnum:]_-')
    local output_file="$output_dir/${MODE_CURRENT}_${model_slug}_$(date +%Y%m%d_%H%M%S).md"
    echo "$output" > "$output_file"
    MODE_LAST_OUTPUT_FILE="$output_file"
    MODE_LAST_GEN_SECONDS=$((SECONDS - gen_started))

    success "Output saved to: $output_file"
    if truncation_seen; then
        mark_truncation "$output_file" true
        warn "This output is incomplete (marker: $output_file.truncated)"
    fi

    # Show preview
    echo ""
    echo "${CYAN}${BOLD}Preview:${RESET}"
    display_code_content "$(echo "$output" | head -"$AIWB_CONTEXT_FILE_PREVIEW_LINES")" "markdown"
    if [[ $(echo "$output" | wc -l) -gt "$AIWB_CONTEXT_FILE_PREVIEW_LINES" ]]; then
        echo "... (see file for full output)"
    fi
    echo ""

    # Track actual cost
    local actual_input=$(estimate_tokens "$final_prompt")
    local actual_output=$(estimate_tokens "$output")
    local actual_gen_cost=$(calculate_cost "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME" "$actual_input" "$actual_output")
    track_usage "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME" "$final_prompt" "$output"

    # Verify and refine when a reviewer is configured
    local actual_check_cost="0"
    if [[ "$rounds" -gt 0 ]]; then
        refine_loop "$final_prompt" "$output_file" "$MODE_MODEL_PROVIDER" "$MODE_MODEL_NAME" \
            "$check_provider" "$check_model" "$rounds" "$MODE_CHECK_INSTRUCT" "${context_images[@]}" || return $?
        actual_check_cost="$REFINE_CHECK_COST"
        actual_gen_cost=$(awk "BEGIN {printf \"%.6f\", $actual_gen_cost + $REFINE_GEN_COST}")
    fi

    # Show actual costs
    echo ""
    ui_header "Actual Costs"
    echo "Generation: \$${actual_gen_cost}"
    [[ "$actual_check_cost" != "0" ]] && echo "Verification: \$${actual_check_cost}"
    local actual_total=$(awk "BEGIN {printf \"%.4f\", $actual_gen_cost + $actual_check_cost}")
    echo "Total: \$${actual_total}"
    echo ""

    success "Done!"
    echo ""

    # In headless mode skip the interactive "what's next?" menu entirely
    if [[ "${AIWB_HEADLESS:-0}" == "1" ]]; then
        return 0
    fi

    # What's next menu
    while true; do
        local choice
        local menu_options=("View output" "Copy output to clipboard" "View all outputs" "Run again" "Back to mode menu")

        # Remove clipboard option if not available
        if ! has_clipboard; then
            menu_options=("View output" "View all outputs" "Run again" "Back to mode menu")
        fi

        choice=$(ui_choose "What's next?" "${menu_options[@]}")

        case "$choice" in
            "View output")
                clear 2>/dev/null || true
                ui_header "Generated Output"
                echo ""

                display_code_file "$output_file"

                echo ""
                echo "File location: $output_file"
                echo ""
                ui_confirm "Press enter to continue..."
                ;;
            "Copy output to clipboard")
                if copy_to_clipboard "$(cat "$output_file")"; then
                    success "Output copied to clipboard!"
                else
                    err "Failed to copy to clipboard"
                fi
                ;;
            "View all outputs")
                menu_view_outputs
                ;;
            "Run again")
                mode_run
                return $?
                ;;
            "Back to mode menu"|"")
                return 0
                ;;
        esac
    done
}

# ============================================================================
# MODE MENU LOOP
# ============================================================================

# Main mode menu loop
mode_loop() {
    local mode="$1"
    init_mode "$mode"

    local mode_upper=$(echo "$mode" | tr '[:lower:]' '[:upper:]')

    while true; do
        # Build menu with current state
        local instr_display=$(get_instruction_display)
        local model_display=$(get_model_display)
        local uploads_display=$(get_uploads_display)
        local check_display=$(get_check_display)
        local swarm_display=$(get_swarm_display)

        local choice
        choice=$(ui_choose "$mode_upper Mode" \
            "Prompt (text)" \
            "Instruct (file)" \
            "Model: $model_display" \
            "Context/Uploads: $uploads_display" \
            "Check: $check_display" \
            "Swarm: $swarm_display" \
            "Status" \
            "Run" \
            "View outputs" \
            "Back")

        case "$choice" in
            "Prompt (text)")
                menu_prompt
                ;;
            "Instruct (file)")
                menu_instruct
                ;;
            "Model:"*)
                menu_model
                ;;
            "Context/Uploads:"*)
                menu_uploads
                ;;
            "Check:"*)
                menu_check
                ;;
            "Swarm:"*)
                menu_swarm
                ;;
            "Status")
                menu_status
                ;;
            "Run")
                mode_run
                local run_exit=$?
                # If interrupted, exit mode loop
                if [[ $run_exit -eq $AIWB_EXIT_SIGINT ]]; then
                    return 130
                fi
                ;;
            "View outputs")
                menu_view_outputs
                ;;
            "Back"|"")
                return 0
                ;;
        esac
    done
}

# Export functions
export -f init_mode reset_mode mode_loop
export -f menu_prompt menu_instruct menu_model menu_uploads menu_check menu_swarm menu_status mode_run
export -f menu_model_provider menu_model_specific
export -f menu_check_model menu_check_model_specific
export -f menu_file_browser menu_outputs_browser menu_view_outputs menu_url_input
export -f get_instruction_display get_model_display get_uploads_display get_check_display get_swarm_display
export -f build_prompt_with_context get_context_images clear_all_mode_state
export -f resolve_auto_verifier set_verifier_from_spec build_verify_prompt verdict_of
export -f build_revision_prompt refine_time_left refine_add_cost refine_loop
export -f truncation_reset truncation_seen mark_truncation
