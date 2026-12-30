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
  git commit -q -m "initial"

  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export PATH="$TOOLKIT_ROOT/bin:$PATH"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "base sync exits 1 when not on a local base branch" {
  run git shadow base sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"'git shadow base sync' must be run from the local base branch 'main@local'"* ]]
  [[ "$output" == *"You are currently on 'main'."* ]]
  [[ "$output" == *"Run 'git checkout main@local' to sync the base."* ]]
}

@test "base sync exits 1 from a feature @local branch and suggests feature sync" {
  git shadow feature start feature/x

  run git shadow base sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"'git shadow base sync' must be run from the local base branch 'main@local'"* ]]
  [[ "$output" == *"You are currently on 'feature/x@local'."* ]]
  [[ "$output" == *"Run 'git checkout main@local' to sync the base."* ]]
  [[ "$output" == *"Or run 'git shadow feature sync' to sync this feature shadow branch."* ]]
}

@test "base sync creates main@local with initial checkpoint" {
  git checkout -q -b main@local
  run git shadow base sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"Created initial checkpoint for 'main@local' on 'main'"* ]]

  latest="$(git log -1 --format='%H' main@local)"
  subject="$(git log -1 --format='%s' "$latest")"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "base sync applies a new public commit to main@local" {
  git checkout -q -b main@local
  git shadow base sync

  # Add a public commit
  git checkout -q main
  echo "public change" >> file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -q -m "public change"

  git checkout -q main@local
  run git shadow base sync
  [ "$status" -eq 0 ]

  [ "$(cat file.txt)" = $'initial\npublic change' ]

  # Latest commit on main@local should be a checkpoint
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "base sync applies a public commit that modifies a binary file" {
  git checkout -q main
  printf '\x00\x01\x02binary-one' > blob.bin
  git add blob.bin
  GIT_SHADOW=1 git commit -q -m "add binary"

  git checkout -q -b main@local
  git shadow base sync

  git checkout -q main
  printf '\x00\xff\x10binary-two-different' > blob.bin
  git add blob.bin
  GIT_SHADOW=1 git commit -q -m "change binary"

  git checkout -q main@local
  run git shadow base sync
  [ "$status" -eq 0 ]

  # Working tree blob must match the public blob byte-exact.
  public_blob="$(git rev-parse main:blob.bin)"
  [ "$(git hash-object blob.bin)" = "$public_blob" ]

  # A [SYNC] commit and a [CHECKPOINT] must exist.
  git log --format='%s' main@local | grep -q '^\[SYNC\]'
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[CHECKPOINT]"* ]]
}

@test "base sync --recover handles an amended public commit" {
  git checkout -q -b main@local
  git shadow base sync

  git checkout -q main
  echo "public change" >> file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -q -m "public change"

  git checkout -q main@local
  git shadow base sync

  # Amend the public commit with the same diff
  git checkout -q main
  GIT_SHADOW=1 git commit -q --amend -m "public change (amended)"

  git checkout -q main@local
  run git shadow base sync --recover
  [ "$status" -eq 0 ]

  # Local base still has the public content
  [ "$(cat file.txt)" = $'initial\npublic change' ]
}

@test "base sync re-anchors annotation sidecars" {
  git shadow config set ANNOTATION_FUZZY_THRESHOLD 0.5 --project-config >/dev/null

  # Create a public base commit with the clean source.
  cat > file.txt <<-'EOF'
A
B
C
EOF
  git add file.txt
  GIT_SHADOW=1 git commit -q -m "add ABC"

  git checkout -q -b main@local
  git shadow base sync

  # Add a marker on the local branch and commit with git shadow.
  cat > file.txt <<-'EOF'
A
B
/// note
C
EOF
  git add file.txt
  git shadow commit -q -m "add note"

  # Public base changes a line inside the hunk.
  git checkout -q main
  cat > file.txt <<-'EOF'
A
B2
C
EOF
  git add file.txt
  GIT_SHADOW=1 git commit -q -m "change B"

  git checkout -q main@local
  run git shadow base sync
  [ "$status" -eq 0 ]

  # Source is clean but rendered view includes re-anchored marker.
  [ "$(cat file.txt)" = $'A\nB2\nC' ]
  run git shadow show --with-annotations file.txt
  [ "$status" -eq 0 ]
  [[ "$output" == *"B2"* ]]
  [[ "$output" == *"/// note"* ]]

  # A [MEMORY] re-anchor sidecar commit was created.
  git log --format='%s' -n 4 main@local | grep -q 're-anchor sidecars'
}

@test "base sync removes sidecar when public source is deleted" {
  cat > file.txt <<-'EOF'
A
B
C
EOF
  git add file.txt
  GIT_SHADOW=1 git commit -q -m "add ABC"

  git checkout -q -b main@local
  git shadow base sync

  cat > file.txt <<-'EOF'
A
B
/// note
C
EOF
  git add file.txt
  git shadow commit -q -m "add note"

  git checkout -q main
  git rm -q file.txt
  GIT_SHADOW=1 git commit -q -m "delete file"

  git checkout -q main@local
  run git shadow base sync
  [ "$status" -eq 0 ]

  [ ! -f file.txt ]
  [ ! -f .git-shadow/annotations/file.txt ]

  # A [MEMORY] re-anchor sidecar commit was created.
  git log --format='%s' -n 4 main@local | grep -q 're-anchor sidecars'
}

@test "base sync --abort restores local branch" {
  git checkout -q -b main@local
  git shadow base sync

  # Public and local diverge in a conflicting way
  git checkout -q main
  echo "public" > file.txt
  GIT_SHADOW=1 git add file.txt && GIT_SHADOW=1 git commit -q -m "public change"

  git checkout -q main@local
  echo "local" > file.txt
  git add file.txt
  git commit -q -m "local change"

  run git shadow base sync
  [ "$status" -ne 0 ]

  run git shadow base sync --abort
  [ "$status" -eq 0 ]
  [ "$(cat file.txt)" = "local" ]
  # The abort message names the discarded conflicting paths.
  [[ "$output" == *"file.txt"* ]]
}

@test "base sync synced message names the local base and public branches" {
  git checkout -q -b main@local
  git shadow base sync

  git checkout -q main
  echo "public change" >> file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -q -m "public change"

  git checkout -q main@local
  run git shadow base sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"Base 'main@local' synced with 'main'"* ]]
  [ "$(cat file.txt)" = $'initial\npublic change' ]
}

