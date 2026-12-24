#!/usr/bin/env bats
# test_headless.bats - `aiwb headless` from the outside, offline: a fake curl
# stands in for the provider and records what would have been sent.

setup() {
    command -v timeout > /dev/null || skip "needs the timeout command"

    AIWB="${BATS_TEST_DIRNAME}/../aiwb"
    RUN_DIR="$BATS_TEST_TMPDIR"
    mkdir -p "$RUN_DIR/bin" "$RUN_DIR/home" "$RUN_DIR/sent"

    cat > "$RUN_DIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
out="" url="" data=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -d) data="$2"; shift 2 ;;
        http*) url="$1"; shift ;;
        *) shift ;;
    esac
done
n=$(($(cat "$SENT/count" 2>/dev/null || echo 0) + 1))
echo "$n" > "$SENT/count"
echo "${url%%\?*}" >> "$SENT/urls"
[[ "$data" == @* ]] && cp "${data#@}" "$SENT/body$n.json"
text="draft $n"
grep -q 'VERDICT: PASS' "$SENT/body$n.json" 2>/dev/null && text='fine\nVERDICT: PASS'
reason=STOP
grep -q 'cut me off' "$SENT/body$n.json" 2>/dev/null && reason=MAX_TOKENS
printf '{"candidates":[{"content":{"parts":[{"text":"%s"}]},"finishReason":"%s"}]}' "$text" "$reason" > "${out:-/dev/stdout}"
EOF
    chmod +x "$RUN_DIR/bin/curl"
}

# Run aiwb headless the way a bot does: clean environment, output captured
headless() {
    env -i PATH="$RUN_DIR/bin:$PATH" HOME="$RUN_DIR/home" SENT="$RUN_DIR/sent" \
        TERM=dumb GEMINI_API_KEY=not-a-real-key \
        timeout 60 bash "$AIWB" headless "$@" 2>&1 | cat
    return "${PIPESTATUS[0]}"
}

sent_count() { cat "$RUN_DIR/sent/count" 2>/dev/null || echo 0; }

@test "headless accepts provider:full-model-id" {
    run headless --mode make --prompt "say hi" --model gemini:gemini-2.5-flash \
        --output "$RUN_DIR/out.md"

    [ "$status" -eq 0 ]
    [ "$(cat "$RUN_DIR/out.md")" = "draft 1" ]
    [[ "$(cat "$RUN_DIR/sent/urls")" == *"/models/gemini-2.5-flash:generateContent"* ]]
}

@test "headless accepts provider:short-model-name" {
    run headless --mode make --prompt "say hi" --model gemini:2.5-flash \
        --output "$RUN_DIR/out.md"

    [ "$status" -eq 0 ]
    [[ "$(cat "$RUN_DIR/sent/urls")" == *"/models/gemini-2.5-flash:generateContent"* ]]
}

@test "headless --verifier auto reviews once and stops on PASS" {
    run headless --mode make --prompt "say hi" --model gemini:gemini-2.5-flash \
        --verifier auto --output "$RUN_DIR/out.md"

    [ "$status" -eq 0 ]
    [ "$(sent_count)" -eq 2 ]
    [ "$(cat "$RUN_DIR/out.md")" = "draft 1" ]
    [[ "$output" == *"last verdict: PASS"* ]]
}

@test "headless --iterations 0 skips the review" {
    run headless --mode make --prompt "say hi" --model gemini:gemini-2.5-flash \
        --verifier auto --iterations 0 --output "$RUN_DIR/out.md"

    [ "$status" -eq 0 ]
    [ "$(sent_count)" -eq 1 ]
}

@test "headless does not wait for its timeout when the output is captured" {
    local started=$SECONDS
    run headless --mode make --prompt "say hi" --model gemini:gemini-2.5-flash \
        --timeout 45 --output "$RUN_DIR/out.md"

    [ "$status" -eq 0 ]
    [ $((SECONDS - started)) -lt 30 ]
}

@test "headless exits 3 and marks an output that was cut off" {
    run headless --mode make --prompt "cut me off" --model gemini:gemini-2.5-flash \
        --output "$RUN_DIR/out.md"

    [ "$status" -eq 3 ]
    [ "$(cat "$RUN_DIR/out.md")" = "draft 1" ]
    [ "$(cat "$RUN_DIR/out.md.truncated")" = "TRUNCATED" ]
}

@test "headless sends the --context files, also as a comma-separated list" {
    echo "alpha-file-content" > "$RUN_DIR/a.txt"
    echo "beta-file-content" > "$RUN_DIR/b.txt"

    run headless --mode make --prompt "say hi" --model gemini:gemini-2.5-flash \
        --context "$RUN_DIR/a.txt, $RUN_DIR/b.txt" --output "$RUN_DIR/out.md"

    [ "$status" -eq 0 ]
    grep -q "alpha-file-content" "$RUN_DIR/sent/body1.json"
    grep -q "beta-file-content" "$RUN_DIR/sent/body1.json"
}

@test "headless fails before any call when a context path is missing" {
    run headless --mode make --prompt "say hi" --context "$RUN_DIR/nope.txt"

    [ "$status" -eq 1 ]
    [ "$(sent_count)" -eq 0 ]
}

@test "headless reports a flag without a value instead of looping" {
    run headless --mode make --prompt

    [ "$status" -eq 1 ]
    [[ "$output" == *"--prompt needs a value"* ]]
}

@test "a fresh install runs headless without --model and without errors" {
    run headless --mode make --prompt "say hi" --output "$RUN_DIR/out.md"

    [ "$status" -eq 0 ]
    [[ "$output" != *"No such file or directory"* ]]
    [[ "$(cat "$RUN_DIR/sent/urls")" == *"/models/gemini-2.5-flash:generateContent"* ]]
}

@test "--model-name and --provider work on their own" {
    run headless --mode make --prompt "say hi" --model-name 2.5-pro --output "$RUN_DIR/out.md"
    [ "$status" -eq 0 ]
    [[ "$(tail -n 1 "$RUN_DIR/sent/urls")" == *"/models/gemini-2.5-pro:generateContent"* ]]

    run headless --mode make --prompt "say hi" --provider gemini --output "$RUN_DIR/out.md"
    [ "$status" -eq 0 ]
    [[ "$(tail -n 1 "$RUN_DIR/sent/urls")" == *"/models/gemini-2.5-flash:generateContent"* ]]
}
