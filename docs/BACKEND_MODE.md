# AIWB headless (backend) mode

Run AIWB from another program (a bot such as Clide, a script, CI) with no menus,
prompts or keypresses. This document came from the AIWB_Backend fork and now
describes what AIworkbench itself does.

## Install for headless use

gum (the TUI) is not needed:

```bash
curl -fsSL https://raw.githubusercontent.com/juanitto-maker/AIworkbench/main/install.sh | bash -s -- --headless
# or: AIWB_HEADLESS=1 bash install.sh
```

Required at run time: `bash` 4 or newer, `jq`, `curl`.

## Usage

```bash
aiwb headless \
  --mode make \
  --prompt "Write a POSIX sh script that prints the date" \
  --model gemini:gemini-2.5-flash \
  --verifier auto \
  --output result.md
```

`aiwb_headless` is a shorter wrapper for the same command.

### Flags

| Flag | Meaning |
|------|---------|
| `--mode make\|tweak\|debug` | Required. |
| `--prompt <text>` / `--instruct <file>` | The task. One of the two is required. |
| `--model <provider:name>` | Generator, e.g. `gemini:gemini-2.5-flash`, `ollama:llama3.2:latest`. Short names (`gemini:2.5-flash`) work too. |
| `--provider <name>` / `--model-name <name>` | The same in two halves; a missing half comes from the config. |
| `--verifier <spec>` | Reviewer: `auto`, `provider`, `provider:model` or `none`. Without it there is no review. |
| `--iterations <n>` | Most review rounds. Default 2, `0` turns the review off. |
| `--check-instruct <file>` | Extra instructions for the reviewer (text that is not a file is used as is). |
| `--context <path>[,<path>...]` | Files or directories to include. A missing or too large one is an error, before any call. |
| `--output <file>` | Where to copy the result. |
| `--timeout <seconds>` | Limit for the whole run. Default 300, or `AIWB_HEADLESS_TIMEOUT`. |

Every flag takes a value.

### Exit codes

| Code | Meaning |
|------|---------|
| `0` | Success. |
| `1` | Error: bad or missing argument, or generation failed. |
| `3` | Output written but **incomplete**: the model stopped at its output token limit. `<output>.truncated` is written next to it. |
| `124` | Timed out. Whatever output existed is still copied. |
| `130` | Interrupted. |

## Review and refine

With a reviewer, AIWB generates a draft, asks the reviewer for feedback ending in
`VERDICT: PASS` or `VERDICT: FAIL`, and on FAIL asks the generator for a complete
corrected version. It stops at the first PASS or after `--iterations` rounds.

- One run makes at most 1 + 2n calls (n = rounds): up to 3 generations and 2
  reviews by default.
- `auto` picks Claude to review Gemini when a Claude key is set, Gemini to review
  the others when a Gemini key is set, and otherwise the generator's provider.
- A failed review is not fatal: the current draft is kept and the run succeeds.
- The verdict does not change the exit code. The log ends with
  `last verdict: PASS|FAIL|NONE`.

Files, next to the output in `~/.aiwb/workspace/outputs/`:
`<name>.md` (final), `<name>.iterN.md` (each draft), `<name>.iterN.feedback.md`,
`<name>.feedback.md` (latest review), `<name>.iterN.cut.md` (a revision that was
cut off and therefore not used).

## Keys and models

Set keys as environment variables (`GEMINI_API_KEY`, `ANTHROPIC_API_KEY`,
`OPENAI_API_KEY`, `GROQ_API_KEY`, `XAI_API_KEY`) or save them with `aiwb keys`
(`~/.aiwb/.aiwb.env`, read as `KEY=VALUE` lines, never executed). The key file
wins over the environment.

Default models, menus, output limits and prices are in `lib/models.conf`. To
change a default without editing it, set `"claude_model"` (or `gemini_model`,
`openai_model`, `groq_model`, `xai_model`) in `~/.aiwb/config.json`.

## Clide

Clide's `aiwb_manager` skill installs AIWB from this repository and calls
`aiwb headless` with `--instruct`, `--model`, `--verifier`, `--context` and
`--output`. Check the exit code: `3` means the file is there but incomplete.

## CI example

```yaml
- name: Generate boilerplate
  run: |
    aiwb headless --mode make \
      --prompt "Create a Dockerfile for a Python 3.12 FastAPI app" \
      --model gemini:gemini-2.5-flash \
      --output Dockerfile --timeout 120
  env:
    GEMINI_API_KEY: ${{ secrets.GEMINI_API_KEY }}
```

## Single call, JSON in and out

For one answer with no pipeline and no review:

```bash
./backend-poc.sh '{"prompt":"Say hello","provider":"gemini"}'
# {"result":"..."}      errors: {"error":"..."} on stderr, exit 1
```

## Notes

- `aiwb headless` sets `AIWB_HEADLESS=1` itself. Setting that variable for any
  other `aiwb` command is ignored, so it cannot switch off the menus by accident.
- In headless mode, confirmations take their default answer and menus their
  first option.