@test "base sync up-to-date message names the local base and public branches" {
  git checkout -q -b main@local
  git shadow base sync

  run git shadow base sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"Base 'main@local' is already up to date with 'main'"* ]]
}

@test "base sync refuses to run while a finish is paused" {
  echo "phase=base-diff" > .git/git-shadow-finish
  run git shadow base sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"finish"* ]]
}

@test "base sync up-to-date refreshes the checkpoint for feature inheritance" {
  git checkout -q -b main@local
  git shadow base sync >/dev/null
  # Advance the local base without touching the public branch.
  echo "local base work" > base-notes.txt
  git add base-notes.txt
  git commit -qm "[MEMORY] base local work"

  run git shadow base sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"up to date"* ]]

  # A feature started from the refreshed base inherits the local work.
  git shadow feature start inherits-base >/dev/null
  git log --oneline "inherits-base@local" | grep -q "\[MEMORY\] base local work"
}

@test "base sync names atomic rollback when the net diff fails without conflicts" {
  git checkout -q -b main@local
  git shadow base sync >/dev/null

  # Public file at the checkpoint; local edit diverges; public deletes it.
  git checkout -q main
  echo "v0" > legacy.sh
  git add legacy.sh
  GIT_SHADOW=1 git commit -qm "chore: add legacy.sh"
  git checkout -q main@local
  git shadow base sync >/dev/null
  echo "local v1" > legacy.sh
  git add legacy.sh
  git commit -qm "chore: local legacy tweak"
  git checkout -q main
  git rm -q legacy.sh
  echo "public file change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: delete legacy.sh"

  git checkout -q main@local
  run git shadow base sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"rolled back"* ]]
  [[ "$output" != *"Resolve the conflicts"* ]]
  [[ "$output" == *"git shadow base sync --continue"* ]]
  [[ "$output" == *"git shadow base sync --abort"* ]]

  [ -z "$(git ls-files -u)" ]
  [ "$(cat legacy.sh)" = "local v1" ]
}

