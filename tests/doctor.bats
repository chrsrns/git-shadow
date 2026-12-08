#!/usr/bin/env bats

setup() {
  TEST_DIR="$(mktemp -d)"
  cd "$TEST_DIR"
  git init -q
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"
  git symbolic-ref HEAD refs/heads/main
  echo "initial" > file.txt
  git add file.txt
  git commit -qm "initial"

  # Ensure tests use the toolkit under test.
  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export PATH="$TOOLKIT_ROOT/bin:$PATH"

  git shadow feature start test-feature

  # A healthy fixture carries a current managed AGENTS.local.md block —
  # the agents doctor check warns on a missing file by design. The file
  # stays untracked, so .gitignore it (an exempt path) to keep the tree
  # clean for ensure_clean_repo callers like 'check public'.
  git shadow agents sync >/dev/null
  printf 'AGENTS.local.md\n' > .gitignore
}

teardown() {
  rm -rf "$TEST_DIR"
}

# ---------------------------------------------------------------------------
# Aggregate / happy path
# ---------------------------------------------------------------------------

@test "doctor exits 0 on a healthy repository" {
  run git shadow doctor
  [ "$status" -eq 0 ]
}

@test "doctor is read-only and leaves paused state in place" {
  cat > .git/git-shadow-sync <<'EOF'
mode=feature
public_branch=test-feature
local_branch=test-feature@local
checkpoint_public=aaa
checkpoint_local=bbb
target_public=ccc
local_head=ddd
pids=
EOF
  before="$(git branch --show-current)"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [ -f .git/git-shadow-sync ]
  [ "$(git branch --show-current)" = "$before" ]
}

# ---------------------------------------------------------------------------
# Version / toolkit root check
# ---------------------------------------------------------------------------

@test "doctor skips version check outside the toolkit repo" {
  run git shadow doctor
  [[ "$output" == *"version"* ]]
  [[ "$output" == *"skipp"* || "$output" == *"not the git-shadow toolkit"* ]]
}

@test "doctor warns when toolkit markers exist but PATH resolves elsewhere" {
  mkdir -p bin commands
  : > bin/git-shadow
  : > commands/version.sh
  echo "9.9.9" > VERSION
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"version"* ]]
}

# ---------------------------------------------------------------------------
# In-progress state check
# ---------------------------------------------------------------------------

@test "doctor warns on paused sync state and names mode and state file" {
  cat > .git/git-shadow-sync <<'EOF'
mode=feature
public_branch=test-feature
local_branch=test-feature@local
checkpoint_public=aaa
checkpoint_local=bbb
target_public=ccc
local_head=ddd
pids=
EOF
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"sync in progress"* ]]
  [[ "$output" == *"mode=feature"* ]]
  [[ "$output" == *"git-shadow-sync"* ]]
}

@test "doctor warns on paused finish state and names phase" {
  cat > .git/git-shadow-finish <<'EOF'
feature_public=test-feature
feature_local=test-feature@local
local_base=main@local
pre_finish_head=aaa
phase=base-diff
conflicted_sha=
remaining_shas=
range_start=bbb
range_end=ccc
pids=
EOF
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"finish in progress"* ]]
  [[ "$output" == *"base-diff"* ]]
  [[ "$output" == *"git-shadow-finish"* ]]
}

# ---------------------------------------------------------------------------
# Checkpoint check
# ---------------------------------------------------------------------------

@test "doctor checkpoint summary lists every @local branch" {
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"main@local"* ]]
  [[ "$output" == *"test-feature@local"* ]]
  [[ "$output" == *"publishable"* ]]
  [[ "$output" == *"public-ahead"* ]]
  [[ "$output" == *"diverged"* ]]
}

@test "doctor warns for @local branch without checkpoint" {
  git checkout -q --orphan stale@local
  git rm -rf . >/dev/null 2>&1
  echo x > orphan.txt
  git add orphan.txt
  git commit -qm "orphan work"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"stale@local"* ]]
  [[ "$output" == *"checkpoint"* ]]
}

@test "doctor reports publishable commit count per @local branch" {
  echo "new" > new.txt
  git add new.txt
  git commit -qm "feat: new work"
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"test-feature@local"* ]]
  [[ "$output" == *"publishable:1"* ]]
}

# ---------------------------------------------------------------------------
# Hook check
# ---------------------------------------------------------------------------

@test "doctor warns when pre-commit hook is missing" {
  rm -f .git/hooks/pre-commit
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"pre-commit"* ]]
}

