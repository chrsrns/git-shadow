#!/usr/bin/env bats

setup() {
  TEST_DIR="$(mktemp -d)"
  BARE_DIR="$(mktemp -d)"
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
}

teardown() {
  rm -rf "$TEST_DIR" "$BARE_DIR"
}

# Point refs/remotes/origin/HEAD at refs/remotes/origin/<branch>. Creates a
# bare origin remote when absent; the remote-tracking ref itself need not
# exist locally.
_set_origin_head() {
  local branch="$1"
  if ! git remote get-url origin >/dev/null 2>&1; then
    git clone --bare -q . "$BARE_DIR/origin.git"
    git remote add origin "$BARE_DIR/origin.git"
    git fetch -q origin
  fi
  git symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$branch"
}

# Drive a command on a real TTY via python's pty module; $1 is the reply fed
# to the first read. Skips (via caller guard) when python3 is unavailable.
_run_tty() {
  local reply="$1"
  shift
  python3 - "$reply" "$@" <<'PY'
import os, pty, sys, time

reply = sys.argv[1].encode() + b"\n"
argv = sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(argv[0], argv)
time.sleep(0.3)
os.write(fd, reply)
try:
    while True:
        if not os.read(fd, 4096):
            break
except OSError:
    pass
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
PY
}

@test "init on the public base completes onboarding" {
  run git shadow init
  [ "$status" -eq 0 ]
  [ -x .git/hooks/pre-commit ]
  [ -x .git/hooks/pre-push ]
  git show-ref --verify --quiet refs/heads/develop@local
  [ "$(git branch --show-current)" = "develop@local" ]
  [[ "$(git log -1 --format='%s' develop@local)" == "[CHECKPOINT]"* ]]
  grep -q 'git-shadow:agents begin' AGENTS.local.md
  grep -q 'git-shadow:agents end' AGENTS.local.md
}

@test "init re-run on a clean tree exits 0" {
  git shadow init
  git add AGENTS.local.md
  GIT_SHADOW=1 git commit -qm "[MEMORY] agents"
  run git shadow init
  [ "$status" -eq 0 ]
}

@test "init re-run refuses while AGENTS.local.md is uncommitted" {
  git shadow init
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"uncommitted"* ]]
}

@test "init refuses off the base pair" {
  git checkout -qb other
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"develop"* ]]
  [[ "$output" == *"develop@local"* ]]
}

@test "init refuses on a detached HEAD" {
  git checkout -q --detach HEAD
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"develop"* ]]
}

@test "init refuses on a feature shadow branch" {
  git checkout -qb feature/x@local
  run git shadow init
  [ "$status" -eq 1 ]
}

@test "init ignores unknown arguments" {
  run git shadow init --bogus
  [ "$status" -eq 0 ]
  [ "$(git branch --show-current)" = "develop@local" ]
}

@test "init preserves an applied patch overlay through the transaction" {
  # Bootstrap the pair, then advance develop so the develop→develop@local
  # checkout genuinely rewrites file.txt — a missing strip would refuse and
  # a missing reapply would drop the tweak.
  git shadow init
  rm AGENTS.local.md
  git checkout -q develop
  echo "advance" >> file.txt
  GIT_SHADOW=1 git commit -aqm "advance public"
  echo ".git-shadow/" > .gitignore
  mkdir -p .git-shadow/patches
  echo "local tweak" >> file.txt
  git diff -- file.txt > .git-shadow/patches/file.txt.patch
  run git shadow init
  [ "$status" -eq 0 ]
  [[ "$(tail -1 file.txt)" == "local tweak" ]]
  [[ "$(cat file.txt)" == *"advance"* ]]
  [ -f .git-shadow/patches/file.txt.patch ]
}

@test "init invoked on the local base re-syncs in place" {
  git shadow init
  git add AGENTS.local.md
  GIT_SHADOW=1 git commit -qm "[MEMORY] agents"
  git checkout -q develop
  echo "advance" >> file.txt
  GIT_SHADOW=1 git commit -aqm "advance public"
  git checkout -q develop@local
  run git shadow init
  [ "$status" -eq 0 ]
  # base sync reapplies the public net diff: the advance lands as a new
  # commit, not a merge — assert content, not ancestry.
  [[ "$(git show develop@local:file.txt)" == *"advance"* ]]
}

@test "init refuses when the local base is held by another worktree" {
  git shadow init
  rm AGENTS.local.md
  git checkout -q develop
  git worktree add -q "$BARE_DIR/wt" develop@local
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"worktree"* ]]
}

