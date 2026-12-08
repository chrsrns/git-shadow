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

@test "feature finish --mark-applied creates provenance-only commit" {
  git checkout -q "test-feature@local"
  echo "local note" > notes.md
  git add notes.md
  git commit -qm "[MEMORY] local note"
  sha="$(git rev-parse HEAD)"

  run git shadow feature finish --mark-applied "$sha"
  [ "$status" -eq 0 ]

  body="$(git log -1 --format='%b' main@local)"
  [[ "$body" == *"git-shadow-source-memory: $sha"* ]]
  [[ "$body" == *"git-shadow-source-pid:"* ]]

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
  replayed="$(git log -1 --format='%s' --grep='reapply\|reasoning\|caf' main@local | head -1)"
  replayed="$(git log --format='%s' --grep='git-shadow-source-memory' main@local 2>/dev/null | head -1)"
  replayed="$(git log --format='%H %s' main@local | grep 'reasoning' | head -1 | cut -d' ' -f2-)"
  [ "$replayed" = "[MEMORY] caf reasoning" ]

  # Provenance trailers survive normalization intact.
  local replayed_body
  replayed_body="$(git log --format='%H%x00%b' main@local | grep -A2 'reasoning' | head -3)"
  replayed_body="$(git log --format='%b' main@local | grep 'git-shadow-source-memory' | head -1)"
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
