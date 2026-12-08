#!/usr/bin/env bats

# Unit tests for contrib/hook-dispatcher.sh chaining behavior.

setup() {
  TEST_DIR="$(mktemp -d)"
  cd "$TEST_DIR"
  git init -q
  git config core.hooksPath "$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  git config user.name "Test User"
  git config user.email "test@example.com"

  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  DISPATCHER_DIR="$(mktemp -d)"
  cp "$TOOLKIT_ROOT/contrib/hook-dispatcher.sh" "$DISPATCHER_DIR/pre-commit"
  chmod +x "$DISPATCHER_DIR/pre-commit"
}

teardown() {
  rm -rf "$TEST_DIR" "$DISPATCHER_DIR"
}

@test "dispatcher carries the git-shadow hook dispatcher marker" {
  grep -q '^# git-shadow hook dispatcher' "$TOOLKIT_ROOT/contrib/hook-dispatcher.sh"
}

@test "dispatcher execs repo-local hook with arguments and propagates exit status" {
  HOOKS_DIR="$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  cat > "$HOOKS_DIR/pre-commit" <<'EOF'
#!/bin/sh
echo "args:$*"
exit 3
EOF
  chmod +x "$HOOKS_DIR/pre-commit"

  run "$DISPATCHER_DIR/pre-commit" one two
  [ "$status" -eq 3 ]
  [[ "$output" == *"args:one two"* ]]
}

@test "dispatcher passes stdin through to the repo-local hook" {
  HOOKS_DIR="$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  cat > "$HOOKS_DIR/pre-commit" <<'EOF'
#!/bin/sh
cat
EOF
  chmod +x "$HOOKS_DIR/pre-commit"

  output=$(printf 'stdin-payload\n' | "$DISPATCHER_DIR/pre-commit")
  [ "$output" = "stdin-payload" ]
}

@test "dispatcher exits 0 when no repo-local hook exists" {
  run "$DISPATCHER_DIR/pre-commit"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "dispatcher exits 0 when the resolved repo hook is itself" {
  HOOKS_DIR="$(git rev-parse --path-format=absolute --git-common-dir)/hooks"
  cp "$DISPATCHER_DIR/pre-commit" "$HOOKS_DIR/pre-commit"
  chmod +x "$HOOKS_DIR/pre-commit"

  run timeout 5 "$HOOKS_DIR/pre-commit"
  [ "$status" -eq 0 ]
}