@test "init refuses on an unborn HEAD" {
  U_DIR="$(mktemp -d)"
  cd "$U_DIR"
  git init -q
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"
  git symbolic-ref HEAD refs/heads/main
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"main"* ]]
  cd "$TEST_DIR"
  rm -rf "$U_DIR"
}

@test "init refuses when the public base resolves to no commit" {
  git branch develop@local develop
  git checkout -q develop@local
  git branch -D develop
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"develop"* ]]
}

@test "init refuses a checkpoint-less local base before checkout" {
  git branch develop@local develop
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"base sync"* || "$output" == *"feature start"* ]]
  [ "$(git branch --show-current)" = "develop" ]
}

@test "init surfaces a stale checkpoint refusal from base sync" {
  git shadow init
  rm AGENTS.local.md
  # Amend the public base tip so the checkpoint's recorded public sha is
  # no longer an ancestor of develop.
  git checkout -q develop
  GIT_SHADOW=1 git commit -q --amend -m "rewrite public"
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"non-fast-forward"* ]]
}

@test "init refuses to run while a sync is paused" {
  git shadow init
  rm AGENTS.local.md
  git checkout -q develop
  echo "public" > file.txt
  GIT_SHADOW=1 git commit -aqm "public change"
  git checkout -q develop@local
  echo "local" > file.txt
  GIT_SHADOW=1 git commit -aqm "local change"
  git shadow base sync >/dev/null 2>&1 || true
  run git shadow init
  [ "$status" -eq 1 ]
}

@test "init refuses when a needed config write targets tracked project env" {
  _set_origin_head main
  git add .git-shadow.env
  git commit -qm "track env"
  run git shadow init --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *".git-shadow.env"* ]]
}

@test "init refuses when the config write target is tracked on the local base" {
  git shadow init
  git add .git-shadow.env AGENTS.local.md
  GIT_SHADOW=1 git commit -qm "[MEMORY] env"
  git checkout -q develop
  git shadow config set PUBLIC_BASE_BRANCH develop --project-config >/dev/null
  _set_origin_head main
  run git shadow init --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *".git-shadow.env"* ]]
}

@test "init --yes adopts the detected remote default" {
  _set_origin_head main
  git checkout -qb main
  git shadow config set PUBLIC_BASE_BRANCH develop --project-config >/dev/null
  run git shadow init --yes
  [ "$status" -eq 0 ]
  grep -q 'PUBLIC_BASE_BRANCH="main"' .git-shadow.env
  [ "$(git branch --show-current)" = "main@local" ]
}

@test "init --no-prompt warns past a tracked project env" {
  _set_origin_head main
  git add .git-shadow.env
  git commit -qm "track env"
  run git shadow init --no-prompt
  [ "$status" -eq 0 ]
  [[ "$output" == *"PUBLIC_BASE_BRANCH"* ]]
  [ "$(git branch --show-current)" = "develop@local" ]
}

@test "init --no-prompt warns and keeps the configured base" {
  _set_origin_head main
  run git shadow init --no-prompt
  [ "$status" -eq 0 ]
  grep -q 'PUBLIC_BASE_BRANCH="develop"' .git-shadow.env
  [ "$(git branch --show-current)" = "develop@local" ]
}

@test "init without a TTY warns but does not write the detected base" {
  _set_origin_head main
  run git shadow init
  [ "$status" -eq 0 ]
  grep -q 'PUBLIC_BASE_BRANCH="develop"' .git-shadow.env
  [[ "$output" == *"PUBLIC_BASE_BRANCH"* ]]
}

@test "init flag order is last-wins (--yes --no-prompt skips the write)" {
  _set_origin_head main
  run git shadow init --yes --no-prompt
  [ "$status" -eq 0 ]
  grep -q 'PUBLIC_BASE_BRANCH="develop"' .git-shadow.env
}

@test "init flag order is last-wins (--no-prompt --yes writes)" {
  _set_origin_head main
  git checkout -qb main
  git shadow config set PUBLIC_BASE_BRANCH develop --project-config >/dev/null
  run git shadow init --no-prompt --yes
  [ "$status" -eq 0 ]
  grep -q 'PUBLIC_BASE_BRANCH="main"' .git-shadow.env
  [ "$(git branch --show-current)" = "main@local" ]
}

@test "init with an undetectable remote default continues" {
  run git shadow init
  [ "$status" -eq 0 ]
  [[ "$output" == *"undetectable"* ]]
  [ "$(git branch --show-current)" = "develop@local" ]
}

