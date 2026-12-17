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
  export TOOLKIT_ROOT
  export PATH="$TOOLKIT_ROOT/bin:$PATH"

  git shadow feature start test-feature
  echo "feature code" > feature.txt
  git add feature.txt
  git commit -qm "feat: feature code"
  git shadow feature publish

  # Simulate the feature being merged into main
  git checkout -q main
  git merge -q --no-edit test-feature

  # Return to the local feature branch so feature finish can detect it
  git checkout -q "test-feature@local"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "feature finish exits 0 after feature is merged into develop" {
  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
}

@test "feature finish outputs completion message" {
  run git shadow feature finish --no-pull
  [[ "$output" == *"Feature finished successfully"* ]]
}

@test "feature finish applies public base changes to main@local" {
  git shadow feature finish --no-pull
  git checkout -q "main@local"
  result="$(cat feature.txt)"
  [ "$result" = "feature code" ]
}

@test "feature finish creates a checkpoint on main@local" {
  git shadow feature finish --no-pull
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "feature finish deletes the public feature branch" {
  git shadow feature finish --no-pull
  run git branch --list "test-feature"
  [ -z "$output" ]
}

@test "feature finish deletes the local feature branch" {
  git shadow feature finish --no-pull
  run git branch --list "test-feature@local"
  [ -z "$output" ]
}

@test "feature finish exits 1 when run from the base branch" {
  git checkout -q main
  run git shadow feature finish --no-pull
  [ "$status" -eq 1 ]
}

@test "feature finish exits 1 when base sync has conflicts" {
  # Setup: public base and feature both modified the same file
  git checkout -q main
  git merge -q --no-edit test-feature

  # Commit a conflicting change on main AFTER the feature was merged
  git checkout -q main
  echo "conflicting main change" > feature.txt
  git add feature.txt
  GIT_SHADOW=1 git commit -qm "chore: post-merge change on main"

  # Also put the conflicting content on main@local
  git checkout -q "main@local"
  echo "conflicting local change" > feature.txt
  git add feature.txt
  git commit -qm "chore: conflicting local"

  # Return to feature branch and attempt finish
  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
}

@test "feature finish exits 1 when cherry-picking [MEMORY] conflicts" {
  git checkout -q main
  git merge -q --no-edit test-feature

  # Create a [MEMORY] on the feature that touches a public-tracked file
  git checkout -q "test-feature@local"
  echo "local change" > feature.txt
  git add feature.txt
  git commit -qm "[MEMORY] local change"

  # Modify the same file on main@local independently
  git checkout -q "main@local"
  echo "local base independent" > feature.txt
  git add feature.txt
  git commit -qm "chore: independent change on main@local"

  # Return to feature and attempt finish
  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
}

@test "feature finish merges hunk-key sidecars from base and feature" {
  git shadow config set ANNOTATION_FUZZY_THRESHOLD 0.5 --project-config >/dev/null

  # Public base and local base share a multi-line source.
  git checkout -q main
  cat > feature.txt <<-'EOF'
line1
feature code
line2
EOF
  git add feature.txt
  GIT_SHADOW=1 git commit -q -m "expand feature.txt"

  git checkout -q "main@local"
  git shadow base sync

  # Add a base marker on main@local.
  cat > feature.txt <<-'EOF'
line1
feature code
/// base note
line2
EOF
  git add feature.txt
  git shadow commit -q -m "base note"

  # Add a feature marker on the local feature branch.
  git checkout -q "test-feature@local"
  cat > feature.txt <<-'EOF'
line1
feature code
/// feature note
line2
EOF
  git add feature.txt
  git shadow commit -q -m "feature note"

  # Publish and merge the feature-side public commit — finish refuses to
  # delete a branch that still carries unpublished public work.
  git shadow feature publish
  git checkout -q main && git merge -q --no-edit test-feature
  git checkout -q "test-feature@local"

  # Finish the feature: sidecars should merge by hunk key.
  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  git checkout -q "main@local"
  [ "$(cat feature.txt)" = $'line1\nfeature code\nline2' ]

  run git shadow show --with-annotations feature.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *"/// base note"* ]]
  [[ "$output" == *"/// feature note"* ]]

  # Merged sidecar has two replace sections.
  [ "$(git show HEAD:.git-shadow/annotations/feature.txt | grep -c '### replace')" -eq 2 ]
}

@test "feature finish re-anchors merged sidecars to the final base source" {
  git shadow config set ANNOTATION_FUZZY_THRESHOLD 0.5 --project-config >/dev/null

  # Public base gets a multi-line source.
  git checkout -q main
  cat > feature.txt <<-'EOF'
line1
feature code
line2
EOF
  git add feature.txt
  GIT_SHADOW=1 git commit -q -m "expand feature.txt"

  git checkout -q "main@local"
  git shadow base sync

  # Add a base marker on main@local.
  cat > feature.txt <<-'EOF'
line1
feature code
/// base note
line2
EOF
  git add feature.txt
  git shadow commit -q -m "base note"

  # Public base changes a line inside the hunk.
  git checkout -q main
  cat > feature.txt <<-'EOF'
line1
feature code 2
line2
EOF
  git add feature.txt
  GIT_SHADOW=1 git commit -q -m "change feature code"

  # Feature has a marker on the same hunk.
  git checkout -q "test-feature@local"
  cat > feature.txt <<-'EOF'
line1
feature code
/// feature note
line2
EOF
  git add feature.txt
  git shadow commit -q -m "feature note"

  git shadow feature publish
  # The base moved inside the same hunk, so the merge conflicts; ancestry
  # is all the merged-check needs, so keep the base side.
  git checkout -q main && ( git merge -q --no-edit test-feature || {
    git checkout --ours feature.txt
    git add feature.txt
    GIT_SHADOW=1 git commit -qm "merge test-feature"
  } )
  git checkout -q "test-feature@local"

  # Finish the feature: base sync applies the public change and merges sidecars.
  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  git checkout -q "main@local"
  [ "$(cat feature.txt)" = $'line1\nfeature code 2\nline2' ]

  run git shadow show --with-annotations feature.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *"feature code 2"* ]]
  [[ "$output" == *"/// base note"* ]]
  [[ "$output" == *"/// feature note"* ]]
}

@test "feature finish is safe to re-run" {
  git shadow config set ANNOTATION_FUZZY_THRESHOLD 0.5 --project-config >/dev/null

  # Public base gets a multi-line source.
  git checkout -q main
  cat > feature.txt <<-'EOF'
line1
feature code
line2
EOF
  git add feature.txt
  GIT_SHADOW=1 git commit -q -m "expand feature.txt"

  git checkout -q "main@local"
  git shadow base sync

  # Add a base marker on main@local.
  cat > feature.txt <<-'EOF'
line1
feature code
/// base note
line2
EOF
  git add feature.txt
  git shadow commit -q -m "base note"

  # Add a feature marker on the local feature branch.
  git checkout -q "test-feature@local"
  cat > feature.txt <<-'EOF'
line1
feature code
/// feature note
line2
EOF
  git add feature.txt
  git shadow commit -q -m "feature note"

  # Finish once, keeping branches for the re-run.
  run git shadow feature finish --no-pull --keep-branches
  [ "$status" -eq 0 ]

  # Finish again from the same feature branch; should be idempotent.
  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull --keep-branches
  [ "$status" -eq 0 ]

  git checkout -q "main@local"
  [ "$(cat feature.txt)" = $'line1\nfeature code\nline2' ]

  # The sidecar still has exactly two replace sections, not duplicated.
  [ "$(git show HEAD:.git-shadow/annotations/feature.txt | grep -c '### replace')" -eq 2 ]

  # Only one replayed [MEMORY] for the feature note plus the base [MEMORY].
  [ "$(git log --grep='^\[MEMORY\]' main@local --format='%H' | wc -l)" -eq 2 ]
}

@test "feature finish preserves branches on [MEMORY] conflict" {
  git checkout -q main
  git merge -q --no-edit test-feature

  git checkout -q "test-feature@local"
  echo "local change" > feature.txt
  git add feature.txt
  git commit -qm "[MEMORY] local change"

  git checkout -q "main@local"
  echo "local base independent" > feature.txt
  git add feature.txt
  git commit -qm "chore: independent change on main@local"

  git checkout -q "test-feature@local"
  git shadow feature finish --no-pull 2>/dev/null || true

  git show-ref --verify --quiet "refs/heads/test-feature"
  git show-ref --verify --quiet "refs/heads/test-feature@local"
}

# --- Resumable finish tests (T43) ---------------------------------------------

