#!/usr/bin/env bats
# read-deny.sh の単体テスト。GitHub-hosted runner の home を一時ディレクトリに作って deny の一覧を確かめる。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/read-deny.sh"
  ROOT="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"
  HOME_DIR="$ROOT/home/runner"
  export GITHUB_WORKSPACE="$HOME_DIR/work/repo/repo"
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output"
  mkdir -p "$GITHUB_WORKSPACE/.planner" "$HOME_DIR/work/_temp" "$HOME_DIR/work/_actions" "$HOME_DIR/actions-runner" \
    "$HOME_DIR/.config" "$ROOT/home/other"
  : > "$HOME_DIR/.bashrc"
  : > "$GITHUB_OUTPUT"
}

deny() {
  sed -n 's/^settings=//p' "$GITHUB_OUTPUT" | jq -r '.permissions.deny[]'
}

@test "denies everything beside the path to the workspace" {
  run -0 bash "$SCRIPT"
  run -0 deny
  for path in "$HOME_DIR/work/_temp" "$HOME_DIR/work/_actions" "$HOME_DIR/actions-runner" "$HOME_DIR/.config" \
    "$HOME_DIR/.bashrc" "$ROOT/home/other"; do
    [[ "$output" == *"Read(/$path)"* ]]
  done
}

@test "denies dotfiles created later in every ancestor" {
  run -0 bash "$SCRIPT"
  run -0 deny
  [[ "$output" == *"Read(/$HOME_DIR/.*)"* ]]
  [[ "$output" == *"Read(/$HOME_DIR/work/.*)"* ]]
}

@test "keeps the workspace and its ancestors readable" {
  run -0 bash "$SCRIPT"
  run -0 deny
  for path in "$GITHUB_WORKSPACE" "$HOME_DIR/work/repo" "$HOME_DIR/work" "$HOME_DIR" "$ROOT/home"; do
    ! grep -qxF "Read(/$path)" <<<"$output"
  done
  ! grep -q '\*\*' <<<"$output"
}

@test "denies the fixed system paths" {
  run -0 bash "$SCRIPT"
  run -0 deny
  for path in /proc /sys /dev /root /tmp /etc; do
    grep -qxF "Read(/$path)" <<<"$output"
  done
}
