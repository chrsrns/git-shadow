#!/usr/bin/env bats

# Tests for lib/patches.sh: local patch sidecar helpers.

setup() {
  TEST_DIR="$(mktemp -d)"
  cd "$TEST_DIR"
  git init -q
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"
  git symbolic-ref HEAD refs/heads/main

  # Ensure tests use the toolkit under test.
  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export PATH="$TOOLKIT_ROOT/bin:$PATH"

  printf '%s\n' ".git-shadow/annotations/" ".git-shadow/patches/" > .gitignore
  echo "initial" > file.txt
  git add .gitignore file.txt
  git commit -qm "initial"

  # Source the toolkit libraries.
  source "$TOOLKIT_ROOT/lib/common.sh"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "patches_store writes a working tree delta sidecar" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt

  run patches_store "file.txt"
  [ "$status" -eq 0 ]
  [ -f .git-shadow/patches/file.txt.patch ]

  # The sidecar applies cleanly to HEAD and reproduces the working tree.
  git checkout -q HEAD -- file.txt
  run git apply .git-shadow/patches/file.txt.patch
  [ "$status" -eq 0 ]
  [ "$(cat file.txt)" = $'initial\nlocal edit' ]
}

@test "patches_store rejects an empty delta" {
  git checkout -q -b feature@local
  run patches_store "file.txt"
  [ "$status" -ne 0 ]
  [ ! -f .git-shadow/patches/file.txt.patch ]
}

@test "patches_store rejects a binary path" {
  printf '\x00\x01\x02' > binary.bin
  git add binary.bin
  git commit -qm "add binary"

  git checkout -q -b feature@local
  printf '\x00\x01\x02\x03' > binary.bin
  run patches_store "binary.bin"
  [ "$status" -ne 0 ]
  [ ! -f .git-shadow/patches/binary.bin.patch ]
}

@test "patches_store rejects a deleted file" {
  git checkout -q -b feature@local
  rm -f file.txt
  run patches_store "file.txt"
  [ "$status" -ne 0 ]
}

@test "patches_store rejects a non public-tracked new file" {
  git checkout -q -b feature@local
  echo "new" > new-file.txt
  run patches_store "new-file.txt"
  [ "$status" -ne 0 ]
  [ ! -f .git-shadow/patches/new-file.txt.patch ]
}

@test "patches_store rejects a path with staged changes" {
  git checkout -q -b feature@local
  echo "staged" >> file.txt
  git add file.txt
  echo "unstaged" >> file.txt
  run patches_store "file.txt"
  [ "$status" -ne 0 ]
}

@test "patches_overlay_clean accepts an applied overlay" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  run patches_overlay_clean
  [ "$status" -eq 0 ]
}

@test "patches_overlay_clean rejects unpatched working tree changes" {
  git checkout -q -b feature@local
  echo "unpatched" >> file.txt
  run patches_overlay_clean
  [ "$status" -ne 0 ]
}

@test "patches_overlay_clean rejects staged changes even with sidecar" {
  git checkout -q -b feature@local
  echo "local" >> file.txt
  patches_store "file.txt"
  git add file.txt

  run patches_overlay_clean
  [ "$status" -ne 0 ]
}

@test "patches_overlay_clean rejects untracked non-ignored files" {
  git checkout -q -b feature@local
  echo "orphan" > orphan.txt
  run patches_overlay_clean
  [ "$status" -ne 0 ]
}

@test "patches_strip reverse-applies the overlay and returns relpaths" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  run patches_strip
  [ "$status" -eq 0 ]
  [[ "$output" == *"file.txt"* ]]
  [ "$(cat file.txt)" = "initial" ]
}

@test "patches_strip skips sidecars already matching HEAD" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  # Manually restore the file to HEAD, leaving the orphan sidecar.
  git checkout -q HEAD -- file.txt

  run patches_strip
  [ "$status" -eq 0 ]
  [[ "$output" != *"file.txt"* ]]
}