@test "doctor warns when pre-push hook lacks the git-shadow marker" {
  printf '#!/bin/sh\n# some other hook\n' > .git/hooks/pre-push
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"pre-push"* ]]
}

@test "doctor reports hooks up to date after install-hooks" {
  git shadow install-hooks
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"up to date"* ]]
}

@test "doctor warns when pre-commit hook block is stale" {
  git shadow install-hooks
  sed -i '/^# git-shadow pre-commit hook$/a # stale' .git/hooks/pre-commit
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"pre-commit"* ]]
  [[ "$output" == *"install-hooks"* ]]
}

@test "doctor warns when pre-push hook block is stale" {
  git shadow install-hooks
  sed -i '/^# git-shadow pre-push hook$/a # stale' .git/hooks/pre-push
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"pre-push"* ]]
  [[ "$output" == *"install-hooks"* ]]
}

# ---------------------------------------------------------------------------
# Doc-comment directive check
# ---------------------------------------------------------------------------

@test "doctor warns on doc-comment directives in a public branch tree" {
  git checkout -q test-feature
  printf 'public\n/// <reference types="node" />\n' > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "feat: add directive"
  git checkout -q "test-feature@local"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"doc-directives"* ]]
  [[ "$output" == *"file.txt"* ]]
}

@test "doctor warns on staged doc-comment directives" {
  printf 'public\n/// <summary>Doc</summary>\n' > notes.txt
  git add notes.txt
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"doc-directives"* ]]
  [[ "$output" == *"notes.txt"* ]]
}

@test "doctor does not warn on ordinary /// annotations" {
  printf '/// my local note\n' > notes.txt
  git add notes.txt
  GIT_SHADOW=1 git commit -qm "[MEMORY] local note"
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" != *"contains a /// doc-comment directive"* ]]
}

@test "doctor honors LOCAL_COMMENT_EXCLUDE for doc-comment directives" {
  git checkout -q test-feature
  printf '/// <reference types="vite/client" />\n' > vite-env.d.ts
  git add vite-env.d.ts
  GIT_SHADOW=1 git commit -qm "feat: add dts"
  git checkout -q "test-feature@local"
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" != *"contains a /// doc-comment directive"* ]]
}

# ---------------------------------------------------------------------------
# Base-drift check
# ---------------------------------------------------------------------------

@test "doctor warns on base drift without a patch sidecar" {
  git checkout -q main@local
  echo "drift" >> file.txt
  git add file.txt
  git commit -qm "chore: drift on base"
  git checkout -q "test-feature@local"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"base-drift"* ]]
  [[ "$output" == *"file.txt"* ]]
}

@test "doctor ignores base@local additions" {
  git checkout -q main@local
  echo "local note" > notes.txt
  git add notes.txt
  git commit -qm "[MEMORY] base local note"
  git checkout -q "test-feature@local"
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" != *"without a patch sidecar"* ]]
}

@test "doctor accepts base drift covered by a patch sidecar" {
  git checkout -q main@local
  echo "overlay" >> file.txt
  git shadow local add file.txt >/dev/null 2>&1
  # Drop the working-tree overlay so check public stays clean; the sidecar
  # remains committed in the base@local tree.
  git checkout -q -- file.txt
  git checkout -q "test-feature@local"
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" != *"without a patch sidecar"* ]]
}

@test "doctor skips base-drift when the local base is missing" {
  git checkout -q main@local
  git checkout -q "test-feature@local"
  git branch -D main@local >/dev/null 2>&1
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"base-drift"* ]]
  [[ "$output" == *"skipped"* ]]
}

# ---------------------------------------------------------------------------
# Unpromoted files check
# ---------------------------------------------------------------------------

@test "doctor warns on unpromoted files and names them" {
  # A file first created by a [MEMORY] commit on the @local branch that also
  # exists on the public branch is unpromoted.
  echo "secret" > leak.txt
  git add leak.txt
  git commit -qm "[MEMORY] add leak"
  git checkout -q test-feature
  echo "secret" > leak.txt
  git add leak.txt
  GIT_SHADOW=1 git commit -qm "add leak"
  git checkout -q "test-feature@local"

  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"unpromoted"* ]]
  [[ "$output" == *"leak.txt"* ]]
}

# ---------------------------------------------------------------------------
# SPEC.md integrity check
# ---------------------------------------------------------------------------