@test "feature finish pauses on base-diff conflict and supports --continue" {
  # Public base and local base both change the same file after the feature merge.
  git checkout -q main
  echo "public base change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: public base change"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"--continue"* ]]
  [[ "$output" == *"--abort"* ]]

  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]
  grep -q "phase=base-diff" "$state_file"

  # Resolve the conflict to the public version — keeping diverged local
  # content is drift the checkpoint gate refuses (V307).
  echo "public base change" > file.txt
  git add file.txt
  run git shadow feature finish --continue
  [ "$status" -eq 0 ]
  [ ! -f "$state_file" ]

  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "feature finish pauses on [MEMORY] conflict and supports --continue" {
  # The base diff applies cleanly; only the [MEMORY] conflicts.
  git checkout -q "test-feature@local"
  echo "memory change" > file.txt
  git add file.txt
  git commit -qm "[MEMORY] memory change"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"--continue"* ]]

  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]
  grep -q "phase=memory-replay" "$state_file"
  grep -q "conflicted_sha=" "$state_file"

  # Resolve to the public version — diverged local content is drift the
  # checkpoint gate refuses (V307).
  echo "initial" > file.txt
  git add file.txt
  run git shadow feature finish --continue
  [ "$status" -eq 0 ]
  [ ! -f "$state_file" ]

  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "feature finish --abort restores pre-finish head and preserves branches" {
  git checkout -q main
  echo "public base change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: public base change"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"
  before="$(git rev-parse HEAD)"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]

  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]

  run git shadow feature finish --abort
  [ "$status" -eq 0 ]
  [ ! -f "$state_file" ]
  [ "$(git rev-parse main@local)" = "$before" ]
  [[ "$output" == *"file.txt"* ]]
  [[ "$output" == *"git shadow feature finish"* ]]

  git show-ref --verify --quiet "refs/heads/test-feature"
  git show-ref --verify --quiet "refs/heads/test-feature@local"
}

@test "feature finish pause message names conflicting paths and commands" {
  git checkout -q main
  echo "public base change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: public base change"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"file.txt"* ]]
  [[ "$output" == *"git shadow feature finish --continue"* ]]
  [[ "$output" == *"git shadow feature finish --abort"* ]]
}

# --- --mark-applied tests (T44) ------------------------------------------------

@test "feature finish --mark-applied creates provenance-only fresh-authorship commit" {
  git checkout -q "test-feature@local"
  echo "local note" > notes.md
  git add notes.md
  GIT_AUTHOR_NAME='Original Memory Author' \
  GIT_AUTHOR_EMAIL='memory-author@example.com' \
  GIT_AUTHOR_DATE='@1234567890 +0530' \
    git commit -qm "[MEMORY] local note" -m "original body must not copy"
  sha="$(git rev-parse HEAD)"

  run git shadow feature finish --mark-applied "$sha"
  [ "$status" -eq 0 ]

  body="$(git log -1 --format='%b' main@local)"
  [[ "$body" == *"git-shadow-source-memory: $sha"* ]]
  [[ "$body" == *"git-shadow-source-pid:"* ]]
  [[ "$body" != *"original body must not copy"* ]]

  # The provenance assertion is fresh authorship, not a replay.
  [ "$(git log -1 --format='%an' main@local)" = "Test User" ]
  [ "$(git log -1 --format='%ae' main@local)" = "test@example.com" ]
  [ "$(git log -1 --format='%at' main@local)" != "1234567890" ]
  [ "$(git log -1 --format='%cn' main@local)" = "Test User" ]

  # The commit is empty: no tree changes relative to its parent.
  diff="$(git diff-tree --no-commit-id -r main@local | wc -l)"
  [ "$diff" -eq 0 ]
}

@test "feature finish --mark-applied updates paused state" {
  git checkout -q "test-feature@local"
  echo "memory change" > file.txt
  git add file.txt
  git commit -qm "[MEMORY] memory change"
  sha="$(git rev-parse HEAD)"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  git shadow feature finish --no-pull 2>/dev/null || true

  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]
  grep -q "conflicted_sha=$sha" "$state_file"

  run git shadow feature finish --mark-applied "$sha"
  [ "$status" -eq 0 ]

  # The marker commit is the new pre-finish head and the sha is removed.
  new_head="$(git rev-parse main@local)"
  grep -q "pre_finish_head=$new_head" "$state_file"
  ! grep -q "conflicted_sha=$sha" "$state_file"
  ! grep -q "remaining_shas=$sha" "$state_file"
}

# --- T51 regression tests ------------------------------------------------------

@test "feature finish --mark-applied on conflicted [MEMORY] then --continue finishes" {
  # Base diff applies cleanly; the [MEMORY] replay conflicts.
  git checkout -q "test-feature@local"
  echo "memory change" > file.txt
  git add file.txt
  git commit -qm "[MEMORY] memory change"
  sha="$(git rev-parse HEAD)"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"--continue"* ]]

  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]
  grep -q "phase=memory-replay" "$state_file"
  grep -q "conflicted_sha=$sha" "$state_file"

  # Resolve the conflict to the public version and record it — the
  # mark-applied path never commits the resolution, so the committed
  # divergence must be dropped explicitly or the checkpoint gate refuses.
  echo "initial" > file.txt
  git add file.txt
  git commit -qm "chore: resolve file.txt to public"

  run git shadow feature finish --mark-applied "$sha"
  [ "$status" -eq 0 ]

  # The record commit is empty and carries the provenance trailers.
  new_head="$(git rev-parse main@local)"
  body="$(git log -1 --format='%b' main@local)"
  [[ "$body" == *"git-shadow-source-memory: $sha"* ]]
  [[ "$body" == *"git-shadow-source-pid:"* ]]
  diff_count="$(git diff-tree --no-commit-id -r "$new_head^" "$new_head" | wc -l)"
  [ "$diff_count" -eq 0 ]

  # State file was updated.
  grep -q "pre_finish_head=$new_head" "$state_file"
  ! grep -q "conflicted_sha=$sha" "$state_file"
  ! grep -q "remaining_shas=$sha" "$state_file"

  run git shadow feature finish --continue
  [ "$status" -eq 0 ]
  [ ! -f "$state_file" ]

  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "feature finish re-run after --continue is idempotent" {
  git checkout -q "test-feature@local"
  echo "memory change" > file.txt
  git add file.txt
  git commit -qm "[MEMORY] memory change"
  sha="$(git rev-parse HEAD)"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  git shadow feature finish --no-pull 2>/dev/null || true

  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]

  echo "initial" > file.txt
  git add file.txt
  git commit -qm "chore: resolve file.txt to public"

  git shadow feature finish --mark-applied "$sha"
  git shadow feature finish --continue --keep-branches

  # Re-run finish from the local feature branch.
  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull --keep-branches
  [ "$status" -eq 0 ]

  # Only one [MEMORY] record commit exists on the local base.
  [ "$(git log --grep='^\[MEMORY\]' main@local --format='%H' | wc -l)" -eq 1 ]
}

@test "feature finish --continue re-anchors sidecars from resolved working tree" {
  git shadow config set ANNOTATION_FUZZY_THRESHOLD 0.5 --project-config >/dev/null

  # Public base gets a multi-line source.
  git checkout -q main
  cat > feature.txt <<-'EOF'
line1
feature code
line2
EOF
  git add feature.txt
  GIT_SHADOW=1 git commit -q -m "expand feature.txt"

  # Local base adds a base marker via sidecar.
  git checkout -q "main@local"
  git shadow base sync
  cat > feature.txt <<-'EOF'
line1
feature code
/// base note
line2
EOF
  git add feature.txt
  git shadow commit -q -m "base note"

  # Public base changes a line inside the hunk.
  git checkout -q main
  cat > feature.txt <<-'EOF'
line1
feature code 2
line2
EOF
  git add feature.txt
  GIT_SHADOW=1 git commit -q -m "change feature code"

  # Local base syncs the public change and re-anchors the base sidecar.
  git checkout -q "main@local"
  git shadow base sync

  # Feature [MEMORY] with both a source change and a sidecar.
  git checkout -q "test-feature@local"
  cat > feature.txt <<-'EOF'
line1
feature code
line2
EOF
  git add feature.txt
  git commit -q -m "local: prep"

  git shadow feature publish
  git checkout -q main && ( git merge -q --no-edit test-feature || {
    git checkout --ours feature.txt
    git add feature.txt
    GIT_SHADOW=1 git commit -qm "merge test-feature"
  } )
  git checkout -q "test-feature@local"

  mkdir -p .git-shadow/annotations
  cat > feature.txt <<-'EOF'
line1
feature content
/// feature note
line2
EOF
  python3 "$TOOLKIT_ROOT/lib/annotations.py" extract \
    --source feature.txt \
    --pattern-triple '^\s*///' \
    --extract-triple 1 --extract-local 0 \
    --clean-out /tmp/clean_feature.txt \
    --records-out .git-shadow/annotations/feature.txt \
    --meta-out /tmp/feature_meta.txt
  git add -f feature.txt .git-shadow/annotations/feature.txt
  GIT_SHADOW=1 git commit -qm "[MEMORY] feature note"

  # Finish pauses on the [MEMORY] source conflict.
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]

  # Resolve the conflict by keeping the local base (HEAD) version.
  git checkout --ours -- feature.txt
  git add feature.txt

  run git shadow feature finish --continue
  [ "$status" -eq 0 ]

  git checkout -q "main@local"
  [ "$(cat feature.txt)" = $'line1\nfeature code 2\nline2' ]

  # The feature note is rendered in the resolved source.
  run git shadow show --with-annotations feature.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *"feature code 2"* ]]
  [[ "$output" == *"/// feature note"* ]]
}

