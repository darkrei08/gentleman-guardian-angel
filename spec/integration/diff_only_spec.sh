# shellcheck shell=bash

# ============================================================================
# Standalone --diff-only integration tests
# ============================================================================
# Exercises `gga run --diff-only` (staged) and `gga run --ci --diff-only`
# end to end with a deterministic fake `claude` provider on PATH. The fake
# records every prompt it receives and answers with a controllable STATUS,
# so transport, scope, and cache behavior are proven without a live model.
# Semantic quality of the scope contract is covered by unit tests on the
# prompt builder (spec/unit/pr_mode_spec.sh) and live smoke runs.

Describe 'gg run --diff-only (standalone)'
  setup() {
    TEMP_DIR=$(mktemp -d)
    cd "$TEMP_DIR" || exit 1
    git init --quiet
    git config user.email "test@test.com"
    git config user.name "Test User"

    mkdir -p fakebin
    cat > fakebin/claude <<'FAKE'
#!/usr/bin/env bash
cat > "$MOCK_CAPTURE"
echo "invoked" >> "$MOCK_COUNT"
if [[ "${MOCK_STATUS:-PASSED}" == "GARBAGE" ]]; then
  echo "I reviewed this and it looks fine overall."
else
  printf 'STATUS: %s\n' "${MOCK_STATUS:-PASSED}"
fi
FAKE
    chmod +x fakebin/claude
    export MOCK_CAPTURE="$TEMP_DIR/capture.txt"
    export MOCK_COUNT="$TEMP_DIR/count.txt"
    export PATH="$TEMP_DIR/fakebin:$PATH"
    : > "$MOCK_COUNT"

    cat > .gga <<'EOF'
PROVIDER="claude"
FILE_PATTERNS="*.ts"
RULES_FILE="AGENTS.md"
STRICT_MODE="true"
EOF
    printf '# Rules\n- No var\n' > AGENTS.md

    # Baseline file with a legacy violation on an untouched line.
    printf 'var legacy = 1;\nconst ok = true;\n' > app.ts
    git add app.ts AGENTS.md .gga
    git commit --quiet -m "baseline"
  }

  cleanup() {
    cd /
    rm -rf "$TEMP_DIR"
  }

  BeforeEach 'setup'
  AfterEach 'cleanup'

  It 'reviews the staged diff, not unstaged edits, and passes a harmless change'
    printf 'var legacy = 1;\nconst ok = true;\nconst stagedLine = 2;\n' > app.ts
    git add app.ts
    # Unstaged-only edit must not enter the review target.
    printf 'var legacy = 1;\nconst ok = true;\nconst stagedLine = 2;\nconst UNSTAGED_ONLY = 3;\n' > app.ts

    When run env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --diff-only
    The status should be success
    The stderr should include "Waiting for Claude response"
    The output should include "Staged (diff-only review)"
    CAPTURED=$(cat "$MOCK_CAPTURE")
    The value "$CAPTURED" should include "+const stagedLine = 2;"
    The value "$CAPTURED" should include "const stagedLine = 2;"
    The value "$CAPTURED" should not include "UNSTAGED_ONLY"
    The value "$CAPTURED" should include "REVIEW SCOPE (diff-only)"
  End

  It 'fails closed when the reviewer reports FAILED'
    printf 'var legacy = 1;\nconst BAD = 2;\n' > app.ts
    git add app.ts

    When run env MOCK_STATUS=FAILED "$PROJECT_ROOT/bin/gga" run --diff-only
    The status should be failure
    The output should include "CODE REVIEW FAILED"
    The stderr should include "Waiting for Claude response"
  End

  It 'fails closed on an ambiguous reviewer response in strict mode'
    printf 'var legacy = 1;\nconst ok = 2;\n' > app.ts
    git add app.ts

    When run env MOCK_STATUS=GARBAGE "$PROJECT_ROOT/bin/gga" run --diff-only
    The status should be failure
    The output should include "STRICT MODE"
    The stderr should include "Waiting for Claude response"
  End

  It 'caches by exact staged material: unstaged edits keep the approval'
    printf 'var legacy = 1;\nconst ok = true;\nconst stagedLine = 2;\n' > app.ts
    git add app.ts

    # First approval (setup run, not the asserted evaluation).
    env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --diff-only >/dev/null 2>&1

    # Unstaged-only change: same staged material, approval reused.
    printf 'var legacy = 1;\nconst ok = true;\nconst stagedLine = 2;\nconst UNSTAGED_ONLY = 3;\n' > app.ts
    When run env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --diff-only
    The status should be success
    The output should include "cached"
    The stderr should eq ""
    CALLS=$(wc -l < "$MOCK_COUNT" | tr -d ' ')
    The value "$CALLS" should equal "1"
  End

  It 'a staged edit after approval invalidates the cached diff review'
    printf 'var legacy = 1;\nconst ok = true;\nconst stagedLine = 2;\n' > app.ts
    git add app.ts
    env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --diff-only >/dev/null 2>&1

    printf 'var legacy = 1;\nconst ok = true;\nconst stagedLine = 2;\nconst UNSTAGED_ONLY = 3;\n' > app.ts
    git add app.ts
    When run env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --diff-only
    The status should be success
    The output should include "CODE REVIEW PASSED"
    The stderr should include "Waiting for Claude response"
    CALLS=$(wc -l < "$MOCK_COUNT" | tr -d ' ')
    The value "$CALLS" should equal "2"
  End

  It 'reviews a newly staged file'
    printf 'export const fresh = 1;\n' > fresh.ts
    git add fresh.ts

    When run env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --diff-only
    The status should be success
    The output should include "CODE REVIEW PASSED"
    The stderr should include "Waiting for Claude response"
    CAPTURED=$(cat "$MOCK_CAPTURE")
    The value "$CAPTURED" should include "fresh.ts"
    The value "$CAPTURED" should include "+export const fresh = 1;"
  End

  It 'supports --ci --diff-only over the last commit'
    printf 'var legacy = 1;\nconst ok = true;\nconst committedLine = 9;\n' > app.ts
    git add app.ts
    git commit --quiet -m "change"

    When run env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --ci --diff-only
    The status should be success
    The output should include "CODE REVIEW PASSED"
    The stderr should include "Waiting for Claude response"
    CAPTURED=$(cat "$MOCK_CAPTURE")
    The value "$CAPTURED" should include "+const committedLine = 9;"
  End

  It '--no-cache bypasses the diff-review cache'
    printf 'var legacy = 1;\nconst ok = true;\nconst stagedLine = 2;\n' > app.ts
    git add app.ts
    env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --diff-only >/dev/null 2>&1

    When run env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run --diff-only --no-cache
    The status should be success
    The output should include "CODE REVIEW PASSED"
    The stderr should include "Waiting for Claude response"
    CALLS=$(wc -l < "$MOCK_COUNT" | tr -d ' ')
    The value "$CALLS" should equal "2"
  End

  It 'keeps default full-file staged mode unchanged (no diff prompt)'
    printf 'var legacy = 1;\nconst ok = true;\nconst stagedLine = 2;\n' > app.ts
    git add app.ts

    When run env MOCK_STATUS=PASSED "$PROJECT_ROOT/bin/gga" run
    The status should be success
    The output should include "CODE REVIEW PASSED"
    The stderr should include "Waiting for Claude response"
    CAPTURED=$(cat "$MOCK_CAPTURE")
    The value "$CAPTURED" should not include "REVIEW SCOPE (diff-only)"
  End
End