@test "doctor spec-integrity check skips when SPEC.md absent" {
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"spec-integrity"* ]]
  [[ "$output" == *"skip"* ]]
}

@test "doctor accepts a clean SPEC.md" {
  cat > SPEC.md <<'EOF'
# spec
V1: first invariant
V2: second invariant
| T1 | . | first task |
EOF
  git add SPEC.md
  git commit -qm "spec: add"
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"spec-integrity: clean"* ]]
}

@test "doctor flags duplicate row IDs in SPEC.md" {
  cat > SPEC.md <<'EOF'
# spec
V1: first invariant
V1: reused ID
| T1 | . | task |
| T1 | . | duplicate task |
EOF
  git add SPEC.md
  git commit -qm "spec: add"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"spec-integrity"* ]]
  [[ "$output" == *"V1"* ]]
  [[ "$output" == *"T1"* ]]
}

@test "doctor ignores a lone tombstone row in SPEC.md" {
  cat > SPEC.md <<'EOF'
# spec
V1: (retired — old rule; see V2)
V2: current rule
EOF
  git add SPEC.md
  git commit -qm "spec: add"
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"spec-integrity: clean"* ]]
}

@test "doctor flags duplicate IDs in a conflict-marker SPEC.md" {
  cat > SPEC.md <<'EOF'
# spec
<<<<<<< HEAD
| T1 | . | left row |
=======
| T1 | . | right row |
>>>>>>> branch
EOF
  git add SPEC.md
  git commit -qm "spec: add conflicted"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"spec-integrity"* ]]
  [[ "$output" == *"T1"* ]]
}

@test "doctor warns when a wildcard resolves the SPEC.md merge driver to union" {
  echo "# spec" > SPEC.md
  echo "*.md merge=union" > .gitattributes
  git add SPEC.md .gitattributes
  git commit -qm "spec: add with wildcard union"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"spec-integrity"* ]]
  [[ "$output" == *"union"* ]]
}

@test "doctor warns when .git/info/attributes resolves the SPEC.md merge driver to union" {
  echo "# spec" > SPEC.md
  git add SPEC.md
  git commit -qm "spec: add"
  echo "SPEC.md merge=union" > .git/info/attributes
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"spec-integrity"* ]]
  [[ "$output" == *"union"* ]]
}

@test "doctor ignores a commented merge=union attribute line" {
  echo "# spec" > SPEC.md
  echo "# SPEC.md merge=union" > .gitattributes
  git add SPEC.md .gitattributes
  git commit -qm "spec: add with commented union"
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"spec-integrity: clean"* ]]
}

# ---------------------------------------------------------------------------
# Worktree checks
# ---------------------------------------------------------------------------

@test "doctor warns when WORKTREE_ROOT is not absolute" {
  printf 'WORKTREE_ROOT="relative/dir"\n' > .git-shadow.env
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"worktree"* ]]
  [[ "$output" == *"absolute"* ]]
}

@test "doctor warns when WORKTREE_ROOT has no writable parent" {
  [[ $EUID -eq 0 ]] && skip "permission checks do not apply to root"
  mkdir "$TEST_DIR/noperm"
  chmod 555 "$TEST_DIR/noperm"
  printf 'WORKTREE_ROOT="%s/noperm/wts"\n' "$TEST_DIR" > .git-shadow.env
  run git shadow doctor
  chmod 755 "$TEST_DIR/noperm"
  [ "$status" -eq 1 ]
  [[ "$output" == *"worktree"* ]]
}

@test "doctor accepts an existing WORKTREE_ROOT" {
  mkdir -p "$TEST_DIR/wts"
  printf 'WORKTREE_ROOT="%s"\n' "$TEST_DIR/wts" > .git-shadow.env
  run git shadow doctor
  [ "$status" -eq 0 ]
}

@test "doctor warns on a stale worktree registration" {
  git branch "stale-br@local"
  git worktree add -q "$TEST_DIR/wt-stale" "stale-br@local"
  rm -rf "$TEST_DIR/wt-stale"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"stale"* ]]
  [[ "$output" == *"$TEST_DIR/wt-stale"* ]]
}

@test "doctor warns on an orphaned @local worktree" {
  git branch "orphan-feat@local"
  git worktree add -q "$TEST_DIR/wt-orphan" "orphan-feat@local"
  git update-ref -d "refs/heads/orphan-feat@local"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"orphan"* ]]
  [[ "$output" == *"$TEST_DIR/wt-orphan"* ]]
}

