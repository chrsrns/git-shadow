#!/usr/bin/env bats

setup() {
  TEST_DIR="$(mktemp -d)"
  cd "$TEST_DIR"
  git init -q
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"
  git symbolic-ref HEAD refs/heads/main
  printf 'A\nB\nC\n' > file.txt
  git add file.txt
  git commit -qm "initial"

  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export TOOLKIT_ROOT
  export PATH="$TOOLKIT_ROOT/bin:$PATH"

  git shadow feature start test-feature >/dev/null
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "commit subtracts a local patch from the staged public file" {
  # Overlay a local-only patch without adding local markers.
  printf 'A\nB local\nC\n' > file.txt
  git shadow local add file.txt >/dev/null

  # Stage the patched file as public work.
  git add file.txt

  # git shadow commit should create a clean public commit without the overlay.
  run git shadow commit -m "update file"
  [ "$status" -eq 0 ]

  # Public tree has the original content.
  run git show HEAD:file.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *$'A\nB\nC'* ]]

  # [MEMORY] commit keeps the patch sidecar.
  [ -f .git-shadow/patches/file.txt.patch ]
}

@test "commit passes staged content that lacks the local patch" {
  printf 'A\nB local\nC\n' > file.txt
  git shadow local add file.txt >/dev/null

  # Stage public content without the overlay: the patch is absent from the
  # staged blob, so the staged content must pass through unchanged.
  printf 'A\nB\nC\nD\n' > file.txt
  git add file.txt

  run git shadow commit -m "public change without overlay"
  [ "$status" -eq 0 ]

  run git show HEAD:file.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *$'A\nB\nC\nD'* ]]
}

@test "commit subtracts using a sidecar that exists only in HEAD" {
  printf 'A\nB local\nC\n' > file.txt
  git shadow local add file.txt >/dev/null

  # Delete the sidecar from the worktree without committing the deletion;
  # the committed sidecar must still drive subtraction.
  rm .git-shadow/patches/file.txt.patch

  git add file.txt
  run git shadow commit -m "staged overlay"
  [ "$status" -eq 0 ]

  run git show HEAD:file.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *$'A\nB\nC'* ]]
}

@test "commit routes a staged .git-shadow/patches sidecar to [MEMORY]" {
  printf 'A\nB local\nC\n' > file.txt
  git shadow local add file.txt >/dev/null
  git add .git-shadow/patches/file.txt.patch

  # A pre-existing public change is needed so there is a public index.
  git add file.txt

  run git shadow commit -m "route sidecar"
  [ "$status" -eq 0 ]

  # The patch sidecar is committed in the [MEMORY] commit.
  git log -1 --format='%s' HEAD | grep -q '^\[MEMORY\]'
}

@test "commit subtracts a local patch when run from a subdirectory" {
  mkdir -p sub
  printf 'X\nY\nZ\n' > sub/app.txt
  git add sub/app.txt
  git commit -qm "add sub file"

  printf 'X\nY local\nZ\n' > sub/app.txt
  git shadow local add sub/app.txt >/dev/null

  git add sub/app.txt
  cd sub
  run git shadow commit -m "update sub file"
  cd "$TEST_DIR"
  [ "$status" -eq 0 ]

  run git show HEAD:sub/app.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *$'X\nY\nZ'* ]]
}

@test "commit routes a staged .git-shadow/patches sidecar to [MEMORY] from a subdirectory" {
  mkdir -p sub
  printf 'X\nY\nZ\n' > sub/app.txt
  git add sub/app.txt
  git commit -qm "add sub file"

  printf 'X\nY local\nZ\n' > sub/app.txt
  git shadow local add sub/app.txt >/dev/null

  # Stage a modified sidecar plus a public change.
  echo "# extra" >> .git-shadow/patches/sub/app.txt.patch
  echo "pub" > sub/pub.txt
  git add -f .git-shadow/patches/sub/app.txt.patch sub/pub.txt

  cd sub
  run git shadow commit -m "route sidecar"
  cd "$TEST_DIR"
  [ "$status" -eq 0 ]

  # The public commit's diff must not touch the patch sidecar.
  public_sha="$(git log --format='%H %s' | awk '$2=="route" && $3=="sidecar" {print $1; exit}')"
  [ -n "$public_sha" ]
  run git show --name-only --format='' "$public_sha"
  [[ "$output" != *".git-shadow/patches"* ]]
}
