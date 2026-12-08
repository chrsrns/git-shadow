#!/usr/bin/env bats

setup() {
  TEST_DIR="$(mktemp -d)"
  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export TOOLKIT_ROOT
  PATH="$TOOLKIT_ROOT/bin:$PATH"
  cd "$TEST_DIR"
  git init -q
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"
  git symbolic-ref HEAD refs/heads/develop
  echo "initial" > file.txt
  git add file.txt
  git commit -qm "initial"
  git shadow config set PUBLIC_BASE_BRANCH develop --project-config >/dev/null
  git checkout -q -b "develop@local"
  git checkout -q develop
  # Create a feature branch pair and add a code commit
  git shadow feature start test-feature
  printf 'real code\n' > feature.txt
  git add feature.txt
  git commit -m "feat: real code"
  # Now on test-feature@local with 1 publishable commit
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "feature publish exits 1 when not on a @local branch" {
  git checkout -q test-feature
  run git shadow feature publish
  [ "$status" -eq 1 ]
  [[ "$output" == *"@local"* ]]
}

@test "feature publish exits 0 from a @local branch" {
  run git shadow feature publish
  [ "$status" -eq 0 ]
}

@test "feature publish replays the code commit to the public branch" {
  git shadow feature publish
  git checkout -q test-feature
  result="$(git log --oneline)"
  [[ "$result" == *"feat: real code"* ]]
}

@test "feature publish skips [MEMORY] commits from the public branch" {
  git shadow feature publish
  git checkout -q test-feature
  result="$(git log --oneline)"
  [[ "$result" != *"[MEMORY]"* ]]
}

@test "feature publish outputs a completion message" {
  run git shadow feature publish
  [ "$status" -eq 0 ]
  [[ "$output" == *"Published to"* ]]
}

@test "feature publish exits 0 with no publishable commits (already up to date)" {
  git shadow feature publish
  git checkout -q "test-feature@local"
  run git shadow feature publish
  [ "$status" -eq 0 ]
}

@test "feature publish creates a checkpoint on the local branch" {
  git shadow feature publish
  subject="$(git log -1 --format='%s' test-feature@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "feature publish aborts with a named error when the check pass fails" {
  mkdir -p notes
  echo "local note" > notes/local.md
  git add notes/local.md
  git commit -qm "[MEMORY] local note"
  git rm -q notes/local.md
  git commit -qm "fix: drop local note"

  run git shadow feature publish
  [ "$status" -ne 0 ]
  [[ "$output" != *"No publishable commits"* ]]
  [[ "$output" == *"notes/local.md"* ]]
  [[ "$output" == *"Check pass"* || "$output" == *"check pass"* ]]
}

@test "feature publish allows excluded docs with marker examples" {
  mkdir -p docs
  cat > docs/git-shadow-as-ia-memory-layer.md <<'EOF'
```ts
/// This is an example local note.
```
EOF
  git add docs/git-shadow-as-ia-memory-layer.md
  git commit -m "docs: add marker example"

  run git shadow feature publish
  [ "$status" -eq 0 ]
  [[ "$output" == *"Published to"* ]]
}

@test "feature publish refuses to run while a finish is paused" {
  # Dirty tree: if ensure_clean_repo ran first, the error would be about
  # uncommitted changes instead of the in-progress finish.
  echo "dirty" > file.txt
  echo "phase=base-diff" > .git/git-shadow-finish
  run git shadow feature publish
  [ "$status" -ne 0 ]
  [[ "$output" == *"finish"* ]]
  [[ "$output" != *"uncommitted changes"* ]]
}

@test "feature publish skips an empty public commit with a note" {
  # An empty commit would replay as an empty pick; publish skips it with a
  # git-shadow note and continues instead of failing.
  git commit --allow-empty -q -m "chore: empty note"

  run git shadow feature publish
  [ "$status" -eq 0 ]
  [[ "$output" == *"Published"* ]]
  [[ "$output" == *"empty"* ]]
  # The empty commit is not replayed onto the public branch.
  git checkout -q test-feature
  ! git log --format='%s' | grep -q "chore: empty note"
}

@test "feature publish does not replay a stranded [SYNC] commit to the public branch" {
  # Simulate a [SYNC] commit stranded on the @local branch after the last
  # checkpoint (e.g. a sync created [SYNC] then crashed before [CHECKPOINT]).
  # [SYNC] is a tool-internal marker and must never reach the public branch.
  echo "synced content" > sync-file.txt
  git add sync-file.txt
  git commit -qm "[SYNC] test-feature@local: net diff from develop (aaa..bbb)"

  run git shadow feature publish
  [ "$status" -eq 0 ]

  git checkout -q test-feature
  ! git log --format='%s' | grep -q '^\[SYNC\]'
}

@test "feature publish aborts when replay temp branch cannot be created" {
  # A leftover __shadow_check_tmp__ branch makes `checkout -b` fail; the
  # publish must abort before any pick lands on the invoking branch.
  git checkout -q test-feature
  echo "pub" > pub.txt
  git add pub.txt
  GIT_SHADOW=1 git commit -qm "feat: pub"
  git checkout -q "test-feature@local"
  echo "v3" > app.ts
  git add app.ts
  git commit -qm "feat: more shadow work"
  git branch "__shadow_check_tmp__"

  before="$(git rev-parse test-feature@local)"
  run git shadow feature publish
  [ "$status" -eq 1 ]
  [ "$(git rev-parse test-feature@local)" = "$before" ]
}

@test "feature publish aborts naming the loop on a cyclical shadow-parent chain" {
  # Second pair so the two can point at each other.
  git checkout -q develop
  git shadow feature start parent-feature >/dev/null
  git config "branch.parent-feature@local.shadow-parent" "test-feature"
  git config "branch.test-feature@local.shadow-parent" "parent-feature"

  run git shadow feature publish
  [ "$status" -eq 1 ]
  [[ "$output" == *"cycle"* ]]
}