@test "doctor warns when a linked worktree holds a base branch" {
  git worktree add -q "$TEST_DIR/wt-base" "main@local"
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"main@local"* ]]
  [[ "$output" == *"$TEST_DIR/wt-base"* ]]
}

@test "doctor does not auto-clean stale worktree registrations" {
  git branch "stale-br@local"
  git worktree add -q "$TEST_DIR/wt-stale" "stale-br@local"
  rm -rf "$TEST_DIR/wt-stale"
  run git shadow doctor
  [ "$status" -eq 1 ]
  git worktree list --porcelain | grep -qxF "worktree $TEST_DIR/wt-stale"
}

@test "doctor warns on orphaned annotation sidecars" {
  # A sidecar whose ### search block can no longer be re-anchored is marked
  # '### orphan'. doctor should surface it so the annotation is not silently
  # dropped.
  mkdir -p .git-shadow/annotations
  cat > .git-shadow/annotations/feature.txt <<'EOF2'
## hunk abc123
### search
feature code
### replace
feature code
/// lost note
### orphan
EOF2
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"orphan"* ]]
}

# ---------------------------------------------------------------------------
# doctor --fix
# ---------------------------------------------------------------------------

@test "doctor rejects unknown options and positional arguments" {
  run git shadow doctor --bogus
  [ "$status" -eq 1 ]
  [[ "$output" == *"Usage:"* ]]

  run git shadow doctor extra-arg
  [ "$status" -eq 1 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "doctor --fix exits 0 on a healthy repository" {
  git shadow install-hooks >/dev/null
  run git shadow doctor --fix
  [ "$status" -eq 0 ]
}

@test "doctor --fix prunes stale worktree registrations" {
  git branch stale-br
  git worktree add -q "$TEST_DIR/wt-stale" stale-br
  rm -rf "$TEST_DIR/wt-stale"
  run git shadow doctor --fix
  [ "$status" -eq 0 ]
  ! git worktree list --porcelain | grep -qxF "worktree $TEST_DIR/wt-stale"
}

@test "doctor --fix refreshes a stale hook block" {
  git shadow install-hooks >/dev/null
  sed -i '/^# git-shadow pre-commit hook$/a # stale' .git/hooks/pre-commit
  run git shadow doctor --fix
  [ "$status" -eq 0 ]
  ! grep -qx "# stale" .git/hooks/pre-commit
}

@test "doctor --fix does not install missing hooks" {
  rm -f .git/hooks/pre-commit
  run git shadow doctor --fix
  [ "$status" -eq 1 ]
  [ ! -f .git/hooks/pre-commit ]
}

@test "doctor --fix warns on a failed repair and continues" {
  git shadow install-hooks >/dev/null
  sed -i '/^# git-shadow pre-commit hook$/a # stale' .git/hooks/pre-commit
  sed -i '/^# git-shadow pre-push hook$/a # stale' .git/hooks/pre-push
  chmod a-w .git/hooks/pre-commit
  run git shadow doctor --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"pre-commit"* ]]
  # the failed pre-commit refresh did not stop the pre-push repair
  ! grep -qx "# stale" .git/hooks/pre-push
}

@test "doctor --fix leaves orphan annotation sidecars report-only" {
  mkdir -p .git-shadow/annotations
  cat > .git-shadow/annotations/feature.txt <<'EOF2'
## hunk abc123
### search
feature code
### replace
feature code
/// lost note
### orphan
EOF2
  run git shadow doctor --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"orphan"* ]]
  [ -f .git-shadow/annotations/feature.txt ]
}


@test "doctor reports orphan annotation records from a subdirectory" {
  mkdir -p .git-shadow/annotations
  cat > .git-shadow/annotations/feature.txt <<'EOF2'
## hunk abc123
### search
feature code
### replace
feature code
/// lost note
### orphan
EOF2
  mkdir -p subdir
  cd subdir
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"orphan record(s) in '.git-shadow/annotations/feature.txt'"* ]]
}

@test "doctor reports duplicate SPEC.md IDs from a subdirectory" {
  cat > SPEC.md <<'SPEC_EOF'
# spec
V1: first invariant
V1: reused ID
SPEC_EOF
  git add SPEC.md
  git commit -qm "spec: add"
  mkdir -p subdir
  cd subdir
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"spec-integrity"* ]]
  [[ "$output" == *"V1"* ]]
}

