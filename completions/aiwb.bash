#!/usr/bin/env bash
# Bash completion for aiwb

_aiwb() {
    local cur prev opts commands
    COMPREPLY=()
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"

    # Main commands
    commands="chat generate estimate verify refine keys settings status history costs doctor security-audit help"

    # Global options
    opts="--provider --model --debug --version --help"

    # Complete based on context
    if [[ ${COMP_CWORD} -eq 1 ]]; then
        COMPREPLY=( $(compgen -W "${commands} ${opts}" -- ${cur}) )
        return 0
    fi

    # Complete based on previous word
    case "${prev}" in
        --provider)
            COMPREPLY=( $(compgen -W "gemini claude openai groq xai ollama" -- ${cur}) )
            return 0
            ;;
        --model)
            # Could query available models dynamically
            COMPREPLY=( $(compgen -W "gemini-2.5-flash gemini-2.5-flash-lite gemini-2.5-pro claude-haiku-4-5-20251001 claude-sonnet-4-5-20250929 claude-opus-4-1-20250805 gpt-4.1-mini gpt-4.1-2025-04-14 o3-mini o3 grok-4 grok-3 grok-code-fast-1 llama-4-scout llama-4-maverick" -- ${cur}) )
            return 0
            ;;
        generate|estimate|verify|refine)
            # Complete task names from workspace
            if [[ -d "$HOME/.aiwb/workspace/tasks" ]]; then
                local tasks=$(ls "$HOME/.aiwb/workspace/tasks" 2>/dev/null | sed 's/\.prompt\.md$//' | tr '\n' ' ')
                COMPREPLY=( $(compgen -W "${tasks}" -- ${cur}) )
            fi
            return 0
            ;;
    esac

    COMPREPLY=( $(compgen -W "${opts}" -- ${cur}) )
    return 0
}

complete -F _aiwb aiwb
