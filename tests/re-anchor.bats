#!/usr/bin/env bats

setup() {
  TEST_DIR="$(mktemp -d)"
  cd "$TEST_DIR"
  git init -q
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"

  # Ensure tests use the toolkit under test.
  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export PATH="$TOOLKIT_ROOT/bin:$PATH"

  # Create a public base and a feature using git shadow
  git symbolic-ref HEAD refs/heads/main
  echo "initial" > file.txt
  git add file.txt
  git commit -qm "initial"

  git shadow feature start feature-foo
  echo "v2" > file.txt
  git add file.txt
  git commit -qm "feat: update file"
  git shadow feature publish

  # Simulate the public feature branch being merged and then rewritten on main
  git checkout -q main
  git merge -q --no-edit feature-foo

  # Set up an "origin" remote clone
  ORIGIN_DIR="$(mktemp -d)"
  git clone -q --bare . "$ORIGIN_DIR"
  git remote add origin "$ORIGIN_DIR"
  GIT_SHADOW=1 git push -q origin main
  GIT_SHADOW=1 git push -q origin feature-foo

  # Rewrite feature-foo on the remote: checkout, amend the last commit, force push
  REMOTE_WORK="$(mktemp -d)"
  git clone -q "$ORIGIN_DIR" "$REMOTE_WORK"
  git -C "$REMOTE_WORK" config core.hooksPath "$(git -C "$REMOTE_WORK" rev-parse --path-format=absolute --git-common-dir)/hooks"
  cd "$REMOTE_WORK"
  git checkout -q feature-foo
  echo "v2" > file.txt
  git add file.txt
  git commit -q --amend -m "feat: update file (amended)"
  git push -q --force-with-lease origin feature-foo

  cd "$TEST_DIR"
  git fetch -q origin

  # Put a local-only file on the shadow branch
  git checkout -q feature-foo@local
  echo "local note" > notes.md
  git add notes.md
  git commit -qm "[MEMORY] notes"
}

teardown() {
  rm -rf "$TEST_DIR" "$ORIGIN_DIR" "$REMOTE_WORK"
}

@test "re-anchor requires a @local branch" {
  git checkout -q main
  run git shadow re-anchor main
  [ "$status" -eq 1 ]
  [[ "$output" == *"@local"* ]]
}

@test "re-anchor updates public branch to fetched head" {
  git checkout -q feature-foo@local
  before="$(git rev-parse feature-foo)"
  run git shadow re-anchor feature-foo@local
  [ "$status" -eq 0 ]
  after="$(git rev-parse feature-foo)"
  [ "$before" != "$after" ]
}

@test "re-anchor creates a checkpoint with the new public head" {
  git checkout -q feature-foo@local
  git shadow re-anchor feature-foo@local
  subject="$(git log -1 --format='%s' feature-foo@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "re-anchor fails when local tree is missing public files" {
  # Delete the public file from the shadow branch
  git checkout -q feature-foo@local
  git rm -q file.txt
  git commit -q -m "[MEMORY] remove file"

  run git shadow re-anchor feature-foo@local
  [ "$status" -ne 0 ]
}

@test "re-anchor re-anchors sidecars when public source changes" {
  git shadow config set ANNOTATION_FUZZY_THRESHOLD 0.5 --project-config >/dev/null

  # Create a sidecar on the local base.
  git checkout -q main@local
  cat > file.txt <<-'EOF'
A
B
/// note
C
EOF
  git add file.txt
  git shadow commit -q -m "add note"

  # Public base gets an additional commit that changes a line in the hunk.
  git checkout -q main
  cat > file.txt <<-'EOF'
A
B2
C
EOF
  git add file.txt
  GIT_SHADOW=1 git commit -q -m "change B"
  GIT_SHADOW=1 git push -q origin main

  # Update the local source to match the new public tree.
  git checkout -q main@local
  cat > file.txt <<-'EOF'
A
B2
C
EOF
  git add file.txt
  git commit -q -m "update source"

  run git shadow re-anchor main@local
  [ "$status" -eq 0 ]

  [ "$(cat file.txt)" = $'A\nB2\nC' ]
  run git shadow show --with-annotations file.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *"B2"* ]]
  [[ "$output" == *"/// note"* ]]

  # Checkpoint should record patch-ids for all public commits (M7).
  body="$(git log -1 --format='%b' main@local)"
  [[ "$body" == *"patches:"* ]]
}

@test "re-anchor removes sidecar when public source is deleted" {
  # Create a sidecar on the local base.
  git checkout -q main@local
  cat > file.txt <<-'EOF'
A
B
/// note
C
EOF
  git add file.txt
  git shadow commit -q -m "add note"

  # Public base deletes the source file.
  git checkout -q main
  git rm -q file.txt
  GIT_SHADOW=1 git commit -q -m "delete file"
  GIT_SHADOW=1 git push -q origin main

  # Local base mirrors the deletion.
  git checkout -q main@local
  git rm -q file.txt
  git commit -q -m "delete file"

  run git shadow re-anchor main@local
  [ "$status" -eq 0 ]

  [ ! -f file.txt ]
  [ ! -f .git-shadow/annotations/file.txt ]
}