@test "doctor accepts sidecar-covered base drift from a subdirectory" {
  git checkout -q main@local
  echo "drift" >> file.txt
  git add file.txt
  git commit -qm "chore: drift on base"
  echo "overlay" >> file.txt
  git shadow local add file.txt >/dev/null 2>&1
  git checkout -q -- file.txt
  git checkout -q "test-feature@local"
  mkdir -p subdir
  cd subdir
  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" != *"without a patch sidecar"* ]]
}

# ---------------------------------------------------------------------------
# AGENTS.local.md managed block
# ---------------------------------------------------------------------------

@test "doctor warns when AGENTS.local.md is missing" {
  rm AGENTS.local.md
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"agents:"* ]]
  [[ "$output" == *"missing"* ]]
  [[ "$output" == *"git shadow agents sync"* ]]
}

@test "doctor warns when AGENTS.local.md lacks the managed block" {
  printf 'user prose only\n' > AGENTS.local.md
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"lacks the managed git-shadow block"* ]]
}

@test "doctor warns when the managed block is stale" {
  sed -i 's/## Git Shadow workflow for AI agents/## Tampered heading/' AGENTS.local.md
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"managed block is stale"* ]]
}

@test "doctor warns on malformed markers and does not name a repair" {
  printf '<!-- git-shadow:agents begin -->\n<!-- git-shadow:agents begin -->\n' > AGENTS.local.md
  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"malformed"* ]]
  [[ "$output" == *"manually"* ]]
}

@test "doctor reports a current managed block" {
  run git shadow doctor
  [[ "$output" == *"agents: AGENTS.local.md managed block is current"* ]]
}

@test "doctor --fix creates a missing AGENTS.local.md" {
  rm AGENTS.local.md
  run git shadow doctor --fix
  [ "$status" -eq 0 ]
  [ -f AGENTS.local.md ]
  [[ "$(head -1 AGENTS.local.md)" == "<!-- git-shadow:agents begin -->" ]]
}

@test "doctor --fix appends the block to a markerless file" {
  printf 'user prose\n' > AGENTS.local.md
  run git shadow doctor --fix
  [ "$status" -eq 0 ]
  [[ "$(head -1 AGENTS.local.md)" == "user prose" ]]
  [[ "$(cat AGENTS.local.md)" == *"<!-- git-shadow:agents begin -->"* ]]
}

@test "doctor --fix repairs a stale block preserving outside content" {
  { printf 'before\n'; cat AGENTS.local.md; printf 'after\n'; } > tmp && mv tmp AGENTS.local.md
  sed -i 's/## Git Shadow workflow for AI agents/## Tampered heading/' AGENTS.local.md
  run git shadow doctor --fix
  [ "$status" -eq 0 ]
  [[ "$(head -1 AGENTS.local.md)" == "before" ]]
  [[ "$(tail -1 AGENTS.local.md)" == "after" ]]
  [[ "$(cat AGENTS.local.md)" == *"## Git Shadow workflow for AI agents"* ]]
}

@test "doctor --fix leaves malformed markers report-only" {
  printf '<!-- git-shadow:agents begin -->\n<!-- git-shadow:agents begin -->\n' > AGENTS.local.md
  run git shadow doctor --fix
  [ "$status" -eq 1 ]
  [[ "$(cat AGENTS.local.md)" != *"<!-- git-shadow:agents end -->"* ]]
  [[ "$output" == *"malformed"* ]]
}


@test "doctor --fix refuses the agents repair while a sync is paused" {
  rm AGENTS.local.md
  cat > .git/git-shadow-sync <<'STATE_EOF'
mode=feature
public_branch=test-feature
local_branch=test-feature@local
STATE_EOF
  run git shadow doctor --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"repair refused"* ]]
  [[ "$output" == *"sync is in progress"* ]]
  # Two warnings total: the paused-state check and the refused repair —
  # the carried agents failure and the refusal count once, not twice.
  [[ "$output" == *"post-fix 2 warning"* ]]
  [ ! -e AGENTS.local.md ]
}

@test "doctor --fix refuses the agents repair during a native merge" {
  rm AGENTS.local.md
  git rev-parse HEAD > .git/MERGE_HEAD
  run git shadow doctor --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"repair refused"* ]]
  [[ "$output" == *"merge is in progress"* ]]
  [ ! -e AGENTS.local.md ]
}

