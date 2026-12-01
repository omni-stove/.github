#!/usr/bin/env bats
# issue-worker-result.sh の単体テスト。出す result が schemas/issue-worker-result.schema.json に合うかも見る。

setup() {
  DIR="$(mktemp -d)"
  export GITHUB_OUTPUT="$DIR/github-output"
  export MODE=implement ISSUE_NUMBER=12 LABEL=implementation PR_NUMBER="" STRUCTURED=""
}

teardown() {
  rm -rf "$DIR"
}

result() {
  sed -n 's/^result=//p' "$GITHUB_OUTPUT"
}

assert_schema() {
  result | bash "${BATS_TEST_DIRNAME}/../agent-run/validate-json-schema.sh" "${BATS_TEST_DIRNAME}/../../schemas/issue-worker-result.schema.json"
}

@test "PR とエージェントの preview_paths があれば載せる" {
  PR_NUMBER=34 STRUCTURED='{"title":"x","preview_paths":["/settings","/items?tab=archived"]}' run bash "${BATS_TEST_DIRNAME}/issue-worker-result.sh"
  [ "$status" -eq 0 ]
  [ "$(result)" = '{"mode":"implementation","issue":12,"label":"implementation","pr":34,"preview_paths":["/settings","/items?tab=archived"]}' ]
  assert_schema
}

@test "preview_paths が空なら付けない" {
  PR_NUMBER=34 STRUCTURED='{"title":"x","preview_paths":[]}' run bash "${BATS_TEST_DIRNAME}/issue-worker-result.sh"
  [ "$status" -eq 0 ]
  [ "$(result)" = '{"mode":"implementation","issue":12,"label":"implementation","pr":34}' ]
  assert_schema
}

@test "PR が無ければ pr も preview_paths も付けない" {
  STRUCTURED='{"preview_paths":["/settings"]}' run bash "${BATS_TEST_DIRNAME}/issue-worker-result.sh"
  [ "$status" -eq 0 ]
  [ "$(result)" = '{"mode":"implementation","issue":12,"label":"implementation"}' ]
  assert_schema
}

@test "/ で始まらない path を除き、5 件までにする" {
  PR_NUMBER=34 STRUCTURED='{"preview_paths":["https://example.com/a","/1","/2","/3","/4","/5","/6"]}' run bash "${BATS_TEST_DIRNAME}/issue-worker-result.sh"
  [ "$status" -eq 0 ]
  [ "$(result | jq -c .preview_paths)" = '["/1","/2","/3","/4","/5"]' ]
  assert_schema
}

@test "構造化出力が JSON でなければ preview_paths を付けない" {
  PR_NUMBER=34 STRUCTURED='not json' run bash "${BATS_TEST_DIRNAME}/issue-worker-result.sh"
  [ "$status" -eq 0 ]
  [ "$(result)" = '{"mode":"implementation","issue":12,"label":"implementation","pr":34}' ]
}

@test "mode を Issue のラベルと同じ語に読み替える" {
  for pair in fix:bug security-fix:security proto:prototype implement:implementation; do
    : > "$GITHUB_OUTPUT"
    MODE="${pair%%:*}" run bash "${BATS_TEST_DIRNAME}/issue-worker-result.sh"
    [ "$status" -eq 0 ]
    [ "$(result | jq -r .mode)" = "${pair#*:}" ]
  done
}

@test "知らない mode では失敗する" {
  MODE=other run bash "${BATS_TEST_DIRNAME}/issue-worker-result.sh"
  [ "$status" -ne 0 ]
}
