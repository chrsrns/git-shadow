#!/usr/bin/env bats

# Unit tests for lib/common.sh commit_text_ascii / commit_subject_ascii.

setup() {
  TEST_DIR="$(mktemp -d)"
  cd "$TEST_DIR"

  TOOLKIT_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  XDG_DIR="$(mktemp -d)"
  export XDG_CONFIG_HOME="$XDG_DIR"
}

teardown() {
  rm -rf "$TEST_DIR" "$XDG_DIR"
}

# --- commit_text_ascii ---

@test "commit_text_ascii passes pure ASCII byte-identical" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  input=$(printf 'plain ascii text\nwith newline\ttab\n')
  output=$(printf '%s' "$input" | commit_text_ascii)
  [ "$output" = "$input" ]
}

@test "commit_text_ascii drops multibyte UTF-8 whole" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  # 'abc<U+00E9>def' (e-acute, two-byte sequence) loses the char entirely, no partial bytes
  output=$(printf 'abc\xc3\xa9def' | commit_text_ascii)
  [ "$output" = "abcdef" ]
}

@test "commit_text_ascii drops em dash whole" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  # em dash U+2014 is a three-byte sequence e2 80 94
  output=$(printf 'a\xe2\x80\x94b' | commit_text_ascii)
  [ "$output" = "ab" ]
}

@test "commit_text_ascii drops control bytes but keeps newline and tab" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  # bell (07) dropped, newline+tab kept, DEL (7f) dropped
  output=$(printf 'a\x07b\x7fc' | commit_text_ascii)
  [ "$output" = "abc" ]
  output=$(printf 'a\tb\nc' | commit_text_ascii)
  [ "$output" = "$(printf 'a\tb\nc')" ]
}

@test "commit_text_ascii empty input yields empty output" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  output=$(printf '' | commit_text_ascii)
  [ -z "$output" ]
}

# --- commit_subject_ascii ---

@test "commit_subject_ascii normalizes whole subject when no prefix match" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  SHADOW_COMMIT_PREFIX='[MEMORY]'
  output=$(commit_subject_ascii "$(printf 'subject \xc3\xa9 tail')")
  [ "$output" = "subject  tail" ]
}

@test "commit_subject_ascii passes configured prefix verbatim and normalizes tail" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  SHADOW_COMMIT_PREFIX='[MEMO]'
  output=$(commit_subject_ascii "$(printf '[MEMO] t\xc3\xa9il')")
  [ "$output" = "[MEMO] til" ]
}

@test "commit_subject_ascii drops newline and tab from subject" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  SHADOW_COMMIT_PREFIX='[MEMORY]'
  output=$(commit_subject_ascii "$(printf 'one\ntwo\tthree')")
  [ "$output" = "onetwothree" ]
}

@test "commit_subject_ascii normalized prefix-led subject stays memory-class" {
  source "$TOOLKIT_ROOT/lib/common.sh"
  source "$TOOLKIT_ROOT/lib/check.sh"
  SHADOW_COMMIT_PREFIX='[MEMORY]'
  subject=$(commit_subject_ascii "$(printf '[MEMORY] reapply \xc3\xa9 patches')")
  commit_subject_is_memory "$subject"
}