@test "doctor --fix refuses the agents repair during a native revert" {
  rm AGENTS.local.md
  git rev-parse HEAD > .git/REVERT_HEAD
  run git shadow doctor --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"repair refused"* ]]
  [[ "$output" == *"revert is in progress"* ]]
  [ ! -e AGENTS.local.md ]
}

@test "doctor --fix names the untracked-file remedy after repair" {
  rm AGENTS.local.md
  run git shadow doctor --fix
  [ "$status" -eq 0 ]
  [[ "$output" == *"is untracked —"* ]]
  [[ "$output" == *"MEMORY"* || "$output" == *".gitignore"* ]]
}

@test "doctor --fix names the tracked-file remedy after repair" {
  git add -f AGENTS.local.md
  git commit -qm "[MEMORY] track agents file"
  sed -i 's/## Git Shadow workflow for AI agents/## Tampered heading/' AGENTS.local.md
  run git shadow doctor --fix
  # Exit 1: the carried 'check public' dirty-tree warnings are not
  # re-run post-fix even though the repair cleaned the file.
  [ "$status" -eq 1 ]
  [[ "$output" == *"is tracked — re-commit"* ]]
}

@test "doctor names unlock for a locked stale worktree registration" {
  git branch stale-branch@local
  git worktree add -q "$TEST_DIR/wt-stale" "stale-branch@local"
  git worktree lock "$TEST_DIR/wt-stale"
  rm -rf "$TEST_DIR/wt-stale"

  run git shadow doctor
  [ "$status" -ne 0 ]
  [[ "$output" == *"unlock"* ]]
  [[ "$output" == *"wt-stale"* ]]
}

@test "doctor --fix reports a locked stale registration it could not prune" {
  git branch stale-branch@local
  git worktree add -q "$TEST_DIR/wt-stale" "stale-branch@local"
  git worktree lock "$TEST_DIR/wt-stale"
  rm -rf "$TEST_DIR/wt-stale"

  run git shadow doctor --fix
  [[ "$output" == *"unlock"* ]]
  [[ "$output" == *"wt-stale"* ]]
  git worktree list --porcelain | grep -q "wt-stale"
}

# ---------------------------------------------------------------------------
# hooksPath warnings (V341/V345)
# ---------------------------------------------------------------------------

@test "doctor warns on git-shadow blocks in an out-of-repo hooksPath file" {
  outside="$(mktemp -d)"
  cp .git/hooks/pre-commit "$outside/pre-commit"
  chmod +x "$outside/pre-commit"
  git config core.hooksPath "$outside"

  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"out-of-repo"* || "$output" == *"shared"* || "$output" == *"global"* ]]
  [[ "$output" == *"pre-commit"* ]]
  rm -rf "$outside"
}

@test "doctor warns when the hooksPath file carries only the other hook block" {
  outside="$(mktemp -d)"
  cp .git/hooks/pre-push "$outside/pre-commit"
  chmod +x "$outside/pre-commit"
  git config core.hooksPath "$outside"

  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"git-shadow hook block"* ]]
  rm -rf "$outside"
}

@test "doctor warns inert when .husky is a symlink escaping the toplevel" {
  outside="$(mktemp -d)"
  rm -rf .husky 2>/dev/null || true
  ln -s "$outside" .husky
  git config core.hooksPath ".husky/_"

  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"inert"* ]]

  rm -f .husky
  rm -rf "$outside"
}

@test "doctor warns inert hooks when out-of-repo hooksPath lacks a chaining dispatcher" {
  outside="$(mktemp -d)"
  git config core.hooksPath "$outside"

  run git shadow doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"inert"* ]]
  [[ "$output" == *"hook-dispatcher"* ]]
  rm -rf "$outside"
}

@test "doctor warns nothing when hooksPath equals the fallback hooks dir" {
  abs_fallback="$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config core.hooksPath "$abs_fallback"

  run git shadow doctor
  [ "$status" -eq 0 ]
  [[ "$output" != *"inert"* ]]
}

@test "doctor warns nothing when a chaining dispatcher carries the hook" {
  outside="$(mktemp -d)"
  cp "$TOOLKIT_ROOT/contrib/hook-dispatcher.sh" "$outside/pre-commit"
  cp "$TOOLKIT_ROOT/contrib/hook-dispatcher.sh" "$outside/pre-push"
  chmod +x "$outside/pre-commit" "$outside/pre-push"
  git config core.hooksPath "$outside"

  run git shadow doctor
  [[ "$output" != *"inert"* ]]
  rm -rf "$outside"
}
