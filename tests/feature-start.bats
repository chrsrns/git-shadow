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

  git symbolic-ref HEAD refs/heads/develop
  echo "initial" > file.txt
  git add file.txt
  git commit -qm "initial"
  git shadow config set PUBLIC_BASE_BRANCH develop --project-config >/dev/null
  git checkout -q -b "develop@local"
  git checkout -q develop
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "feature start without arg on shadow branch exits 1" {
  git checkout -q "develop@local"
  run git shadow feature start
  [ "$status" -eq 1 ]
  [[ "$output" == *"shadow branch"* ]]
}

@test "feature start without arg on public branch with existing shadow exits 0 with warning" {
  run git shadow feature start
  [ "$status" -eq 0 ]
  [[ "$output" == *"develop@local"* ]]
}

@test "feature start without arg on public branch without shadow creates shadow branch" {
  git branch -d "develop@local"
  run git shadow feature start
  [ "$status" -eq 0 ]
  git show-ref --verify --quiet "refs/heads/develop@local"
  current="$(git branch --show-current)"
  [ "$current" = "develop@local" ]
}

@test "feature start creates the public feature branch" {
  run git shadow feature start test-feature
  [ "$status" -eq 0 ]
  git show-ref --verify --quiet "refs/heads/test-feature"
}

@test "feature start creates the local shadow branch" {
  run git shadow feature start test-feature
  [ "$status" -eq 0 ]
  git show-ref --verify --quiet "refs/heads/test-feature@local"
}

@test "feature start switches to the local shadow branch" {
  run git shadow feature start test-feature
  [ "$status" -eq 0 ]
  current="$(git branch --show-current)"
  [ "$current" = "test-feature@local" ]
}

@test "feature start adds an initial checkpoint to the local shadow branch" {
  git shadow feature start test-feature
  subject="$(git log -1 --format='%s' test-feature@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "feature start exits 1 when branch name already exists" {
  git shadow feature start test-feature
  run git shadow feature start test-feature
  [ "$status" -eq 1 ]
}

@test "feature start uses public base when local base branch does not exist" {
  git branch -d "develop@local"
  run git shadow feature start test-feature
  [ "$status" -eq 0 ]
  git show-ref --verify --quiet "refs/heads/test-feature"
  git show-ref --verify --quiet "refs/heads/test-feature@local"
}

@test "feature start exits 1 for invalid branch name" {
  run git shadow feature start "invalid..name"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid branch name"* ]]
}

@test "feature start exits 1 for branch name with spaces" {
  run git shadow feature start "name with spaces"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid branch name"* ]]
}

@test "feature start installs hooks" {
  run git shadow feature start test-feature
  [ "$status" -eq 0 ]
  [ -f ".git/hooks/pre-commit" ]
  [ -f ".git/hooks/pre-push" ]
}

@test "feature start is idempotent when hooks already installed" {
  git shadow feature start test-feature
  git checkout -q develop
  git branch -D test-feature test-feature@local
  rm -rf ".git/hooks"

  run git shadow feature start test-feature
  [ "$status" -eq 0 ]
  [ -f ".git/hooks/pre-commit" ]
  [ -f ".git/hooks/pre-push" ]
}

@test "feature start refuses while a sync is paused" {
  echo 'mode=feature' > "$(git rev-parse --git-common-dir)/git-shadow-sync"
  run git shadow feature start feat-x
  [ "$status" -eq 1 ]
  [[ "$output" == *"sync"* || "$output" == *"progress"* ]]
  rm -f "$(git rev-parse --git-common-dir)/git-shadow-sync"
}

@test "feature start refuses from a non-base branch" {
  git checkout -q -b otherpub
  run git shadow feature start feat-x
  [ "$status" -eq 1 ]
  [[ "$output" == *"develop"* ]]
  ! git show-ref --verify --quiet refs/heads/feat-x
}

@test "bare feature start refuses from a non-base public branch" {
  git checkout -q -b otherpub
  run git shadow feature start
  [ "$status" -eq 1 ]
  [[ "$output" == *"develop"* ]]
}

@test "feature start refuses on a drifted base pair" {
  git checkout -q "develop@local"
  git shadow base sync >/dev/null
  echo "local tweak" > file.txt
  git add file.txt
  git commit -qm "chore: local tweak"
  git checkout -q develop

  run git shadow feature start feature/y
  [ "$status" -ne 0 ]
  [[ "$output" == *"file.txt"* ]]
  ! git show-ref --verify --quiet "refs/heads/feature/y"
  ! git show-ref --verify --quiet "refs/heads/feature/y@local"
}

@test "feature start tolerates sidecar-covered divergence on the base pair" {
  git checkout -q "develop@local"
  git shadow base sync >/dev/null
  echo "local tweak" > file.txt
  git shadow local add file.txt >/dev/null
  GIT_SHADOW=1 git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: pin local tweak"
  git checkout -q develop

  run git shadow feature start feature/y
  [ "$status" -eq 0 ]
  [ "$(git branch --show-current)" = "feature/y@local" ]
}
