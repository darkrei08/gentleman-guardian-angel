#!/usr/bin/env bash

# ============================================================================
# Gentleman Guardian Angel - PR Mode Functions
# ============================================================================
# Handles PR-scoped code review:
# - detect_base_branch(): Auto-detect main/master/develop
# - get_pr_range(): Build the git range for PR comparison
# - get_pr_files(): Get files changed in the PR range
# - get_pr_diff(): Get the diff for the PR range
# - validate_pr_mode_flags(): Validate --pr-mode and --diff-only flags
# - build_pr_prompt(): Build review prompt for PR mode
# - get_staged_diff()/get_ci_diff(): Diff sources for standalone diff-only
# - build_diff_prompt(): Scope-limited prompt for staged/CI diff-only review
# - build_diff_review_material(): Cache-key material for diff-only approvals
# ============================================================================

# ============================================================================
# Base Branch Detection
# ============================================================================

# Detect the base branch (main, master, or develop)
# Preference order: main > master > develop
# Returns: the branch name on stdout
detect_base_branch() {
  local branches
  branches=$(git branch 2>/dev/null)

  if [[ -z "$branches" ]]; then
    echo "Error: Could not detect base branch (not a git repo?)" >&2
    return 1
  fi

  # Check in priority order: main > master > develop
  for candidate in main master develop; do
    if echo "$branches" | grep -qw "$candidate"; then
      echo "$candidate"
      return 0
    fi
  done

  echo "Error: Could not detect base branch. No main, master, or develop branch found." >&2
  echo "Set PR_BASE_BRANCH in your .gga config to specify the base branch." >&2
  return 1
}

# ============================================================================
# PR Range
# ============================================================================

# Get the git range for PR comparison
# Usage: get_pr_range <pr_base_branch_override>
# If override is empty, auto-detect base branch
get_pr_range() {
  local pr_base_branch="$1"

  if [[ -n "$pr_base_branch" ]]; then
    echo "${pr_base_branch}...HEAD"
    return 0
  fi

  local base
  if ! base=$(detect_base_branch); then
    return 1
  fi

  echo "${base}...HEAD"
  return 0
}

# ============================================================================
# PR Files
# ============================================================================

# Get files changed in the PR range, filtered by patterns
# Usage: get_pr_files <range> <file_patterns> <exclude_patterns>
get_pr_files() {
  local range="$1"
  local patterns="$2"
  local excludes="$3"

  # Get all changed files in the range
  local changed
  changed=$(git diff --name-only --diff-filter=ACM "$range" 2>/dev/null)

  if [[ -z "$changed" ]]; then
    return
  fi

  # Convert comma-separated patterns to array
  IFS=',' read -ra PATTERN_ARRAY <<< "$patterns"
  IFS=',' read -ra EXCLUDE_ARRAY <<< "$excludes"

  # Filter files
  echo "$changed" | while IFS= read -r file; do
    local match=false
    local excluded=false

    # Check if file matches any include pattern
    for pattern in "${PATTERN_ARRAY[@]}"; do
      pattern=$(echo "$pattern" | xargs) # trim whitespace
      if [[ "$pattern" == "*" ]]; then
        match=true
        break
      elif [[ "$pattern" == \** ]]; then
        local suffix="${pattern#\*}"
        if [[ "$file" == *"$suffix" ]]; then
          match=true
          break
        fi
      else
        # shellcheck disable=SC2053
        if [[ "$file" == $pattern ]] || [[ "$(basename "$file")" == $pattern ]]; then
          match=true
          break
        fi
      fi
    done

    # Check if file matches any exclude pattern
    if [[ "$match" == true && -n "$excludes" ]]; then
      for pattern in "${EXCLUDE_ARRAY[@]}"; do
        pattern=$(echo "$pattern" | xargs) # trim whitespace
        if [[ "$pattern" == \** ]]; then
          local suffix="${pattern#\*}"
          if [[ "$file" == *"$suffix" ]]; then
            excluded=true
            break
          fi
        else
          # shellcheck disable=SC2053
          if [[ "$file" == $pattern ]] || [[ "$(basename "$file")" == $pattern ]]; then
            excluded=true
            break
          fi
        fi
      done
    fi

    if [[ "$match" == true && "$excluded" == false ]]; then
      # Only include if file still exists (wasn't deleted)
      # GGA_SKIP_FILE_CHECK allows unit tests to skip this check
      if [[ -n "${GGA_SKIP_FILE_CHECK:-}" ]] || [[ -f "$file" ]]; then
        echo "$file"
      fi
    fi
  done
}

# ============================================================================
# PR Diff
# ============================================================================

# Get the unified diff for the PR range
# Usage: get_pr_diff <range>
get_pr_diff() {
  local range="$1"
  git diff "$range" 2>/dev/null
}

# ============================================================================
# Staged / CI diffs (standalone --diff-only)
# ============================================================================

# Get the staged diff (exact index content, unstaged edits excluded)
get_staged_diff() {
  git diff --cached 2>/dev/null
}

# Get the diff of the last commit (CI mode); falls back to the root commit diff
get_ci_diff() {
  if git rev-parse --verify --quiet HEAD~1 >/dev/null 2>&1; then
    git diff HEAD~1..HEAD 2>/dev/null
  else
    git show --format= --no-ext-diff HEAD 2>/dev/null
  fi
}

# Print a file's review content: staged blob for "staged", worktree otherwise
print_review_file_content() {
  local file="$1"
  local source="${2:-worktree}"

  if [[ "$source" == "staged" ]]; then
    git show ":$file" 2>/dev/null
  elif [[ -f "$file" ]]; then
    cat "$file"
  fi
}

