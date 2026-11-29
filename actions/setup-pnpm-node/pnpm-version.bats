#!/usr/bin/env bats
# pnpm-version.sh の単体テスト。

setup() {
  ROOT="$(mktemp -d)"
  export GITHUB_OUTPUT="${ROOT}/output"
  : > "$GITHUB_OUTPUT"
  SCRIPT="${BATS_TEST_DIRNAME}/pnpm-version.sh"
  cd "$ROOT"
}

teardown() {
  rm -rf "$ROOT"
}

@test "empty when package.json has packageManager" {
  printf '{\n  "packageManager": "pnpm@10.0.0"\n}\n' > package.json
  printf '[tools]\npnpm = "12"\n' > mise.toml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'version=' "$GITHUB_OUTPUT"
}

@test "reads pnpm from mise.toml" {
  printf '{}\n' > package.json
  printf '[tools]\nnode = "26"\npnpm = "12"\n' > mise.toml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'version=12' "$GITHUB_OUTPUT"
}

@test "reads the table form from .mise/config.toml" {
  mkdir .mise
  printf '[tools]\npnpm = { version = "v12.24.0" }\n' > .mise/config.toml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'version=12.24.0' "$GITHUB_OUTPUT"
}

@test "fails when neither is set" {
  printf '{}\n' > package.json
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}