@test "init propagates an agents sync failure after earlier steps applied" {
  echo '<!-- git-shadow:agents begin -->' > AGENTS.local.md
  git add AGENTS.local.md
  git commit -qm "malformed agents"
  run git shadow init
  [ "$status" -eq 1 ]
  [[ "$output" == *"malformed"* ]]
  [ -x .git/hooks/pre-commit ]
  git show-ref --verify --quiet refs/heads/develop@local
  [[ "$(git log -1 --format='%s' develop@local)" == "[CHECKPOINT]"* ]]
}

@test "init TTY prompt accepts and writes the detected base" {
  command -v python3 >/dev/null || skip "python3 unavailable"
  _set_origin_head main
  git checkout -qb main
  git shadow config set PUBLIC_BASE_BRANCH develop --project-config >/dev/null
  run _run_tty y git shadow init
  [ "$status" -eq 0 ]
  grep -q 'PUBLIC_BASE_BRANCH="main"' .git-shadow.env
  [ "$(git branch --show-current)" = "main@local" ]
}

@test "init TTY prompt declined keeps the configured base" {
  command -v python3 >/dev/null || skip "python3 unavailable"
  _set_origin_head main
  run _run_tty n git shadow init
  [ "$status" -eq 0 ]
  grep -q 'PUBLIC_BASE_BRANCH="develop"' .git-shadow.env
  [ "$(git branch --show-current)" = "develop@local" ]
}

@test "init preserves conflict markers on a patched path when the inner base sync pauses" {
  # Build the base pair, then give file.txt a patch overlay plus a
  # public-vs-local divergence on the same path so the inner base sync
  # pauses with a 3-way conflict inside init's transaction.
  git shadow init >/dev/null
  git add AGENTS.local.md
  GIT_SHADOW=1 git commit -qm "[MEMORY] agents"

  echo "local" > file.txt
  git add file.txt
  git commit -qm "local change"

  git checkout -q develop
  echo "public" > file.txt
  GIT_SHADOW=1 git add file.txt
  GIT_SHADOW=1 git commit -qm "public change"
  git checkout -q develop@local

  echo "overlay line" >> file.txt
  git shadow local add file.txt >/dev/null

  run git shadow init
  [ "$status" -ne 0 ]

  # The paused sync's conflict state survives the transaction-exit reapply:
  # unmerged index entries and markers must not be orphan-restored away.
  [ -n "$(git ls-files -u -- file.txt)" ]
  grep -q '<<<<<<<' file.txt

  # The pause is recoverable through the normal sync path.
  run git shadow base sync --abort
  [ "$status" -eq 0 ]
}

@test "init refreshes a stale patch sidecar after the agents write" {
  git shadow init >/dev/null

  # Track the agents file, then give it a local patch overlay.
  git add AGENTS.local.md
  git commit -qm "track agents file"
  echo "local note" >> AGENTS.local.md
  git shadow local add AGENTS.local.md >/dev/null

  # A template flip makes the next agents sync rewrite the managed block,
  # which stales the stored sidecar.
  git shadow config set AGENTS_TEMPLATE ultra --project-config >/dev/null

  run git shadow init
  [ "$status" -eq 0 ]

  run git shadow local status
  [ "$status" -eq 0 ]
  [[ "$output" == *" M AGENTS.local.md [patch]"* ]]
  [[ "$output" != *"patch-stale"* ]]
}

@test "init leaves a fresh patch sidecar alone when the agents write is a no-op" {
  git shadow init >/dev/null
  git add AGENTS.local.md
  git commit -qm "track agents file"
  echo "local note" >> AGENTS.local.md
  git shadow local add AGENTS.local.md >/dev/null
  local before
  before="$(git rev-parse HEAD:.git-shadow/patches/AGENTS.local.md.patch)"

  run git shadow init
  [ "$status" -eq 0 ]
  [ "$(git rev-parse HEAD:.git-shadow/patches/AGENTS.local.md.patch)" = "$before" ]

  run git shadow local status
  [[ "$output" == *" M AGENTS.local.md [patch]"* ]]
}


@test "init completes past the clean gate with in-repo honored hooksPath hook files dirty" {
  git config core.hooksPath ".githooks"
  run git shadow init </dev/null
  [ "$status" -eq 0 ]
  # Hook files landed in the working tree as untracked content.
  [ -f ".githooks/pre-commit" ]
  [ -f ".githooks/pre-push" ]
}

@test "clean gate still aborts on other untracked dirt with honored hooksPath" {
  git config core.hooksPath ".githooks"
  git shadow init </dev/null >/dev/null 2>&1 || true
  echo "dirty" > dirty-file.txt
  run git shadow base sync
  [ "$status" -ne 0 ]
}