# ============================================================================
# Flag Validation
# ============================================================================

# Validate PR mode flags
# Usage: validate_pr_mode_flags <pr_mode> <diff_only>
# --diff-only is valid in every mode: staged (pre-commit, default),
# --ci (last commit), and --pr-mode (branch range). The mode selects the
# diff source, so no combination is rejected here.
validate_pr_mode_flags() {
  return 0
}

# ============================================================================
# PR Prompt Building
# ============================================================================

# Build the review prompt for PR mode
# Usage: build_pr_prompt <rules> <files> <diff_only> <diff_content> <base_branch> [content_source: staged|worktree]
build_pr_prompt() {
  local rules="$1"
  local files="$2"
  local diff_only="$3"
  local diff_content="$4"
  local base_branch="$5"

  cat << EOF
You are a code reviewer analyzing a pull request against the ${base_branch} branch.

=== CODING STANDARDS ===
${rules}
=== END CODING STANDARDS ===

=== PR CONTEXT ===
This is a pull request review. The following files were changed in this PR (compared to ${base_branch}).
=== END PR CONTEXT ===
EOF

  if [[ "$diff_only" == "true" && -n "$diff_content" ]]; then
    cat << EOF

=== PR DIFF ===
${diff_content}
=== END PR DIFF ===

=== REVIEW SCOPE (diff-only) ===
The diff above is the change under review; file contents are context.
Fail only for defects the diff introduces, worsens, or newly exposes or
reaches, including defects caused by removed lines (for example a removed
guard) and new calls into unsafe helpers visible in the context.
Report pre-existing violations the diff does not affect separately under
"Legacy (non-blocking):" and do not fail for them, except critical
security or data-loss defects, which always block.
=== END REVIEW SCOPE ===

=== FILES (complete content for context) ===
EOF
  else
    cat << 'EOF'

=== FILES TO REVIEW ===
EOF
  fi

  # Add file contents
  while IFS= read -r file; do
    if [[ -n "$file" ]]; then
      echo ""
      echo "--- FILE: $file ---"
      print_review_file_content "$file" "${6:-worktree}"
    fi
  done <<< "$files"

  cat << 'EOF'

=== END FILES ===

**IMPORTANT: Your response MUST include one of these lines near the beginning:**
STATUS: PASSED
STATUS: FAILED

**If FAILED:** List each violation with:
- File name
- Line number (if applicable)
- Rule violated
- Description of the issue

**If PASSED:** Confirm all files comply with the coding standards.

**Begin with STATUS:**
EOF
}

# ============================================================================
# Standalone diff-only prompt (staged pre-commit and CI modes)
# ============================================================================

# Build the scope-limited prompt for `gga run --diff-only` (staged) and
# `gga run --ci --diff-only` (last commit).
# Usage: build_diff_prompt <rules> <files> <diff_content> <mode_label> <content_source>
build_diff_prompt() {
  local rules="$1"
  local files="$2"
  local diff_content="$3"
  local mode_label="$4"
  local content_source="${5:-worktree}"

  cat << EOF
You are a code reviewer analyzing ${mode_label} changes against the coding standards.

=== CODING STANDARDS ===
${rules}
=== END CODING STANDARDS ===

=== DIFF UNDER REVIEW ===
${diff_content}
=== END DIFF UNDER REVIEW ===

=== REVIEW SCOPE (diff-only) ===
The diff above is the change under review; file contents below are context.
Fail only for defects the diff introduces, worsens, or newly exposes or
reaches, including defects caused by removed lines (for example a removed
guard) and new calls into unsafe helpers visible in the context.
Report pre-existing violations the diff does not affect separately under
"Legacy (non-blocking):" and do not fail for them, except critical
security or data-loss defects, which always block.
=== END REVIEW SCOPE ===

=== FILES (complete content for context) ===
EOF

  while IFS= read -r file; do
    if [[ -n "$file" ]]; then
      echo ""
      echo "--- FILE: $file ---"
      print_review_file_content "$file" "$content_source"
    fi
  done <<< "$files"

  cat << 'EOF'

=== END FILES ===

**IMPORTANT: Your response MUST include one of these lines near the beginning:**
STATUS: PASSED
STATUS: FAILED

**If FAILED:** List each blocking violation with:
- File name
- Line number (if applicable)
- Rule violated
- Description of the issue

**If PASSED:** Confirm the change introduces no blocking violations. Legacy
findings, if any, go under "Legacy (non-blocking):".

**Begin with STATUS:**
EOF
}

# Cache-key material for a diff-only approval. Binds the approval to the
# mode, comparison base, provider, rules/config metadata hash, the exact
# diff, and the exact review contents (staged blobs or worktree files), so
# a changed index or an unrelated unstaged edit cannot reuse it.
# Usage: build_diff_review_material <mode> <base> <provider> <metadata_hash> <diff> <files> <content_source>
build_diff_review_material() {
  local mode="$1"
  local base="$2"
  local provider="$3"
  local metadata_hash="$4"
  local diff_content="$5"
  local files="$6"
  local content_source="${7:-worktree}"

  printf 'mode=%s\nbase=%s\nprovider=%s\nmetadata=%s\n---diff---\n%s\n' \
    "$mode" "$base" "$provider" "$metadata_hash" "$diff_content"
  while IFS= read -r file; do
    if [[ -n "$file" ]]; then
      printf -- '---file: %s---\n' "$file"
      print_review_file_content "$file" "$content_source"
      printf '\n'
    fi
  done <<< "$files"
}