@test "feature finish refuses to run while a sync is paused" {
  echo "mode=feature" > .git/git-shadow-sync
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"sync"* ]]
}

@test "feature finish accepts a squash-merged feature" {
  # Replace the normal merge from setup with a squash merge: the feature's
  # changes land on main in a new commit, but test-feature is not an ancestor.
  git checkout -q main
  git reset -q --hard HEAD^1
  git merge -q --squash test-feature
  GIT_SHADOW=1 git commit -qm "squash: test-feature"

  ! git merge-base --is-ancestor test-feature main
  [ "$(git rev-parse test-feature^{tree})" != "" ]
  # The feature's public tree is contained in main (same file, same content).
  [ "$(git show main:feature.txt)" = "feature code" ]

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
  [[ "$output" == *"Feature finished successfully"* ]]

  git checkout -q "main@local"
  [ "$(cat feature.txt)" = "feature code" ]
  run git branch --list "test-feature" "test-feature@local"
  [ -z "$output" ]
}

# --- T53 regression tests ------------------------------------------------------

@test "feature finish --continue base-diff staging tolerates ignored .git-shadow.env" {
  # `git add -A -- . ':(exclude).git-shadow.env'` exits 1 when the excluded
  # path is ignored, killing the top-level --continue staging under set -e.
  printf '.git-shadow.env\n' > .gitignore
  printf 'LOCAL_SUFFIX="@local"\n' > .git-shadow.env

  git checkout -q main
  echo "public base change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: public base change"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  git shadow feature finish --no-pull 2>/dev/null || true
  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]
  grep -q "phase=base-diff" "$state_file"

  echo "public base change" > file.txt
  git add file.txt
  run git shadow feature finish --continue
  [ "$status" -eq 0 ]
  [ ! -f "$state_file" ]
}

@test "feature finish --continue memory-replay staging tolerates ignored .git-shadow.env" {
  printf '.git-shadow.env\n' > .gitignore
  printf 'LOCAL_SUFFIX="@local"\n' > .git-shadow.env

  git checkout -q "test-feature@local"
  echo "memory change" > file.txt
  git add file.txt
  git commit -qm "[MEMORY] memory change"

  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  git shadow feature finish --no-pull 2>/dev/null || true
  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]
  grep -q "phase=memory-replay" "$state_file"

  echo "initial" > file.txt
  git add file.txt
  run git shadow feature finish --continue
  [ "$status" -eq 0 ]
  [ ! -f "$state_file" ]
}

@test "feature finish [MEMORY] replay succeeds with ignored .git-shadow.env present" {
  # An ignored project config file must not break staging during replay:
  # `git add -A -- . ':(exclude).git-shadow.env'` exits 1 when the excluded
  # path is ignored, which kills finish_commit_memory under set -e.
  printf '.git-shadow.env\n' > .gitignore
  printf 'LOCAL_SUFFIX="@local"\n' > .git-shadow.env

  git checkout -q "test-feature@local"
  echo "local note" > notes.md
  git add notes.md
  git commit -qm "[MEMORY] local note"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]

  # The replayed [MEMORY] carries provenance trailers.
  body="$(git log -1 --format='%b' main@local~1)"
  [[ "$body" == *"git-shadow-source-memory:"* ]]
}

@test "feature finish --continue refuses while a sync is in progress" {
  touch "$(git rev-parse --git-dir)/git-shadow-sync"
  run git shadow feature finish --continue
  [ "$status" -ne 0 ]
  [[ "$output" == *"git-shadow sync is in progress"* ]]
}

@test "feature finish --abort refuses while a sync is in progress" {
  touch "$(git rev-parse --git-dir)/git-shadow-sync"
  run git shadow feature finish --abort
  [ "$status" -ne 0 ]
  [[ "$output" == *"git-shadow sync is in progress"* ]]
}

@test "feature finish --mark-applied refuses while a sync is in progress" {
  touch "$(git rev-parse --git-dir)/git-shadow-sync"
  run git shadow feature finish --mark-applied deadbeef
  [ "$status" -ne 0 ]
  [[ "$output" == *"git-shadow sync is in progress"* ]]
}

# ---------------------------------------------------------------------------
# Named mode: git shadow feature finish <name>
# ---------------------------------------------------------------------------

@test "feature finish <name> from the local base finishes the feature" {
  git checkout -q "main@local"
  run git shadow feature finish test-feature --no-pull
  [ "$status" -eq 0 ]
  run git branch --list "test-feature"
  [ -z "$output" ]
  run git branch --list "test-feature@local"
  [ -z "$output" ]
}

@test "feature finish <name> from the public base works" {
  git checkout -q main
  run git shadow feature finish test-feature --no-pull
  [ "$status" -eq 0 ]
  run git branch --list "test-feature"
  [ -z "$output" ]
}

@test "feature finish <name> aborts when run from a feature branch" {
  run git shadow feature finish test-feature --no-pull
  [ "$status" -eq 1 ]
  [[ "$output" == *"main"* ]]
}

@test "feature finish <name> aborts on an unknown name" {
  git checkout -q "main@local"
  run git shadow feature finish nope --no-pull
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not exist"* ]]
}

@test "feature finish <name> cannot target the base branch" {
  git checkout -q "main@local"
  run git shadow feature finish main --no-pull
  [ "$status" -eq 1 ]
}

@test "feature finish <name> is rejected together with --continue" {
  git checkout -q "main@local"
  run git shadow feature finish test-feature --continue
  [ "$status" -eq 1 ]
}

@test "feature finish --keep-worktree keeps the @local branch without a worktree" {
  run git shadow feature finish --no-pull --keep-worktree
  [ "$status" -eq 0 ]
  git show-ref --verify --quiet "refs/heads/test-feature@local"
  run git branch --list "test-feature"
  [ -z "$output" ]
}

@test "feature finish from a subdirectory inherits patch sidecar and memory content" {
  echo "local overlay" >> file.txt
  git shadow local add file.txt >/dev/null 2>&1

  mkdir -p subdir
  cd subdir
  run git shadow feature finish --no-pull
  cd ..
  [ "$status" -eq 0 ]

  # The patch sidecar is inherited by the local base.
  git cat-file -e "main@local:.git-shadow/patches/file.txt.patch"
  # The transaction's reapply restored the working-tree overlay.
  grep -q "local overlay" file.txt
}

@test "feature finish inherits a nested annotation sidecar when the base lacks its directory" {
  # A source file that exists only on the local base gives the sidecar merge
  # something to re-anchor against.
  git checkout -q main@local
  mkdir -p sub
  printf 'base source\n' > sub/app.js
  git add sub/app.js
  git commit -qm "[MEMORY] base nested source"

  git checkout -q "test-feature@local"
  mkdir -p .git-shadow/annotations/sub
  cat > .git-shadow/annotations/sub/app.js <<-'EOF2'
## hunk k1
### search
base source
### replace
base source
/// nested note
EOF2
  git add -f .git-shadow/annotations/sub/app.js
  git commit -qm "[MEMORY] nested sidecar"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  git cat-file -e "main@local:.git-shadow/annotations/sub/app.js"
}