@test "patches_reapply exact applies the stored sidecar" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  # Strip then reapply.
  patches_strip >/dev/null
  run patches_reapply
  [ "$status" -eq 0 ]
  [ "$(cat file.txt)" = $'initial\nlocal edit' ]
}

@test "patches_reapply rewrites sidecar after a degraded reapply" {
  # Main has a two-line file.
  printf 'initial\nsecond\n' > file.txt
  git add file.txt
  git commit -qm "two-line file"

  git checkout -q -b feature@local

  # Append a local line and store it as a sidecar.
  printf 'initial\nsecond\nlocal edit\n' > file.txt
  patches_store "file.txt"
  git add -f .git-shadow/patches/file.txt.patch
  git commit -qm "[MEMORY] local patch"

  # Strip before switching to main.
  patches_strip >/dev/null

  # Change the first public line on main (the second line stays unchanged,
  # so the sidecar still has a matchable context line).
  git checkout -q main
  printf 'public\nsecond\n' > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "public change"

  # Merge the public change into the feature branch and reapply.
  git checkout -q feature@local
  git merge -q --no-edit main

  # The sidecar should apply via 3-way/relaxed context and be rewritten
  # as a diff against the new HEAD.
  run patches_reapply
  [ "$status" -eq 0 ]
  [ -f .git-shadow/patches/file.txt.patch ]
  [ "$(cat file.txt)" = $'public\nsecond\nlocal edit' ]
}

@test "patches_reapply restores to HEAD and warns on orphan sidecar" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  # Make the sidecar unapplicable by rewriting file.txt from scratch.
  echo "rewritten" > file.txt

  run patches_reapply
  [ "$status" -eq 0 ]
  [[ "$output" == *"orphan"* || "$output" == *"cannot reapply"* ]]
  [ "$(cat file.txt)" = "initial" ]
  [ -f .git-shadow/patches/file.txt.patch ]
}

@test "patches_subtract removes patch from staged blob" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  # Stage the overlaid file.
  git add file.txt
  local staged_file="$TEST_DIR/staged.txt"
  git show :file.txt > "$staged_file"

  # Output clean file should equal HEAD.
  local clean_out="$TEST_DIR/clean.txt"
  run patches_subtract "file.txt" "$staged_file" "$clean_out"
  [ "$status" -eq 0 ]
  [ "$(cat "$clean_out")" = "initial" ]

  # A staged HEAD blob has no patch applied: it passes through unchanged.
  local head_staged="$TEST_DIR/head-staged.txt"
  git show HEAD:file.txt > "$head_staged"
  run patches_subtract "file.txt" "$head_staged" "$clean_out"
  [ "$status" -eq 0 ]
  [ "$(cat "$clean_out")" = "initial" ]

  # Content matching neither the patch nor its reverse aborts (partial or
  # mixed staging).
  printf 'unrelated\ncontent\n' > "$TEST_DIR/mixed.txt"
  run patches_subtract "file.txt" "$TEST_DIR/mixed.txt" "$clean_out"
  [ "$status" -ne 0 ]
}

@test "patches_commit creates a [MEMORY] sidecar commit" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  run patches_commit "file.txt"
  [ "$status" -eq 0 ]

  subject="$(git log -1 --format='%s')"
  [[ "$subject" == "[MEMORY]"* ]]
  git show HEAD -- .git-shadow/patches/file.txt.patch >/dev/null
}

@test "patches_transaction wraps a callback and reapplies on return" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  run patches_store "file.txt"
  [ "$status" -eq 0 ]

  _tx_callback() {
    [ "$(cat file.txt)" = "initial" ]
  }

  status=0
  patches_transaction _tx_callback || status=$?
  [ "$status" -eq 0 ]
  [ "$(cat file.txt)" = $'initial\nlocal edit' ]
}

@test "patches_transaction reapplies on callback failure" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  _tx_fail_callback() {
    [ "$(cat file.txt)" = "initial" ]
    return 42
  }

  status=42
  patches_transaction _tx_fail_callback || status=$?
  [ "$status" -eq 42 ]
  [ "$(cat file.txt)" = $'initial\nlocal edit' ]
}

