#!/usr/bin/env bats

# Verify that net-diff sync commands create [SYNC] commits with provenance.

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

  # Ensure tests use the toolkit under test.
  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export PATH="$TOOLKIT_ROOT/bin:$PATH"

  # Bootstrap main@local
  git checkout -q -b main@local
  git shadow base sync
}

teardown() {
  rm -rf "$TEST_DIR"
}

_get_sync_subject() {
  git log -1 --format='%s' --grep='^\[SYNC\]' "$1"
}

_get_sync_body() {
  git log -1 --format='%b' --grep='^\[SYNC\]' "$1"
}

@test "base sync creates a [SYNC] commit with provenance" {
  git checkout -q main
  echo "public v2" > file.txt
  git add file.txt
  GIT_SHADOW=1 git commit -q -m "feat: public v2"
  local public_head
  public_head="$(git rev-parse main)"

  git checkout -q main@local
  git shadow base sync

  local subject
  subject="$(_get_sync_subject main@local)"
  [[ "$subject" == "[SYNC] main@local: net diff from main"*".."* ]]

  local body
  body="$(_get_sync_body main@local)"
  [[ "$body" == *"Source: main"* ]]
  [[ "$body" == *"Range:"*"$public_head"* ]]
  [[ "$body" == *"Patch-ids:"* ]]
}

@test "feature sync creates a [SYNC] commit with provenance" {
  git shadow feature start feature-foo

  # Public work on the feature branch
  git checkout -q feature-foo
  echo "feature code" > feature.txt
  git add feature.txt
  GIT_SHADOW=1 git commit -q -m "feat: feature code"
  local public_head
  public_head="$(git rev-parse feature-foo)"

  git checkout -q "feature-foo@local"
  git shadow feature sync

  local subject
  subject="$(_get_sync_subject feature-foo@local)"
  [[ "$subject" == "[SYNC] feature-foo@local: net diff from feature-foo"*".."* ]]

  local body
  body="$(_get_sync_body feature-foo@local)"
  [[ "$body" == *"Source: feature-foo"* ]]
  [[ "$body" == *"Range:"*"$public_head"* ]]
  [[ "$body" == *"Patch-ids:"* ]]
  [[ "$body" != *"Finished feature"* ]]
}

@test "feature finish creates a [SYNC] commit with finished feature" {
  git shadow feature start feature-foo

  # Public work and publish
  git checkout -q "feature-foo@local"
  echo "feature code" > feature.txt
  git add feature.txt
  git commit -q -m "feat: feature code"
  git shadow feature publish

  # Merge the public feature into main
  git checkout -q main
  GIT_SHADOW=1 git merge -q --no-edit feature-foo
  local public_head
  public_head="$(git rev-parse main)"

  # Finish from the local feature branch
  git checkout -q "feature-foo@local"
  git shadow feature finish --no-pull

  local subject
  subject="$(_get_sync_subject main@local)"
  [[ "$subject" == "[SYNC] main@local: net diff from main"*".."* ]]

  local body
  body="$(_get_sync_body main@local)"
  [[ "$body" == *"Source: main"* ]]
  [[ "$body" == *"Range:"*"$public_head"* ]]
  [[ "$body" == *"Patch-ids:"* ]]
  [[ "$body" == *"Finished feature: feature-foo"* ]]
}

@test "[SYNC] body lists synced public commits newest first" {
  git checkout -q main
  echo "alpha" > a.txt
  git add a.txt
  GIT_SHADOW=1 git commit -q -m "feat: alpha"
  local alpha_sha
  alpha_sha="$(git rev-parse --short HEAD)"
  echo "beta" > b.txt
  git add b.txt
  GIT_SHADOW=1 git commit -q -m "fix: beta"
  local beta_sha
  beta_sha="$(git rev-parse --short HEAD)"

  git checkout -q main@local
  git shadow base sync

  local body
  body="$(_get_sync_body main@local)"
  [[ "$body" == *"Synced commits:"* ]]
  [[ "$body" == *"- $beta_sha fix: beta - Test User"* ]]
  [[ "$body" == *"- $alpha_sha feat: alpha - Test User"* ]]

  # Newest first: beta line precedes alpha line.
  local beta_line alpha_line
  beta_line="$(printf '%s\n' "$body" | grep -n 'fix: beta' | cut -d: -f1)"
  alpha_line="$(printf '%s\n' "$body" | grep -n 'feat: alpha' | cut -d: -f1)"
  [ "$beta_line" -lt "$alpha_line" ]
}

@test "sync body is printable ASCII when synced subjects and authors carry non-ASCII" {
  git checkout -q main
  echo "v2" > file.txt
  git add file.txt
  local subject
  subject=$(printf 'feat: caf\xc3\xa9 \xe2\x80\94 misc')
  GIT_SHADOW=1 git -c user.name="\xc3\x89milie" commit -q -m "$subject"

  git checkout -q main@local
  git shadow base sync

  local body
  body="$(_get_sync_body main@local)"
  # Every body line is printable ASCII (newline/tab excluded here since
  # grep reads line-wise).
  if printf '%s\n' "$body" | grep -qP '[^\x20-\x7E]'; then
    echo "sync body carries non-ASCII bytes" >&2
    return 1
  fi
  # The separator is the ASCII hyphen form.
  [[ "$body" == *" - "* ]]
}

@test "sync subject and body lines are ASCII when branch names carry non-ASCII" {
  local fname
  fname=$(printf 'feature/caf\xc3\xa9')
  git shadow feature start "$fname"

  git checkout -q "$fname"
  echo "feature code" > feature.txt
  git add feature.txt
  GIT_SHADOW=1 git commit -q -m "feat: feature code"

  git checkout -q "$fname@local"
  git shadow feature sync

  local subject body
  subject="$(_get_sync_subject "$fname@local")"
  body="$(_get_sync_body "$fname@local")"

  if printf '%s' "$subject" | grep -qP '[^\x20-\x7E]'; then
    echo "sync subject carries non-ASCII bytes: $subject" >&2
    return 1
  fi
  if printf '%s\n' "$body" | grep -qP '[^\x20-\x7E]'; then
    echo "sync body carries non-ASCII bytes" >&2
    return 1
  fi
  # Source: line present and ASCII-clean; branch bytes dropped whole.
  [[ "$body" == *"Source: feature/caf"* ]]
}

@test "sync Finished feature line is ASCII when the feature branch name carries non-ASCII" {
  local fname
  fname=$(printf 'feature/caf\xc3\xa9')
  git shadow feature start "$fname"

  git checkout -q "$fname@local"
  echo "feature code" > feature.txt
  git add feature.txt
  git commit -q -m "feat: feature code"
  git shadow feature publish

  git checkout -q main
  GIT_SHADOW=1 git merge -q --no-edit "$fname"

  git checkout -q "$fname@local"
  git shadow feature finish --no-pull

  local body
  body="$(_get_sync_body main@local)"
  if printf '%s\n' "$body" | grep -qP '[^\x20-\x7E]'; then
    echo "sync body carries non-ASCII bytes" >&2
    return 1
  fi
  [[ "$body" == *"Finished feature: feature/caf"* ]]
}