# Build an origin remote where test-feature was rewritten (new content)
# and squash-merged into main; the local test-feature ref stays stale.
_ff_origin_rewritten_merge() {
  ORIGIN_DIR="$(mktemp -d)"
  git clone -q --bare . "$ORIGIN_DIR"
  git remote add origin "$ORIGIN_DIR"
  GIT_SHADOW=1 git push -q origin main
  GIT_SHADOW=1 git push -q origin test-feature

  REMOTE_WORK="$(mktemp -d)"
  git clone -q "$ORIGIN_DIR" "$REMOTE_WORK"
  git -C "$REMOTE_WORK" config core.hooksPath "$(git -C "$REMOTE_WORK" rev-parse --path-format=absolute --git-common-dir)/hooks"
  (
    cd "$REMOTE_WORK"
    git config user.name "Test User"
    git config user.email "test@example.com"
    git checkout -q test-feature
    echo "rewritten feature code" > feature.txt
    git add feature.txt
    git commit -q --amend -m "feat: feature code (rewritten)"
    git push -q --force origin test-feature

    # Squash-merge the rewritten feature into main so no local feature
    # sha is an ancestor of main and the trees differ.
    git checkout -q main
    git reset -q --hard HEAD^
    git merge -q --squash test-feature
    git commit -qm "merge rewritten test-feature"
    git push -q --force origin main
  )

  git fetch -q origin
  git checkout -q main
  git reset -q --hard origin/main
  git checkout -q "test-feature@local"
}

_ff_cleanup_origin() {
  rm -rf "$ORIGIN_DIR" "$REMOTE_WORK"
}

@test "finish merged-check prints differing paths and re-anchor hint for a rewritten remote head" {
  _ff_origin_rewritten_merge

  run git shadow feature finish --no-pull
  _ff_cleanup_origin
  [ "$status" -eq 1 ]
  [[ "$output" == *"differs at 'feature.txt'"* ]]
  [[ "$output" == *"re-anchor"* ]]
}

@test "finish merged-check names git branch -f recipe when the remote branch is gone" {
  _ff_origin_rewritten_merge
  # Delete on the remote side so the local tracking ref survives — a
  # `git push --delete` would prune it too, which a real remote-side
  # deletion never does.
  git -C "$ORIGIN_DIR" update-ref -d refs/heads/test-feature

  run git shadow feature finish --no-pull
  _ff_cleanup_origin
  [ "$status" -eq 1 ]
  [[ "$output" == *"git branch -f"* ]]
  [[ "$output" != *"re-anchor"* ]]
}

@test "finish merged-check keeps the plain message for a never-pushed feature" {
  ORIGIN_DIR="$(mktemp -d)"
  git clone -q --bare . "$ORIGIN_DIR"
  git remote add origin "$ORIGIN_DIR"
  GIT_SHADOW=1 git push -q origin main

  # Unmerge locally so the merged-check fails.
  git checkout -q main
  git reset -q --hard HEAD^
  git checkout -q "test-feature@local"

  run git shadow feature finish --no-pull
  rm -rf "$ORIGIN_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Merge it first"* ]]
  [[ "$output" != *"re-anchor"* ]]
  [[ "$output" != *"git branch -f"* ]]
}

@test "finish merged-check keeps the plain message when local public head is ahead of remote" {
  ORIGIN_DIR="$(mktemp -d)"
  git clone -q --bare . "$ORIGIN_DIR"
  git remote add origin "$ORIGIN_DIR"
  GIT_SHADOW=1 git push -q origin main
  GIT_SHADOW=1 git push -q origin test-feature
  git fetch -q origin

  # Local public branch ahead of the remote head; feature unmerged.
  git checkout -q main
  git reset -q --hard HEAD^
  git checkout -q test-feature
  echo "extra" > extra.txt
  git add extra.txt
  GIT_SHADOW=1 git commit -qm "feat: extra commit"
  git checkout -q "test-feature@local"

  run git shadow feature finish --no-pull
  rm -rf "$ORIGIN_DIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Merge it first"* ]]
  [[ "$output" != *"re-anchor"* ]]
  [[ "$output" != *"git branch -f"* ]]
}

@test "finish merged-check keeps the plain message when the remote probe fails" {
  git remote add origin /nonexistent-ff-probe

  # Unmerge locally so the merged-check fails.
  git checkout -q main
  git reset -q --hard HEAD^
  git checkout -q "test-feature@local"

  run git shadow feature finish --no-pull
  [ "$status" -eq 1 ]
  [[ "$output" == *"Merge it first"* ]]
  [[ "$output" != *"re-anchor"* ]]
  [[ "$output" != *"git branch -f"* ]]
}

@test "finish merged-check keeps the plain message for a genuinely unmerged feature" {
  git checkout -q main
  git reset -q --hard HEAD^
  git checkout -q "test-feature@local"

  run git shadow feature finish --no-pull
  [ "$status" -eq 1 ]
  [[ "$output" == *"Merge it first"* ]]
  [[ "$output" != *"re-anchor"* ]]
  [[ "$output" != *"git branch -f"* ]]
}

@test "feature finish aborts when local-base checkout is refused" {
  # .gitignore tracked on main@local but untracked+different on
  # test-feature@local -> checkout main@local refuses (untracked overwrite).
  git checkout -q "main@local"
  echo "base ignores" > .gitignore
  git add .gitignore
  git commit -qm "chore: base ignores"
  git checkout -q "test-feature@local"
  echo "feature ignores" > .gitignore

  before="$(git rev-parse test-feature@local)"
  run git shadow feature finish --no-pull
  [ "$status" -eq 1 ]
  [ "$(git rev-parse test-feature@local)" = "$before" ]
  [[ "$(git log -1 --format='%s' test-feature@local)" != "[SYNC]"* ]]
}

# --- B66: atomic apply rollback + checkpoint containment gate -----------

@test "feature finish pauses with atomic-rollback message on delete-vs-modify net diff" {
  # Public file exists at the base checkpoint; a local edit makes the
  # delete's preimage mismatch → git apply --3way fails atomically.
  git checkout -q main
  echo "v0" > legacy.sh
  git add legacy.sh
  GIT_SHADOW=1 git commit -qm "chore: add legacy.sh"

  git checkout -q "main@local"
  git shadow base sync >/dev/null
  echo "local v1" > legacy.sh
  git add legacy.sh
  git commit -qm "chore: local legacy tweak"

  git checkout -q main
  git rm -q legacy.sh
  echo "public file change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: delete legacy.sh"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"rolled back"* ]]
  [[ "$output" != *"Resolve the conflicts"* ]]
  [[ "$output" == *"git shadow feature finish --continue"* ]]
  [[ "$output" == *"git shadow feature finish --abort"* ]]

  # Atomic rollback: nothing applied, nothing unmerged.
  [ -z "$(git status --porcelain)" ]
  [ -z "$(git ls-files -u)" ]
  [ "$(cat legacy.sh)" = "local v1" ]

  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]
  grep -q "phase=base-diff" "$state_file"
}

@test "feature finish --continue refuses an empty stage after atomic rollback" {
  git checkout -q main
  echo "v0" > legacy.sh
  git add legacy.sh
  GIT_SHADOW=1 git commit -qm "chore: add legacy.sh"

  git checkout -q "main@local"
  git shadow base sync >/dev/null
  echo "local v1" > legacy.sh
  git add legacy.sh
  git commit -qm "chore: local legacy tweak"

  git checkout -q main
  git rm -q legacy.sh
  echo "public file change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: delete legacy.sh"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]

  run git shadow feature finish --continue
  [ "$status" -ne 0 ]
  [[ "$output" == *"No resolved changes"* ]]

  # No checkpoint claimed a sync that never happened; state stays paused.
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" != "[CHECKPOINT]"* ]]
  state_file="$(git rev-parse --git-dir)/git-shadow-finish"
  [ -f "$state_file" ]
  grep -q "phase=base-diff" "$state_file"
}

@test "feature finish --continue completes after manual resolution of atomic rollback" {
  git checkout -q main
  echo "v0" > legacy.sh
  git add legacy.sh
  GIT_SHADOW=1 git commit -qm "chore: add legacy.sh"

  git checkout -q "main@local"
  git shadow base sync >/dev/null
  echo "local v1" > legacy.sh
  git add legacy.sh
  git commit -qm "chore: local legacy tweak"

  git checkout -q main
  git rm -q legacy.sh
  echo "public file change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: delete legacy.sh"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]

  # The delete-vs-modify resolution: drop the diverged local copy, and
  # land the range's other public change that rolled back with it.
  git rm -q legacy.sh
  git checkout -q main -- file.txt
  run git shadow feature finish --continue
  [ "$status" -eq 0 ]
  ! git ls-tree -r --name-only "main@local" | grep -q '^legacy\.sh$'
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "feature finish refuses to checkpoint over drift on the base pair" {
  git checkout -q "main@local"
  echo "local base change" > file.txt
  git add file.txt
  git commit -qm "chore: local base change"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"file.txt"* ]]
  [[ "$output" == *"local add"* ]]

  # No false checkpoint; the feature pair survives for the retry.
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" != "[CHECKPOINT]"* ]]
  git show-ref --verify --quiet "refs/heads/test-feature"
}