@test "patches_transaction nested does not double-strip or double-reapply" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  _tx_inner() {
    [ "$(cat file.txt)" = "initial" ]
    echo "inner ran" > "$TEST_DIR/inner.txt"
  }

  _tx_outer() {
    [ "$(cat file.txt)" = "initial" ]
    patches_transaction _tx_inner
    [ "$(cat file.txt)" = "initial" ]
  }

  status=0
  patches_transaction _tx_outer || status=$?
  [ "$status" -eq 0 ]
  [ "$(cat file.txt)" = $'initial\nlocal edit' ]
  [ -f "$TEST_DIR/inner.txt" ]
}

@test "patches_strip skips sidecars not applied to the working tree" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  # Replace the working tree content so the sidecar is no longer applied.
  printf 'other\nlocal edit\n' > file.txt

  run patches_strip
  [ "$status" -eq 0 ]
  [ "$(cat file.txt)" = $'other\nlocal edit' ]
}

@test "patches_check passes for applied overlay" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  run patches_check
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  run patches_check --orphan
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "patches_check lists stale sidecars that cannot apply to HEAD" {
  git checkout -q -b feature@local
  echo "local" >> file.txt
  patches_store "file.txt"

  # Rewrite the public file; the stored sidecar no longer applies.
  echo "rewritten" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -qm "change"

  run patches_check
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot apply to HEAD"* ]]
}

@test "patches_check --orphan lists sidecars not applied to working tree" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  # Restore file to HEAD while keeping the sidecar.
  git checkout -q HEAD -- file.txt

  run patches_check
  [ "$status" -eq 0 ]

  run patches_check --orphan
  [ "$status" -ne 0 ]
  [[ "$output" == *"not applied to working tree"* ]]
}

@test "patches_overlay_clean accepts an applied overlay from a subdirectory" {
  mkdir -p sub
  echo "sub base" > sub/app.txt
  git add sub/app.txt
  git commit -qm "add sub file"

  git checkout -q -b feature@local
  echo "local edit" >> sub/app.txt
  patches_store "sub/app.txt"

  cd sub
  run patches_overlay_clean
  cd "$TEST_DIR"
  [ "$status" -eq 0 ]
}

@test "patches_overlay_clean accepts an applied overlay for a path with a space" {
  echo "base" > "my file.txt"
  git add "my file.txt"
  git commit -qm "add spaced file"

  git checkout -q -b feature@local
  echo "local edit" >> "my file.txt"
  patches_store "my file.txt"

  run patches_overlay_clean
  [ "$status" -eq 0 ]
}

@test "patches_overlay_clean accepts an applied overlay for a path with a quote" {
  echo "base" > 'we"ird.txt'
  git add 'we"ird.txt'
  git commit -qm "add quoted file"

  git checkout -q -b feature@local
  echo "local edit" >> 'we"ird.txt'
  patches_store 'we"ird.txt'

  run patches_overlay_clean
  [ "$status" -eq 0 ]
}

@test "patches_overlay_clean accepts an applied overlay for a non-ASCII path" {
  echo "base" > "café.txt"
  git add "café.txt"
  git commit -qm "add non-ascii file"

  git checkout -q -b feature@local
  echo "local edit" >> "café.txt"
  patches_store "café.txt"

  run patches_overlay_clean
  [ "$status" -eq 0 ]
}

@test "patches_overlay_clean keeps adjacent porcelain records separate" {
  echo "a" > a.txt
  echo "b" > b.txt
  git add a.txt b.txt
  git commit -qm "two files"

  git checkout -q -b feature@local
  echo "local a" >> a.txt
  echo "local b" >> b.txt
  patches_store "a.txt"
  patches_store "b.txt"

  run patches_overlay_clean
  [ "$status" -eq 0 ]

  echo "extra" >> a.txt
  run patches_overlay_clean
  [ "$status" -ne 0 ]
}