@test "base sync refuses up-to-date report when the pair is drifted" {
  git checkout -q -b main@local
  git shadow base sync >/dev/null
  echo "local tweak" > file.txt
  git add file.txt
  git commit -qm "chore: local tweak"

  run git shadow base sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"file.txt"* ]]
  [[ "$output" != *"already up to date"* ]]
  # No refresh checkpoint was written over the drift.
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" != "[CHECKPOINT]"* ]]
}

@test "base sync refuses initial checkpoint on a drifted pair" {
  git checkout -q -b main@local
  echo "local tweak" > file.txt
  git add file.txt
  git commit -qm "chore: local tweak"

  run git shadow base sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"file.txt"* ]]
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" != "[CHECKPOINT]"* ]]
}

@test "base sync --recover refuses refresh when the pair is drifted" {
  git checkout -q -b main@local
  git shadow base sync >/dev/null

  # A public commit the sync applies, so the checkpoint carries a patch-id
  # list the recover can match.
  git checkout -q main
  echo "pub" > file2.txt
  git add file2.txt
  GIT_SHADOW=1 git commit -qm "feat: pub"
  git checkout -q main@local
  git shadow base sync >/dev/null

  echo "local tweak" > file.txt
  git add file.txt
  git commit -qm "chore: local tweak"

  # Rewrite the public tip so the checkpointed SHA is not an ancestor; the
  # amended commit keeps the same patch-id, so recovery finds it at the
  # head and takes the refresh path.
  git checkout -q main
  GIT_SHADOW=1 git commit -q --amend --no-edit
  git checkout -q main@local

  run git shadow base sync --recover
  [ "$status" -ne 0 ]
  [[ "$output" == *"file.txt"* ]]
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" != "[CHECKPOINT]"* ]]
}

@test "base sync refuses checkpoint over drift outside the applied range" {
  git checkout -q -b main@local
  git shadow base sync >/dev/null
  echo "local tweak" > file.txt
  git add file.txt
  git commit -qm "chore: local tweak"

  # Public advances on an unrelated path — the apply succeeds, the
  # checkpoint write must still refuse on the pre-existing drift.
  git checkout -q main
  echo "new" > newfile.txt
  git add newfile.txt
  GIT_SHADOW=1 git commit -qm "feat: newfile"
  git checkout -q main@local

  run git shadow base sync
  [ "$status" -ne 0 ]
  [[ "$output" == *"file.txt"* ]]
  [[ "$output" != *"synced"* ]]
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" == "[SYNC]"* ]]
}

@test "base sync --continue refuses keep-local resolution on a drifted path" {
  git checkout -q -b main@local
  git shadow base sync >/dev/null

  git checkout -q main
  echo "public change" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: public change"

  git checkout -q main@local
  echo "local tweak" > file.txt
  git add file.txt
  git commit -qm "chore: local tweak"

  run git shadow base sync
  [ "$status" -ne 0 ]

  # Keep-local resolution on a public-tracked path is drift — the
  # checkpoint must refuse it.
  git checkout --ours -- file.txt
  git add file.txt
  run git shadow base sync --continue
  [ "$status" -ne 0 ]
  [[ "$output" == *"file.txt"* ]]
  subject="$(git log -1 --format='%s' main@local)"
  [[ "$subject" != "[CHECKPOINT]"* ]]
}

@test "base sync tolerates sidecar-covered divergence" {
  git checkout -q -b main@local
  git shadow base sync >/dev/null
  echo "local tweak" > file.txt
  git shadow local add file.txt >/dev/null
  GIT_SHADOW=1 git add file.txt
  GIT_SHADOW=1 git commit -qm "chore: pin local tweak"

  run git shadow base sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"already up to date"* ]]
  git log --format='%s' -3 main@local | grep -q '^\[CHECKPOINT\]'
}