@test "feature finish checkpoints past a sidecar-covered divergence" {
  git checkout -q "main@local"
  echo "local base change" > file.txt
  git shadow local add file.txt >/dev/null
  # Commit the divergence under the sidecar — covered committed drift is
  # exempt (the sidecar records it as designed local state).
  GIT_SHADOW=1 git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: pin local change"

  git checkout -q "test-feature@local"
  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
  git log --format='%s' -3 "main@local" | grep -q '^\[CHECKPOINT\]'
  [ "$(cat file.txt)" = "local base change" ]
}

@test "feature finish aborts when worktree enumeration fails" {
  # The stub lives under .git/ so it stays invisible to the worktree scan.
  mkdir -p .git/fakebin
  cat > .git/fakebin/git <<SH
#!/bin/sh
while [ "\$1" = "-C" ]; do shift 2; done
if [ "\$1" = "worktree" ] && [ "\$2" = "list" ]; then exit 1; fi
exec "$(command -v git)" "\$@"
SH
  chmod +x .git/fakebin/git

  # Invoke the leaf directly: `git` rewrites PATH for external subcommands,
  # so the stub is only reachable bypassing the `git shadow` dispatcher.
  run env PATH="$TEST_DIR/.git/fakebin:$PATH" "$TOOLKIT_ROOT/commands/feature/finish.sh" --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unable to enumerate worktrees"* ]]
}

@test "feature finish resolves the feature worktree under --separate-git-dir" {
  # Re-init in place under --separate-git-dir: the main worktree's registry
  # record is the common git dir, not the checkout root.
  rm -rf .git
  git init -q --separate-git-dir "$TEST_DIR-gitdir" "$TEST_DIR"
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"
  git symbolic-ref HEAD refs/heads/main
  git add -A && git commit -qm "initial"

  git shadow feature start test-feature
  echo "sgd feature code" > sgd-feature.txt
  git add sgd-feature.txt
  git commit -qm "feat: sgd feature code"
  git shadow feature publish
  git checkout -q main
  git merge -q --no-edit test-feature
  git checkout -q "test-feature@local"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
}

@test "named feature finish from a --separate-git-dir main checkout passes base exclusivity" {
  rm -rf .git
  git init -q --separate-git-dir "$TEST_DIR-gitdir" "$TEST_DIR"
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"
  git symbolic-ref HEAD refs/heads/main
  git add -A && git commit -qm "initial"

  git shadow feature start test-feature
  echo "sgd feature code" > sgd-feature.txt
  git add sgd-feature.txt
  git commit -qm "feat: sgd feature code"
  git shadow feature publish
  git checkout -q main
  git merge -q --no-edit test-feature

  # The invoking checkout holds the local base; the registry record for it
  # is the git dir, which must not read as "another worktree" holding it.
  git checkout -q "main@local"
  run git shadow feature finish test-feature --no-pull
  [ "$status" -eq 0 ]
}

@test "feature finish refuses on uncommitted files under worktree .git-shadow/" {
  # Ignore .git-shadow/ the way the toolkit repo's own .gitignore does —
  # ignored files are invisible to the dirt classifier and the untracked
  # enum, and 'git worktree remove' silently deletes them.
  echo ".git-shadow/" >> .git/info/exclude
  git checkout -q "main@local"
  git worktree add -q "$TEST_DIR/wt-feat" "test-feature@local"
  mkdir -p "$TEST_DIR/wt-feat/.git-shadow/patches"
  echo "hand-made" > "$TEST_DIR/wt-feat/.git-shadow/patches/notes.patch"

  run git shadow feature finish test-feature --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *".git-shadow/"* ]]
  [ -f "$TEST_DIR/wt-feat/.git-shadow/patches/notes.patch" ]
}

@test "feature finish ignores index-committed files under worktree .git-shadow/" {
  echo ".git-shadow/" >> .git/info/exclude
  git checkout -q "main@local"
  git worktree add -q "$TEST_DIR/wt-feat" "test-feature@local"
  mkdir -p "$TEST_DIR/wt-feat/.git-shadow/patches"
  echo "kept" > "$TEST_DIR/wt-feat/.git-shadow/patches/notes.patch"
  git -C "$TEST_DIR/wt-feat" add -f ".git-shadow/patches/notes.patch"
  git -C "$TEST_DIR/wt-feat" commit -qm "[MEMORY] worktree sidecar"

  run git shadow feature finish test-feature --no-pull
  [ "$status" -eq 0 ]
}

@test "feature finish refuses a never-published feature with a publishable backlog" {
  # feature-2's public branch never moves past its start head, so the
  # merged-check ancestry probe passes trivially while @local-only work
  # would be silently discarded by the branch delete.
  git checkout -q "main@local"
  git shadow feature start feature-2
  echo wip > wip.txt && git add wip.txt && git commit -qm "feat: wip"

  git checkout -q "main@local"
  run git shadow feature finish feature-2 --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"publishable"* ]]
  [[ "$output" == *"feature publish"* ]]
  git rev-parse --verify "feature-2@local" >/dev/null
}

@test "feature finish refuses leftover publishable commits after a merge" {
  git checkout -q "main@local"
  git shadow feature start feature-2
  echo wip > wip.txt && git add wip.txt && git commit -qm "feat: wip"
  git shadow feature publish
  git checkout -q main && git merge -q --no-edit feature-2
  git checkout -q "feature-2@local"
  echo more > more.txt && git add more.txt && git commit -qm "feat: more"

  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"publishable"* ]]
  git rev-parse --verify "feature-2@local" >/dev/null
}

@test "feature finish --keep-branches bypasses the publishable-backlog guard" {
  git checkout -q "main@local"
  git shadow feature start feature-2
  echo wip > wip.txt && git add wip.txt && git commit -qm "feat: wip"

  git checkout -q "main@local"
  run git shadow feature finish feature-2 --no-pull --keep-branches
  [ "$status" -eq 0 ]
  git rev-parse --verify "feature-2@local" >/dev/null
}

@test "feature finish --keep-worktree bypasses the publishable-backlog guard" {
  git checkout -q "main@local"
  git shadow feature start feature-2
  echo wip > wip.txt && git add wip.txt && git commit -qm "feat: wip"

  git checkout -q "main@local"
  run git shadow feature finish feature-2 --no-pull --keep-worktree
  [ "$status" -eq 0 ]
  git rev-parse --verify "feature-2@local" >/dev/null
}

@test "feature finish refuses when the local feature branch has no checkpoint" {
  # A hand-made pair whose @local predates any [CHECKPOINT]: the backlog
  # is uncomputable, so finish must refuse rather than assume zero.
  local first
  first="$(git rev-list --max-parents=0 main)"
  git branch feature-3 main
  git branch "feature-3@local" "$first"

  git checkout -q "main@local"
  run git shadow feature finish feature-3 --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"checkpoint"* || "$output" == *"CHECKPOINT"* ]]
  git rev-parse --verify "feature-3@local" >/dev/null
}

@test "feature finish refuses when the publishable backlog is uncomputable" {
  git checkout -q "main@local"
  git shadow feature start feature-2
  echo wip > wip.txt && git add wip.txt && git commit -qm "feat: wip"

  # Fail the ranged rev-list so check_publishable_count returns non-zero;
  # the leaf is invoked directly because git rewrites PATH around the
  # dispatcher.
  mkdir -p .git/fakebin
  cat > .git/fakebin/git <<SH
#!/bin/sh
while [ "\$1" = "-C" ]; do shift 2; done
for a in "\$@"; do case "\$a" in *..*) exit 1;; esac; done
exec "$(command -v git)" "\$@"
SH
  chmod +x .git/fakebin/git

  run env PATH="$TEST_DIR/.git/fakebin:$PATH" "$TOOLKIT_ROOT/commands/feature/finish.sh" --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *"backlog"* || "$output" == *"publishable"* ]]
  git rev-parse --verify "feature-2@local" >/dev/null
}