@test "patches_strip and patches_reapply work from a subdirectory" {
  mkdir -p sub
  echo "sub base" > sub/app.txt
  git add sub/app.txt
  git commit -qm "add sub file"

  git checkout -q -b feature@local
  echo "local edit" >> sub/app.txt
  patches_store "sub/app.txt"

  cd sub
  run patches_strip
  [ "$status" -eq 0 ]
  cd "$TEST_DIR"
  [ "$(cat sub/app.txt)" = "sub base" ]

  cd sub
  run patches_reapply
  [ "$status" -eq 0 ]
  cd "$TEST_DIR"
  [ "$(cat sub/app.txt)" = $'sub base\nlocal edit' ]
}

@test "patches_overlay_clean exempts a registered worktree from a subdirectory" {
  git checkout -q -b feature@local
  git worktree add "$TEST_DIR/inner-wt" -b wt-branch >/dev/null 2>&1

  mkdir -p sub
  cd sub
  run patches_overlay_clean
  cd "$TEST_DIR"
  [ "$status" -eq 0 ]
}

@test "patches_store rejects a relpath escaping the patches dir" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  run patches_store "../file.txt"
  [ "$status" -ne 0 ]
  [ ! -f .git-shadow/file.txt.patch ]
}

@test "patches_classify_path reports patch for an applied overlay" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  run patches_classify_path " M" "file.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "patch" ]
}

@test "patches_classify_path reports patch-stale for a drifted overlay" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"
  # Drift: file no longer equals HEAD + patch.
  echo "extra" >> file.txt

  run patches_classify_path " M" "file.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "patch-stale" ]
}

@test "patches_classify_path reports dirty for unstaged change without a sidecar" {
  git checkout -q -b feature@local
  echo "real edit" >> file.txt

  run patches_classify_path " M" "file.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "dirty" ]
}

@test "patches_classify_path reports staged for an index change" {
  git checkout -q -b feature@local
  echo "staged" >> file.txt
  git add file.txt

  run patches_classify_path "M " "file.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "staged" ]
}

@test "patches_classify_path reports staged even when a sidecar exists" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"
  git add file.txt

  run patches_classify_path "M " "file.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "staged" ]
}

@test "patches_classify_path reports untracked for a new file" {
  git checkout -q -b feature@local
  echo "new" > new-file.txt

  run patches_classify_path "??" "new-file.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "untracked" ]
}

@test "patches_classify_path reports clean for exempt names" {
  git checkout -q -b feature@local
  echo "GIT_SHADOW=1" > .git-shadow.env

  run patches_classify_path "??" ".git-shadow.env"
  [ "$status" -eq 0 ]
  [ "$output" = "clean" ]
}

@test "patches_classify_path reports staged for an unmerged record" {
  git checkout -q -b other
  echo "other" > file.txt
  git commit -qam "other"
  git checkout -q -b feature@local main
  echo "ours" > file.txt
  git commit -qam "ours"
  git merge other >/dev/null 2>&1 || true

  run patches_classify_path "UU" "file.txt"
  [ "$status" -eq 0 ]
  [ "$output" = "staged" ]
}

@test "patches_dirty_table lists a staged rename as A/D records, not a bogus R record" {
  git checkout -q -b feature@local
  git mv file.txt renamed.txt

  run patches_dirty_table
  [ "$status" -eq 0 ]
  [[ "$output" == *"A  renamed.txt [staged]"* ]]
  [[ "$output" == *"D  file.txt [staged]"* ]]
  [[ "$output" != *"old.txt"* ]]
}

@test "patches_dirty_table prints classified lines for mixed dirt" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"
  echo "real" > real.txt && git add real.txt && git commit -qm "add real.txt"
  echo "dirt" >> real.txt
  echo "new" > untracked.txt

  run patches_dirty_table
  [ "$status" -eq 0 ]
  [[ "$output" == *" M file.txt [patch]"* ]]
  [[ "$output" == *" M real.txt [dirty]"* ]]
  [[ "$output" == *"?? untracked.txt [untracked]"* ]]
}

