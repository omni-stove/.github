#!/usr/bin/env bats
# check.sh の単体テスト。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/check.sh"
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out"
  : > "$GITHUB_OUTPUT"
  export CONFIG='{"product":"app"}' BASE=b1 HEAD=h1 VERSION=v1.2.0 COUNT=2 AGENT_OUTCOME=success MAX_SCENES=6
  export PRS='[{"repo":"o/web","number":3,"title":"CSV","url":"u3"},{"repo":"o/api","number":9,"title":"速く","url":"u9"},{"repo":"o/web","number":4,"title":"内部","url":"u4"}]'
  scene() { printf '{"kind":"%s","title":"t","caption":"c","prs":%s,"surface":"","path":"","steps":[],"highlight":"","points":["p"],"diagram":[]}' "$1" "$2"; }
  export STRUCTURED="{\"headline\":\"h\",\"scenes\":[$(scene ui '["o/web#3"]'),$(scene card '["o/api#9","o/x#1"]')]}"
}

out() {
  awk -v name="$1" '
    index($0, name "<<") == 1 { delim = substr($0, length(name) + 3); inside = 1; next }
    inside && $0 == delim { exit }
    inside { print }' "$GITHUB_OUTPUT"
}

@test "合う台本なら撮影に進み、シーンが名指した PR だけを載せる" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out render)" = true ]
  [ "$(out result | jq -c '[.kind, .product, .version, .range, (.script.scenes | length), [.prs[].number], .error]')" = \
    '["","app","v1.2.0",{"base":"b1","head":"h1"},2,[3,9],""]' ]
}

@test "載せうる PR が無ければエージェントを見ずに no_changes" {
  COUNT=0 AGENT_OUTCOME=skipped run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out render)" = false ]
  [ "$(out result | jq -c '[.kind, .script, .prs]')" = '["no_changes",null,[]]' ]
}

@test "シーンが空なら台本を付けて no_changes" {
  STRUCTURED='{"headline":"","scenes":[]}' run bash "$SCRIPT"
  [ "$(out render)" = false ]
  [ "$(out result | jq -c '[.kind, .script.scenes]')" = '["no_changes",[]]' ]
}

@test "エージェントの失敗、schema に合わない台本、上限を超えるシーンは failed" {
  AGENT_OUTCOME=failure run bash "$SCRIPT"
  [ "$(out result | jq -r .error)" = "台本のエージェントが失敗した (outcome: failure)" ]
  : > "$GITHUB_OUTPUT"
  STRUCTURED='{"headline":"h","scenes":[{"kind":"video"}]}' run bash "$SCRIPT"
  [ "$(out result | jq -r .kind)" = failed ]
  [[ "$(out result | jq -r .error)" == *"schema に合わない"* ]]
  : > "$GITHUB_OUTPUT"
  MAX_SCENES=1 run bash "$SCRIPT"
  [ "$(out render)" = false ]
  [ "$(out result | jq -r .kind)" = failed ]
}