@test "feature finish normalizes a non-ASCII replayed memory subject and informs" {
  echo "note" > notes.md
  git add notes.md
  bad_subject=$(printf '[MEMORY] caf\xc3\xa9 reasoning')
  git commit -qm "$bad_subject"
  local mem_sha
  mem_sha="$(git rev-parse HEAD)"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
  [[ "$output" == *"$mem_sha"* ]]

  git checkout -q main@local
  local replayed
  replayed="$(git log --format='%H %s' main@local | grep 'reasoning' | head -1 | cut -d' ' -f2-)"
  [ "$replayed" = "[MEMORY] caf reasoning" ]

  # Provenance trailers survive normalization intact; terminal matching wins.
  local replayed_sha replayed_body
  replayed_sha="$(git log --format='%H %s' main@local | awk '/reasoning/ {print $1; exit}')"
  replayed_body="$(git log -1 --format='%b' "$replayed_sha" | grep 'git-shadow-source-memory' | tail -1)"
  [[ "$replayed_body" == *"git-shadow-source-memory: $mem_sha"* ]]
}

@test "feature finish replays an ASCII memory subject byte-identical and silent" {
  echo "note" > notes.md
  git add notes.md
  git commit -qm "[MEMORY] plain ascii reasoning"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
  [[ "$output" != *"normalized"* ]]

  git checkout -q main@local
  local replayed
  replayed="$(git log --format='%s' main@local | grep 'reasoning' | head -1)"
  [ "$replayed" = "[MEMORY] plain ascii reasoning" ]
}

@test "feature finish replays a newline-carrying memory subject single-line" {
  echo "note" > notes.md
  git add notes.md
  # Commit with a multiline -m creates a single-line subject plus body;
  # a true newline in the subject is only possible via commit-tree, so
  # simulate the legacy shape directly.
  local tree parent blob_commit
  tree="$(git write-tree)"
  parent="$(git rev-parse HEAD)"
  blob_commit="$(printf '[MEMORY] subject-line-one\nline-two-inject\n\nbody' | git commit-tree "$tree" -p "$parent")"
  git reset -q --hard "$blob_commit"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  git checkout -q main@local
  local replayed
  replayed="$(git log --format='%s' main@local | grep 'subject-line-one' | head -1)"
  [ "$replayed" = "[MEMORY] subject-line-one line-two-inject" ]
}

@test "feature finish --mark-applied normalizes a non-ASCII copied subject and informs" {
  git checkout -q "test-feature@local"
  echo "local note" > notes.md
  git add notes.md
  local bad_subject
  bad_subject=$(printf '[MEMORY] caf\xc3\xa9 note')
  git commit -qm "$bad_subject"
  sha="$(git rev-parse HEAD)"

  run git shadow feature finish --mark-applied "$sha"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ormalized"* ]]

  local copied
  copied="$(git log -1 --format='%s' main@local)"
  [ "$copied" = "[MEMORY] caf note" ]
}

# --- Memory replay fidelity regression fixtures ------------------------------

_ff_patch_id() {
  local sha="$1" diff patchid
  diff="$(git show --format=email --no-color "$sha" 2>/dev/null)" || return 1
  patchid="$(printf '%s\n' "$diff" | git patch-id --stable 2>/dev/null)" || return 1
  printf '%s\n' "$patchid" | awk '{print $1}'
}

# Extract the commit message after the raw object header terminator. The
# separator line itself is removed; output keeps the remaining bytes as lines.
_ff_message_file() {
  local sha="$1" out="$2" raw="${2}.raw"
  git cat-file commit "$sha" > "$raw"
  sed -n '/^$/,$p' "$raw" | tail -n +2 > "$out"
  rm -f "$raw"
}

_ff_author_line_file() {
  local sha="$1" out="$2"
  git cat-file commit "$sha" | sed -n '/^author /p' > "$out"
}

_ff_encoding_value() {
  git cat-file commit "$1" | sed -n 's/^encoding //p' | head -n 1
}

_ff_find_replay() {
  local source_sha="$1" commit trailer
  while IFS= read -r commit; do
    trailer="$(git log -1 --format='%b' "$commit" 2>/dev/null | grep '^git-shadow-source-memory:' | tail -n 1 || true)"
    if [[ "$trailer" == "git-shadow-source-memory: $source_sha" ]]; then
      printf '%s\n' "$commit"
      return 0
    fi
  done < <(git log --format='%H' main@local)
  return 1
}

_ff_append_expected_trailers() {
  local out="$1" source_sha="$2" pid
  printf 'git-shadow-source-memory: %s\n' "$source_sha" >> "$out"
  pid="$(_ff_patch_id "$source_sha")"
  if [[ -n "$pid" ]]; then
    printf 'git-shadow-source-pid: %s\n' "$pid" >> "$out"
  fi
}

# Build the exact replay message expected for a normalized subject plus a
# byte-file body. A missing trailing LF gains exactly one delimiter LF.
_ff_expected_replay_message() {
  local out="$1" subject="$2" body_file="$3" source_sha="$4" last_hex
  printf '%s\n\n' "$subject" > "$out"
  if [[ -n "$body_file" && -s "$body_file" ]]; then
    cat "$body_file" >> "$out"
    last_hex="$(tail -c 1 "$body_file" | od -An -tx1 | tr -d ' \n')"
    [[ "$last_hex" != "0a" ]] && printf '\n' >> "$out"
  fi
  _ff_append_expected_trailers "$out" "$source_sha"
}

_ff_assert_replay_message() {
  local replay_sha="$1" subject="$2" body_file="$3" source_sha="$4"
  local actual expected
  actual="$(mktemp)"
  expected="$(mktemp)"
  _ff_message_file "$replay_sha" "$actual"
  _ff_expected_replay_message "$expected" "$subject" "$body_file" "$source_sha"
  cmp "$expected" "$actual"
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    printf '%s\n' '--- expected bytes ---' >&2
    od -An -tx1 -c "$expected" | head -30 >&2
    printf '%s\n' '--- actual bytes ---' >&2
    od -An -tx1 -c "$actual" | head -30 >&2
  fi
  rm -f "$expected" "$actual"
  return "$rc"
}

# Forge a commit object without git's commit-message validation/encoding
# normalization. The caller stages any desired tree change first.
_ff_forge_commit_object() {
  local parent="$1" msg_file="$2" encoding="$3" author_line="$4"
  local tree raw sha
  tree="$(git write-tree)"
  raw="$(mktemp)"
  printf 'tree %s\n' "$tree" > "$raw"
  printf 'parent %s\n' "$parent" >> "$raw"
  printf 'author %s\n' "$author_line" >> "$raw"
  printf 'committer Test User <test@example.com> 1700000000 +0000\n' >> "$raw"
  [[ -n "$encoding" ]] && printf 'encoding %s\n' "$encoding" >> "$raw"
  printf '\n' >> "$raw"
  cat "$msg_file" >> "$raw"
  sha="$(git hash-object -t commit -w --literally --stdin < "$raw")"
  rm -f "$raw"
  printf '%s\n' "$sha"
}

_ff_forge_memory_on_branch() {
  local tag="$1" msg_file="$2" encoding="${3:-}" author_line="${4:-Test User <test@example.com> 1700000000 +0000}"
  local parent sha
  printf 'note %s\n' "$tag" > "forge-$tag.txt"
  git add "forge-$tag.txt"
  parent="$(git rev-parse HEAD)"
  sha="$(_ff_forge_commit_object "$parent" "$msg_file" "$encoding" "$author_line")"
  git reset -q --hard "$sha"
  printf '%s\n' "$sha"
}

@test "feature finish replays memory body bytes and author metadata exactly" {
  local body1 msg1 sha1 body2 msg2 sha2 sha3 replay actual_author expected_author

  body1="$(mktemp)"
  msg1="$(mktemp)"
  printf 'line one  \nline two\t ' > "$body1"
  printf '[MEMORY] exact replay body\n\n' > "$msg1"
  cat "$body1" >> "$msg1"
  echo 'exact body note' > memory-exact.txt
  git add memory-exact.txt
  GIT_AUTHOR_NAME='Original Author' \
  GIT_AUTHOR_EMAIL='orig@example.com' \
  GIT_AUTHOR_DATE='@1234567890 +0530' \
    git commit -q --cleanup=verbatim -F "$msg1"
  sha1="$(git rev-parse HEAD)"

  body2="$(mktemp)"
  msg2="$(mktemp)"
  printf 'tail bytes\n\n\n' > "$body2"
  printf '[MEMORY] multiple trailing newlines\n\n' > "$msg2"
  cat "$body2" >> "$msg2"
  echo 'newline note' > memory-newlines.txt
  git add memory-newlines.txt
  git commit -q --cleanup=verbatim -F "$msg2"
  sha2="$(git rev-parse HEAD)"

  echo 'subject only note' > memory-subject-only.txt
  git add memory-subject-only.txt
  git commit -qm '[MEMORY] subject only'
  sha3="$(git rev-parse HEAD)"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  replay="$(_ff_find_replay "$sha1")"
  [ -n "$replay" ]
  _ff_assert_replay_message "$replay" '[MEMORY] exact replay body' "$body1" "$sha1"

  actual_author="$(mktemp)"
  expected_author="$(mktemp)"
  _ff_author_line_file "$replay" "$actual_author"
  printf 'author Original Author <orig@example.com> 1234567890 +0530\n' > "$expected_author"
  cmp "$expected_author" "$actual_author"
  [ "$(git log -1 --format='%cn' "$replay")" = 'Test User' ]
  [ "$(git log -1 --format='%ce' "$replay")" = 'test@example.com' ]
  [ "$(git log -1 --format='%ct' "$replay")" != '1234567890' ]
  rm -f "$actual_author" "$expected_author"

  replay="$(_ff_find_replay "$sha2")"
  [ -n "$replay" ]
  _ff_assert_replay_message "$replay" '[MEMORY] multiple trailing newlines' "$body2" "$sha2"

  replay="$(_ff_find_replay "$sha3")"
  [ -n "$replay" ]
  _ff_assert_replay_message "$replay" '[MEMORY] subject only' '' "$sha3"

  rm -f "$body1" "$msg1" "$body2" "$msg2"
}