@test "patches_dirty_table omits exempt paths" {
  git checkout -q -b feature@local
  echo "GIT_SHADOW=1" > .git-shadow.env
  echo "dirt" >> file.txt

  run patches_dirty_table
  [ "$status" -eq 0 ]
  [[ "$output" == *"file.txt"* ]]
  [[ "$output" != *".git-shadow.env"* ]]
}

@test "patches_dirty_table returns 1 when the status enumeration fails" {
  git checkout -q -b feature@local
  mkdir -p fakebin
  cat > fakebin/git <<'SH'
#!/bin/sh
# Delegate everything except `status` to the real git.
while [ "$1" = "-C" ]; do shift 2; done
if [ "$1" = "status" ]; then exit 1; fi
exec /usr/bin/git "$@"
SH
  chmod +x fakebin/git

  run env PATH="$TEST_DIR/fakebin:$PATH" bash -c 'source "$1/lib/common.sh"; patches_dirty_table' -- "$TOOLKIT_ROOT"
  [ "$status" -eq 1 ]
}

@test "patches_overlay_clean fails closed when the status enumeration fails" {
  git checkout -q -b feature@local
  mkdir -p fakebin
  cat > fakebin/git <<'SH'
#!/bin/sh
# Delegate everything except `status` to the real git.
while [ "$1" = "-C" ]; do shift 2; done
if [ "$1" = "status" ]; then exit 1; fi
exec /usr/bin/git "$@"
SH
  chmod +x fakebin/git

  run env PATH="$TEST_DIR/fakebin:$PATH" bash -c 'source "$1/lib/common.sh"; patches_overlay_clean' -- "$TOOLKIT_ROOT"
  [ "$status" -eq 1 ]
}

@test "patches_unapplied_sidecars lists sidecars whose source is clean" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"
  git checkout -q HEAD -- file.txt

  run patches_unapplied_sidecars
  [ "$status" -eq 0 ]
  [ "$output" = "file.txt" ]
}

@test "patches_unapplied_sidecars omits applied overlays" {
  git checkout -q -b feature@local
  echo "local edit" >> file.txt
  patches_store "file.txt"

  run patches_unapplied_sidecars
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "patches_rec_decode keeps a TAB-bearing path intact" {
  rec=$' M\tpatch\tdir/file\tname.txt'
  patches_rec_decode "$rec"
  [ "$REC_XY" = " M" ]
  [ "$REC_CLASS" = "patch" ]
  [ "$REC_PATH" = $'dir/file\tname.txt' ]
}

@test "patches_rec_decode returns 1 on a record without two TABs" {
  ! patches_rec_decode 'xy-no-tabs-here'
}

@test "classifying enumeration resolves rev-parse and worktree list once" {
  git checkout -q -b feature@local
  echo dirt >> file.txt
  mkdir -p fakebin
  cat > fakebin/git <<'SH'
#!/bin/sh
while [ "$1" = "-C" ]; do shift 2; done
if [ "$1" = "rev-parse" ] || { [ "$1" = "worktree" ] && [ "$2" = "list" ]; }; then
  echo "$1 $2" >> "$TEST_DIR/counts"
fi
exec /usr/bin/git "$@"
SH
  chmod +x fakebin/git
  : > counts
  run env TEST_DIR="$TEST_DIR" PATH="$TEST_DIR/fakebin:$PATH" bash -c 'source "$1/lib/common.sh"; : >/dev/null' -- "$TOOLKIT_ROOT"
  base_rp="$(grep -c 'rev-parse' counts || true)"
  base_wl="$(grep -c 'worktree list' counts || true)"
  : > counts
  run env TEST_DIR="$TEST_DIR" PATH="$TEST_DIR/fakebin:$PATH" bash -c 'source "$1/lib/common.sh"; patches_dirty_records >/dev/null' -- "$TOOLKIT_ROOT"
  [ "$status" -eq 0 ]
  got_rp="$(grep -c 'rev-parse' counts || true)"
  got_wl="$(grep -c 'worktree list' counts || true)"
  [ "$(( got_rp - base_rp ))" -eq 1 ]
  [ "$(( got_wl - base_wl ))" -eq 1 ]
}
