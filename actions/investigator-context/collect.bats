#!/usr/bin/env bats
# collect.sh の単体テスト。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/collect.sh"
  export GITHUB_WORKSPACE="$BATS_TEST_TMPDIR/ws" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out"
  export QUESTION='リマインダーを取り消せるのは誰？'
  unset DESIGN_DECISIONS_PATH
  mkdir -p "$GITHUB_WORKSPACE"
  : > "$GITHUB_OUTPUT"
}

out() {
  awk -v name="$1" '
    index($0, name "<<") == 1 { delim = substr($0, length(name) + 3); inside = 1; next }
    inside && $0 == delim { exit }
    inside { print }' "$GITHUB_OUTPUT"
}

@test "質問をそのままプロンプトの末尾に入れる" {
  QUESTION=$'1 行目 & $(id) ${READ_DECISIONS}\n2 行目' run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out prompt | tail -n 2)" = $'1 行目 & $(id) ${READ_DECISIONS}\n2 行目' ]
}

@test "設計の判断のファイルがあるときだけ先に読ませる" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  out prompt | grep -q '^Read the code'
  [[ "$(out prompt)" != *design-decisions* ]]
  : > "$GITHUB_OUTPUT"
  mkdir -p "$GITHUB_WORKSPACE/docs"
  : > "$GITHUB_WORKSPACE/docs/design-decisions.md"
  run bash "$SCRIPT"
  out prompt | grep -q '^First read `docs/design-decisions.md`.* Read the code'
}

@test "schema から \$schema と \$id を外す" {
  run bash "$SCRIPT"
  [ "$(out schema | jq -c '[has("$schema"), has("$id"), .title]')" = '[false,false,"InvestigatorResult"]' ]
}

@test "質問が空なら止める" {
  QUESTION=$' \n' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"question が空"* ]]
}