@test "re-anchor refuses to run while a sync is in progress" {
  # Force a sync state file.
  mkdir -p .git
  echo "base main@local" > .git/git-shadow-sync

  git checkout -q "feature-foo@local"
  run git shadow re-anchor feature-foo@local
  [ "$status" -ne 0 ]
  [[ "$output" == *"sync is in progress"* ]]
}

@test "re-anchor works when local tree only adds local-only files" {
  git checkout -q feature-foo@local
  run git shadow re-anchor feature-foo@local
  [ "$status" -eq 0 ]
  result="$(cat notes.md)"
  [ "$result" = "local note" ]
}

@test "re-anchor refuses to run while a finish is paused" {
  # Dirty tree: if ensure_clean_repo ran first, the error would be about
  # uncommitted changes instead of the in-progress finish.
  echo "dirty" > file.txt
  echo "phase=base-diff" > .git/git-shadow-finish
  run git shadow re-anchor "test-feature@local"
  [ "$status" -ne 0 ]
  [[ "$output" == *"finish"* ]]
  [[ "$output" != *"uncommitted changes"* ]]
}

@test "re-anchor failure restores the @local checkout and patch overlay" {
  # Overlay on the shadow branch's public file.
  printf 'v2\nlocal tweak\n' > file.txt
  git shadow local add file.txt >/dev/null

  # Advance the remote public branch on file.txt so the local tree no
  # longer contains the public tree and the containment check fails after
  # the checkout to the public branch.
  cd "$REMOTE_WORK"
  git checkout -q feature-foo
  printf 'v3-remote\n' > file.txt
  git add file.txt
  git commit -qm "feat: remote change"
  git push -q origin feature-foo
  cd "$TEST_DIR"

  run git shadow re-anchor feature-foo@local
  [ "$status" -ne 0 ]
  [ "$(git branch --show-current)" = "feature-foo@local" ]
  [ "$(cat file.txt)" = $'v2\nlocal tweak' ]
}

@test "re-anchor aborts when the public branch is checked out in another worktree" {
  WT_DIR="$(mktemp -d)/wt-feature"
  git worktree add -q "$WT_DIR" feature-foo

  git checkout -q feature-foo@local
  local before="$(git rev-parse feature-foo)"
  run git shadow re-anchor feature-foo@local
  [ "$status" -eq 1 ]
  [[ "$output" == *"$WT_DIR"* ]]
  [[ "$output" == *"detach"* ]]

  # The public ref is unchanged.
  [ "$(git rev-parse feature-foo)" = "$before" ]

  git worktree remove --force "$WT_DIR"
}

@test "re-anchor from a checkout holding the public branch still fast-forwards" {
  # Invoking checkout holds feature-foo — the merge/reset path applies.
  git checkout -q feature-foo
  run git shadow re-anchor feature-foo@local
  [ "$status" -eq 0 ]
  [ "$(git rev-parse feature-foo)" = "$(git rev-parse origin/feature-foo)" ]
}

@test "re-anchor moves the ref when the public branch is checked out nowhere" {
  git checkout -q feature-foo@local
  run git shadow re-anchor feature-foo@local
  [ "$status" -eq 0 ]
  [ "$(git rev-parse feature-foo)" = "$(git rev-parse origin/feature-foo)" ]
}

@test "re-anchor keeps the local public head when it is ahead of remote" {
  # Publish an extra commit so the local public head is ahead of remote.
  echo "local extra" > local-extra.txt
  git add local-extra.txt
  git commit -qm "feat: local extra"
  git shadow feature publish
  local_head="$(git rev-parse feature-foo)"

  # Remote head = local's parent — strictly an ancestor → keep-local leg.
  git -C "$ORIGIN_DIR" update-ref refs/heads/feature-foo "$(git rev-parse feature-foo^)"

  run git shadow re-anchor feature-foo@local
  [ "$status" -eq 0 ]
  [ "$(git rev-parse feature-foo)" = "$local_head" ]
}

@test "re-anchor aborts when the public branch is held by the main worktree" {
  # Main worktree holds feature-foo; invoke re-anchor from a linked worktree.
  git checkout -q feature-foo
  INVOKE_WT="$(mktemp -d)/invoke"
  git worktree add -q "$INVOKE_WT" feature-foo@local

  cd "$INVOKE_WT"
  run git shadow re-anchor feature-foo@local
  cd "$TEST_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TEST_DIR"* ]]

  git worktree remove --force "$INVOKE_WT"
  git checkout -q feature-foo@local
}

@test "re-anchor aborts when the local branch is held by another worktree" {
  git checkout -q main
  git shadow feature start feat-a
  git checkout -q main
  git worktree add -q "$TEST_DIR/wt-a" "feat-a@local"
  run git shadow re-anchor "feat-a@local"
  [ "$status" -eq 1 ]
  [[ "$output" == *"wt-a"* || "$output" == *"worktree"* ]]
}