@test "feature finish splits memory body at git paragraph boundary" {
  local msg sha replay body
  msg="$(mktemp)"
  printf '\n \t\n[MEMORY] split one\nsplit two\n \t\n\nbody first\nbody second\n' > "$msg"
  sha="$(_ff_forge_memory_on_branch split "$msg")"

  body="$(mktemp)"
  printf '\nbody first\nbody second\n' > "$body"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  replay="$(_ff_find_replay "$sha")"
  [ -n "$replay" ]
  _ff_assert_replay_message "$replay" '[MEMORY] split one split two' "$body" "$sha"
  rm -f "$msg" "$body"
}

@test "feature finish propagates source encoding for high-bit memory replay" {
  local body msg sha replay actual_author expected_author
  body="$(mktemp)"
  msg="$(mktemp)"
  printf 'caf\351 body bytes\n' > "$body"
  printf '[MEMORY] encoded replay\n\n' > "$msg"
  cat "$body" >> "$msg"

  git config i18n.commitEncoding ISO-8859-1
  echo 'encoded note' > memory-encoded.txt
  git add memory-encoded.txt
  GIT_AUTHOR_NAME="$(printf 'Ren\351e Source')" \
  GIT_AUTHOR_EMAIL='rene@example.com' \
  GIT_AUTHOR_DATE='@1500000001 +0100' \
    git commit -q --cleanup=verbatim -F "$msg"
  sha="$(git rev-parse HEAD)"
  git config --unset i18n.commitEncoding

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  replay="$(_ff_find_replay "$sha")"
  [ -n "$replay" ]
  [ "$(_ff_encoding_value "$replay")" = 'ISO-8859-1' ]
  _ff_assert_replay_message "$replay" '[MEMORY] encoded replay' "$body" "$sha"

  actual_author="$(mktemp)"
  expected_author="$(mktemp)"
  _ff_author_line_file "$replay" "$actual_author"
  printf 'author Ren\351e Source <rene@example.com> 1500000001 +0100\n' > "$expected_author"
  cmp "$expected_author" "$actual_author"
  rm -f "$body" "$msg" "$actual_author" "$expected_author"
}

@test "feature finish selects byte transport encoding for undeclared memory bytes" {
  local msg body sha_invalid sha_valid sha_nonchar sha_alias replay author_line

  msg="$(mktemp)"
  printf '[MEMORY] undeclared invalid bytes\n\nraw \351 body\n' > "$msg"
  author_line="$(printf 'Bad\351 Author <bad@example.com> 1600000001 +0000')"
  sha_invalid="$(_ff_forge_memory_on_branch undeclared-invalid "$msg" '' "$author_line")"

  printf '[MEMORY] undeclared valid utf8\n\nvalid \303\244 body\n' > "$msg"
  sha_valid="$(_ff_forge_memory_on_branch undeclared-valid "$msg")"

  printf '[MEMORY] utf8 noncharacter\n\nnoncharacter \357\277\276 body\n' > "$msg"
  sha_nonchar="$(_ff_forge_memory_on_branch undeclared-nonchar "$msg")"

  printf '[MEMORY] utf8 alias invalid\n\nalias \351 body\n' > "$msg"
  sha_alias="$(_ff_forge_memory_on_branch undeclared-alias "$msg" utf8)"

  # Repository policy must not control replay byte transport.
  git config i18n.commitEncoding ISO-8859-1

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  replay="$(_ff_find_replay "$sha_invalid")"
  [ -n "$replay" ]
  [ "$(_ff_encoding_value "$replay")" = 'ISO-8859-1' ]
  body="$(mktemp)"
  printf 'raw \351 body\n' > "$body"
  _ff_assert_replay_message "$replay" '[MEMORY] undeclared invalid bytes' "$body" "$sha_invalid"

  replay="$(_ff_find_replay "$sha_valid")"
  [ -n "$replay" ]
  [ -z "$(_ff_encoding_value "$replay")" ]
  printf 'valid \303\244 body\n' > "$body"
  _ff_assert_replay_message "$replay" '[MEMORY] undeclared valid utf8' "$body" "$sha_valid"

  replay="$(_ff_find_replay "$sha_nonchar")"
  [ -n "$replay" ]
  [ "$(_ff_encoding_value "$replay")" = 'ISO-8859-1' ]
  printf 'noncharacter \357\277\276 body\n' > "$body"
  _ff_assert_replay_message "$replay" '[MEMORY] utf8 noncharacter' "$body" "$sha_nonchar"

  replay="$(_ff_find_replay "$sha_alias")"
  [ -n "$replay" ]
  [ "$(_ff_encoding_value "$replay")" = 'ISO-8859-1' ]
  printf 'alias \351 body\n' > "$body"
  _ff_assert_replay_message "$replay" '[MEMORY] utf8 alias invalid' "$body" "$sha_alias"

  rm -f "$msg" "$body"
}

@test "feature finish includes normalized subject in encoding selection" {
  local xdg msg sha replay body
  xdg="$(mktemp -d)"
  mkdir -p "$xdg/git-shadow"
  printf 'SHADOW_COMMIT_PREFIX="[MEM\351]"\n' > "$xdg/git-shadow/config.env"
  export XDG_CONFIG_HOME="$xdg"

  msg="$(mktemp)"
  printf '[MEM\351] transport subject\n\nascii body\n' > "$msg"
  sha="$(_ff_forge_memory_on_branch prefix-transport "$msg")"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]

  replay="$(_ff_find_replay "$sha")"
  [ -n "$replay" ]
  [ "$(_ff_encoding_value "$replay")" = 'ISO-8859-1' ]
  body="$(mktemp)"
  printf 'ascii body\n' > "$body"
  local subject
  subject="$(printf '[MEM\351] transport subject')"
  _ff_assert_replay_message "$replay" "$subject" "$body" "$sha"
  rm -rf "$xdg"
  rm -f "$msg" "$body"
}

@test "feature finish preserves inherited provenance lines without trusting them" {
  local candidate_msg candidate_body candidate_sha candidate_pid base_msg base_parent base_sha replay

  candidate_msg="$(mktemp)"
  candidate_body="$(mktemp)"
  printf '[MEMORY] candidate inherited provenance\n\n' > "$candidate_msg"
  printf 'candidate body before shaped lines\n' > "$candidate_body"
  printf 'git-shadow-source-memory: 1111111111111111111111111111111111111111\n' >> "$candidate_body"
  printf 'git-shadow-source-pid: abcdefabcdefabcdefabcdefabcdefabcdefabcd\n' >> "$candidate_body"
  cat "$candidate_body" >> "$candidate_msg"
  echo 'candidate content' > candidate-note.txt
  git add candidate-note.txt
  git commit -q --cleanup=verbatim -F "$candidate_msg"
  candidate_sha="$(git rev-parse HEAD)"
  candidate_pid="$(_ff_patch_id "$candidate_sha")"
  [ -n "$candidate_pid" ]

  git checkout -q main@local
  base_parent="$(git rev-parse HEAD)"
  base_msg="$(mktemp)"
  printf '[MEMORY] base provenance shape\n\n' > "$base_msg"
  printf 'git-shadow-source-memory: %s\n' "$candidate_sha" >> "$base_msg"
  printf 'git-shadow-source-pid: %s\n' "$candidate_pid" >> "$base_msg"
  printf 'git-shadow-source-memory: %s\n' "$base_parent" >> "$base_msg"
  git commit -q --allow-empty --cleanup=verbatim -F "$base_msg"
  base_sha="$(git rev-parse HEAD)"

  git checkout -q test-feature@local
  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
  [ -f candidate-note.txt ]

  replay="$(_ff_find_replay "$candidate_sha")"
  [ -n "$replay" ]
  _ff_assert_replay_message "$replay" '[MEMORY] candidate inherited provenance' "$candidate_body" "$candidate_sha"

  rm -f "$candidate_msg" "$candidate_body" "$base_msg"
}

