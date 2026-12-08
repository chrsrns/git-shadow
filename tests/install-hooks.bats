#!/usr/bin/env bats

setup() {
  TEST_DIR="$(mktemp -d)"
  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export TOOLKIT_ROOT
  cd "$TEST_DIR"
  git init -q
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"
  PATH="$TOOLKIT_ROOT/bin:$PATH"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# ---------------------------------------------------------------------------
# pre-commit hook
# ---------------------------------------------------------------------------

@test "install-hooks exits 0" {
  run git shadow install-hooks
  [ "$status" -eq 0 ]
}

@test "install-hooks creates .git/hooks/pre-commit file" {
  git shadow install-hooks
  [ -f ".git/hooks/pre-commit" ]
}

@test "install-hooks makes the pre-commit hook executable" {
  git shadow install-hooks
  [ -x ".git/hooks/pre-commit" ]
}

@test "install-hooks pre-commit is idempotent (exits 0 when already installed)" {
  git shadow install-hooks
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
}

@test "re-running install-hooks propagates LOCAL_COMMENT_EXCLUDE changes" {
  git shadow install-hooks
  ! grep -q 'custom-docs/\*\.md' .git/hooks/pre-commit

  printf 'LOCAL_COMMENT_EXCLUDE="custom-docs/*.md"\n' > .git-shadow.env
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  grep -q 'custom-docs/\*\.md' .git/hooks/pre-commit
}

# ---------------------------------------------------------------------------
# pre-push hook
# ---------------------------------------------------------------------------

@test "install-hooks creates .git/hooks/pre-push file" {
  git shadow install-hooks
  [ -f ".git/hooks/pre-push" ]
}

@test "install-hooks makes the pre-push hook executable" {
  git shadow install-hooks
  [ -x ".git/hooks/pre-push" ]
}

@test "install-hooks pre-push is idempotent (exits 0 when already installed)" {
  git shadow install-hooks
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
}

@test "install-hooks pre-push hook contains public branch guard" {
  git shadow install-hooks
  grep -q "public branch" ".git/hooks/pre-push"
}

@test "install-hooks pre-commit hook is syntactically valid sh" {
  git shadow install-hooks
  sh -n ".git/hooks/pre-commit"
}

@test "install-hooks pre-push hook is syntactically valid sh" {
  git shadow install-hooks
  sh -n ".git/hooks/pre-push"
}

@test "install-hooks appended pre-commit hook is syntactically valid sh" {
  printf '#!/usr/bin/env sh\necho "existing hook"\n' > ".git/hooks/pre-commit"
  chmod +x ".git/hooks/pre-commit"
  git shadow install-hooks
  sh -n ".git/hooks/pre-commit"
}

@test "pre-commit hook runs when invoked by a non-bash shell (zsh)" {
  git commit --allow-empty -q -m "initial"
  git shadow install-hooks
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  GIT_SHADOW=1 run zsh ".git/hooks/pre-commit"
  [ "$status" -eq 0 ]
}

@test "pre-commit hook rejects a public branch when invoked by a non-bash shell (zsh)" {
  git commit --allow-empty -q -m "initial"
  git shadow install-hooks
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  echo "change" > file.txt
  git add file.txt
  run zsh ".git/hooks/pre-commit"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Refusing to commit"* ]]
}

@test "pre-commit hook installed in husky .husky/ path runs under a non-bash shell" {
  git commit --allow-empty -q -m "initial"
  git config core.hooksPath ".husky/_"
  git shadow install-hooks
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  GIT_SHADOW=1 run zsh ".husky/pre-commit"
  [ "$status" -eq 0 ]
}

@test "pre-commit rejects a commit on a public branch without GIT_SHADOW" {
  git commit --allow-empty -q -m "initial"
  git shadow install-hooks
  echo "change" > file.txt
  git add file.txt
  run git commit -q -m "public commit"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Refusing to commit"* ]]
}

@test "pre-commit allows a commit on a public branch with GIT_SHADOW=1" {
  git commit --allow-empty -q -m "initial"
  git shadow install-hooks
  echo "change" > file.txt
  git add file.txt
  GIT_SHADOW=1 run git commit -q -m "public commit"
  [ "$status" -eq 0 ]
}

@test "pre-commit allows a commit on a @local branch" {
  git commit --allow-empty -q -m "initial"
  git shadow install-hooks
  git checkout -q -b "test@local"
  echo "change" > file.txt
  git add file.txt
  run git commit -q -m "local commit"
  [ "$status" -eq 0 ]
}

@test "pre-commit honors extglob patterns in LOCAL_COMMENT_EXCLUDE" {
  git commit --allow-empty -q -m "initial"
  git checkout -q -b "test@local"
  printf 'LOCAL_COMMENT_EXCLUDE="docs/!(public).md"\n' > .git-shadow.env
  git shadow install-hooks

  # docs/internal.md matches docs/!(public).md → /// check is skipped.
  mkdir -p docs
  printf 'public\n/// local note\n' > docs/internal.md
  git add docs/internal.md
  run git commit -q -m "excluded file with /// marker"
  [ "$status" -eq 0 ]

  # docs/public.md does NOT match the extglob → /// is still rejected.
  printf 'public\n/// local note\n' > docs/public.md
  git add docs/public.md
  run git commit -q -m "not excluded"
  [ "$status" -ne 0 ]
  [[ "$output" == *"/// markers"* ]]
}

@test "pre-push rejects a public branch push without GIT_SHADOW" {
  initial_sha="$(git commit --allow-empty -q -m "initial" && git rev-parse HEAD)"
  git shadow install-hooks
  run bash -c "printf 'refs/heads/main %s refs/heads/main %s\n' \"$initial_sha\" \"$initial_sha\" | .git/hooks/pre-push origin url"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Refusing to push"* ]]
}

@test "pre-push allows a public branch push with GIT_SHADOW=1" {
  initial_sha="$(git commit --allow-empty -q -m "initial" && git rev-parse HEAD)"
  git shadow install-hooks
  GIT_SHADOW=1 run bash -c "printf 'refs/heads/main %s refs/heads/main %s\n' \"$initial_sha\" \"$initial_sha\" | .git/hooks/pre-push origin url"
  [ "$status" -eq 0 ]
}

@test "pre-push allows a @local branch push" {
  initial_sha="$(git commit --allow-empty -q -m "initial" && git rev-parse HEAD)"
  git shadow install-hooks
  run bash -c "printf 'refs/heads/test@local %s refs/heads/test@local %s\n' \"$initial_sha\" \"$initial_sha\" | .git/hooks/pre-push origin url"
  [ "$status" -eq 0 ]
}

@test "pre-commit re-exec does not re-run pre-existing husky hook content" {
  # A .husky/pre-commit that already has user content before the git-shadow
  # marker must not run that content twice when a non-bash runner triggers
  # the re-exec stub inside the git-shadow block.
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  git config core.hooksPath ".husky/_"
  mkdir -p .husky
  cat > .husky/pre-commit <<EOF2
#!/bin/sh
echo user-ran >> "$TEST_DIR/hook-count"
EOF2

  git shadow install-hooks
  GIT_SHADOW=1 zsh .husky/pre-commit

  [ -f "$TEST_DIR/hook-count" ]
  [ "$(wc -l < "$TEST_DIR/hook-count")" -eq 1 ]
}

# ---------------------------------------------------------------------------
# core.hooksPath containment (V338/V339)
# ---------------------------------------------------------------------------

@test "out-of-repo hooksPath installs to the repo hooks dir with inert warning" {
  outside="$(mktemp -d)"
  git config core.hooksPath "$outside"
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [ -f ".git/hooks/pre-commit" ]
  [ ! -e "$outside/pre-commit" ]
  [[ "$output" == *"inert"* ]]
  [[ "$output" == *"hook-dispatcher"* ]]
  rm -rf "$outside"
}

@test "in-repo .githooks hooksPath is honored as install target without warning" {
  git config core.hooksPath ".githooks"
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [ -f ".githooks/pre-commit" ]
  [[ "$output" != *"inert"* ]]
}

@test "husky .husky/_ hooksPath still redirects to .husky/<name>" {
  git config core.hooksPath ".husky/_"
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [ -f ".husky/pre-commit" ]
  [ ! -e ".husky/_/pre-commit" ]
}

@test "install from a subdirectory lands toplevel-anchored" {
  git config core.hooksPath ".githooks"
  mkdir -p sub/dir
  run bash -c "cd sub/dir && git shadow install-hooks"
  [ "$status" -eq 0 ]
  [ -f "$TEST_DIR/.githooks/pre-commit" ]
}

@test "hooksPath equal to the fallback hooks dir warns nothing" {
  abs_fallback="$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config core.hooksPath "$abs_fallback"
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [[ "$output" != *"inert"* ]]
}

@test "absolute in-toplevel hooksPath stays honored invoked from a linked worktree" {
  mkdir -p .githooks
  abs="$TEST_DIR/.githooks"
  git config core.hooksPath "$abs"
  git worktree add -q "$TEST_DIR/wt" -b wt-branch 2>/dev/null
  run bash -c "cd '$TEST_DIR/wt' && git shadow install-hooks"
  [ "$status" -eq 0 ]
  [ -f "$abs/pre-commit" ]
  [[ "$output" != *"inert"* ]]
}

@test "symlinked .husky escape warns inert and names the dispatcher" {
  outside="$(mktemp -d)"
  rm -rf .husky 2>/dev/null || true
  ln -s "$outside" .husky
  git config core.hooksPath ".husky/_"

  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [[ "$output" == *"inert"* ]]
  [[ "$output" == *"hook-dispatcher"* ]]

  rm -f .husky
  rm -rf "$outside"
}

@test "symlinked .husky dir escaping the toplevel is not honored" {
  outside="$(mktemp -d)"
  rm -rf .husky 2>/dev/null || true
  ln -s "$outside" .husky
  git config core.hooksPath ".husky/_"

  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [ ! -e "$outside/pre-commit" ]
  grep -q 'git-shadow pre-commit hook' .git/hooks/pre-commit

  rm -f .husky
  rm -rf "$outside"
}

@test "symlinked in-repo hooksPath dir escaping the toplevel is ignored" {
  outside="$(mktemp -d)"
  ln -s "$outside" .githooks-link
  git config core.hooksPath ".githooks-link"
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [ -f ".git/hooks/pre-commit" ]
  [ ! -e "$outside/pre-commit" ]
  rm -rf "$outside"
}

@test "separate-git-dir fixture honors in-toplevel .githooks and falls back to commondir hooks" {
  sep="$(mktemp -d)"
  git init -q --separate-git-dir "$sep-gitdir" "$sep"
  cd "$sep"
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"

  # Unset hooksPath: install target is the common gitdir hooks dir.
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [ -f "$sep-gitdir/hooks/pre-commit" ]

  # In-toplevel .githooks is honored even though the registry record is the gitdir.
  git config core.hooksPath ".githooks"
  rm -f "$sep-gitdir/hooks/pre-commit" "$sep-gitdir/hooks/pre-push"
  run git shadow install-hooks
  [ "$status" -eq 0 ]
  [ -f "$sep/.githooks/pre-commit" ]
  rm -rf "$sep" "$sep-gitdir"
}

@test "symlinked hook file escaping its hooks dir warns and is not written" {
  outside="$(mktemp -d)/outside-target"
  echo "untouched" > "$outside"
  mkdir -p .git/hooks
  ln -s "$outside" .git/hooks/pre-commit
  run git shadow install-hooks
  [ "$status" -ne 0 ]
  [[ "$output" == *"escapes"* ]]
  [ "$(cat "$outside")" = "untouched" ]
  rm -f .git/hooks/pre-commit "$outside"
}

@test "hooksPath equal to the fallback hooks dir warns nothing invoked from a linked worktree" {
  abs_fallback="$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config core.hooksPath "$abs_fallback"
  git worktree add -q "$TEST_DIR/wt-eq" -b wt-eq-branch 2>/dev/null
  run bash -c "cd '$TEST_DIR/wt-eq' && git shadow install-hooks"
  [ "$status" -eq 0 ]
  [[ "$output" != *"inert"* ]]
}