@test "feature finish does not trust a lone pid-shaped line without memory provenance" {
  local candidate_msg candidate_body candidate_sha candidate_pid base_msg replay

  candidate_msg="$(mktemp)"
  candidate_body="$(mktemp)"
  printf '[MEMORY] lone pid candidate\n\n' > "$candidate_msg"
  printf 'candidate body\n' > "$candidate_body"
  cat "$candidate_body" >> "$candidate_msg"
  echo 'lone pid candidate content' > lone-pid-candidate.txt
  git add lone-pid-candidate.txt
  git commit -q --cleanup=verbatim -F "$candidate_msg"
  candidate_sha="$(git rev-parse HEAD)"
  candidate_pid="$(_ff_patch_id "$candidate_sha")"
  [ -n "$candidate_pid" ]

  git checkout -q main@local
  base_msg="$(mktemp)"
  printf '[MEMORY] lone pid assertion\n\n' > "$base_msg"
  printf 'git-shadow-source-pid: %s\n' "$candidate_pid" >> "$base_msg"
  git commit -q --allow-empty --cleanup=verbatim -F "$base_msg"

  git checkout -q test-feature@local
  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
  [ -f lone-pid-candidate.txt ]

  replay="$(_ff_find_replay "$candidate_sha")"
  [ -n "$replay" ]
  _ff_assert_replay_message "$replay" '[MEMORY] lone pid candidate' "$candidate_body" "$candidate_sha"

  rm -f "$candidate_msg" "$candidate_body" "$base_msg"
}

@test "feature finish runs hooks for ASCII memory bodies" {
  local hooks_dir msg sha replay body
  echo 'ascii hook note' > memory-hook.txt
  git add memory-hook.txt
  msg="$(mktemp)"
  body="$(mktemp)"
  printf 'ascii replay body\n' > "$body"
  printf '[MEMORY] hook visible\n\n' > "$msg"
  cat "$body" >> "$msg"
  git commit -q --cleanup=verbatim -F "$msg"
  sha="$(git rev-parse HEAD)"

  hooks_dir="$(git rev-parse --git-common-dir)/hooks"
  cat > "$hooks_dir/commit-msg" <<EOF_HOOK
#!/bin/sh
if grep -q 'ascii replay body' "\$1"; then
  printf 'ran\n' > "$TEST_DIR/ascii-hook-ran"
fi
exit 0
EOF_HOOK
  chmod +x "$hooks_dir/commit-msg"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
  [ -f "$TEST_DIR/ascii-hook-ran" ]

  replay="$(_ff_find_replay "$sha")"
  [ -n "$replay" ]
  _ff_assert_replay_message "$replay" '[MEMORY] hook visible' "$body" "$sha"
  rm -f "$msg" "$body"
}

@test "feature finish hook rejection for ASCII memory bodies aborts visibly" {
  local hooks_dir msg sha
  echo 'ascii reject note' > memory-hook-reject.txt
  git add memory-hook-reject.txt
  msg="$(mktemp)"
  printf '[MEMORY] hook rejected\n\nreject ascii body\n' > "$msg"
  git commit -q --cleanup=verbatim -F "$msg"
  sha="$(git rev-parse HEAD)"

  hooks_dir="$(git rev-parse --git-common-dir)/hooks"
  cat > "$hooks_dir/commit-msg" <<'EOF_HOOK'
#!/bin/sh
if grep -q 'reject ascii body' "$1"; then
  echo 'fixture rejects ascii replay body' >&2
  exit 1
fi
exit 0
EOF_HOOK
  chmod +x "$hooks_dir/commit-msg"

  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *'fixture rejects ascii replay body'* ]]
  rm -f "$msg"
}

@test "feature finish bypasses hooks only for non-printable memory bodies" {
  local hooks_dir msg body sha replay
  git config i18n.commitEncoding ISO-8859-1
  echo 'nonprintable hook note' > memory-hook-nonprintable.txt
  git add memory-hook-nonprintable.txt
  msg="$(mktemp)"
  body="$(mktemp)"
  printf 'nonprintable marker \351 body\n' > "$body"
  printf '[MEMORY] nonprintable hook bypass\n\n' > "$msg"
  cat "$body" >> "$msg"
  git commit -q --cleanup=verbatim -F "$msg"
  sha="$(git rev-parse HEAD)"
  git config --unset i18n.commitEncoding

  hooks_dir="$(git rev-parse --git-common-dir)/hooks"
  cat > "$hooks_dir/commit-msg" <<EOF_HOOK
#!/bin/sh
if grep -q 'nonprintable marker' "\$1"; then
  printf 'ran\n' > "$TEST_DIR/nonprintable-hook-ran"
fi
exit 0
EOF_HOOK
  chmod +x "$hooks_dir/commit-msg"

  run git shadow feature finish --no-pull
  [ "$status" -eq 0 ]
  [ ! -f "$TEST_DIR/nonprintable-hook-ran" ]

  replay="$(_ff_find_replay "$sha")"
  [ -n "$replay" ]
  [ "$(_ff_encoding_value "$replay")" = 'ISO-8859-1' ]
  _ff_assert_replay_message "$replay" '[MEMORY] nonprintable hook bypass' "$body" "$sha"
  rm -f "$msg" "$body"
}

@test "feature finish refuses NUL memory bodies before mutation" {
  local msg sha1 sha2 base_before feature_before branch_before

  msg="$(mktemp)"
  printf '[MEMORY] nul one\n\nbefore\000after\n' > "$msg"
  sha1="$(_ff_forge_memory_on_branch nul-one "$msg")"
  printf '[MEMORY] nul two\n\nsecond\000body\n' > "$msg"
  sha2="$(_ff_forge_memory_on_branch nul-two "$msg")"

  base_before="$(git rev-parse main@local)"
  feature_before="$(git rev-parse test-feature@local)"
  branch_before="$(git branch --show-current)"

  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]
  [[ "$output" == *'NUL'* ]]
  [[ "$output" == *"$sha1"* ]]
  [[ "$output" == *"$sha2"* ]]
  [[ "$output" == *'--mark-applied'* ]]
  [[ "$output" == *'repair'* ]]
  [ ! -f .git/git-shadow-finish ]
  [ "$(git rev-parse main@local)" = "$base_before" ]
  [ "$(git rev-parse test-feature@local)" = "$feature_before" ]
  [ "$(git branch --show-current)" = "$branch_before" ]
  rm -f "$msg"
}

@test "feature finish continue preserves replay fidelity" {
  local msg body sha replay
  echo 'continue memory change' > file.txt
  git add file.txt
  msg="$(mktemp)"
  body="$(mktemp)"
  printf 'continue body bytes  ' > "$body"
  printf '[MEMORY] continue fidelity\n\n' > "$msg"
  cat "$body" >> "$msg"
  GIT_AUTHOR_NAME='Continue Author' \
  GIT_AUTHOR_EMAIL='continue@example.com' \
  GIT_AUTHOR_DATE='@1400000000 -0430' \
    git commit -q --cleanup=verbatim -F "$msg"
  sha="$(git rev-parse HEAD)"

  git checkout -q main@local
  echo 'independent base change' > file.txt
  git add file.txt
  git commit -qm 'chore: independent memory conflict'

  git checkout -q test-feature@local
  run git shadow feature finish --no-pull
  [ "$status" -ne 0 ]

  # Resolve to the public shape so the final checkpoint gate stays clean.
  echo 'initial' > file.txt
  git add file.txt
  run git shadow feature finish --continue
  [ "$status" -eq 0 ]

  replay="$(_ff_find_replay "$sha")"
  [ -n "$replay" ]
  _ff_assert_replay_message "$replay" '[MEMORY] continue fidelity' "$body" "$sha"
  local actual_author expected_author
  actual_author="$(mktemp)"
  expected_author="$(mktemp)"
  _ff_author_line_file "$replay" "$actual_author"
  printf 'author Continue Author <continue@example.com> 1400000000 -0430\n' > "$expected_author"
  cmp "$expected_author" "$actual_author"
  rm -f "$actual_author" "$expected_author" "$msg" "$body"
}
