#!/usr/bin/env bats
# collect.sh の単体テスト。gh は fixtures を返すスタブに差し替える。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/collect.sh"
  FIX="$BATS_TEST_TMPDIR/fixtures"
  CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$FIX"
  : > "$CALLS"
  cat > "$BATS_TEST_TMPDIR/gh" <<STUB
#!/usr/bin/env bash
echo "gh \$*" >> "$CALLS"
cat "$FIX/list.json"
STUB
  chmod +x "$BATS_TEST_TMPDIR/gh"
  export GH_CMD="$BATS_TEST_TMPDIR/gh"
  export GITHUB_WORKSPACE="$BATS_TEST_TMPDIR/ws" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out"
  export GH_REPO=omni-stove/app
  unset MAX_PROPOSALS PROPOSAL_LABEL DESIGN_DECISIONS_PATH
  mkdir -p "$GITHUB_WORKSPACE/.git/info"
  : > "$GITHUB_OUTPUT"
  cat > "$FIX/list.json" <<'JSON'
[
 {"number": 12, "title": "ログを構造化する", "state": "OPEN", "stateReason": "", "closedAt": null, "comments": []},
 {"number": 8, "title": "キャッシュを足す", "state": "CLOSED", "stateReason": "NOT_PLANNED", "closedAt": "2026-11-01T00:00:00Z",
  "comments": [{"author": {"login": "agent[bot]"}, "body": "不採用:\n外部キャッシュは持たない"}]},
 {"number": 5, "title": "型を締める", "state": "CLOSED", "stateReason": "COMPLETED", "closedAt": "2026-10-01T00:00:00Z", "comments": []}
]
JSON
}

out() {
  awk -v name="$1" '
    index($0, name "<<") == 1 { delim = substr($0, length(name) + 3); inside = 1; next }
    inside && $0 == delim { exit }
    inside { print }' "$GITHUB_OUTPUT"
}

@test "過去の提案を open と closed の両方、閉じた理由と最後のコメントの先頭付きで置く" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF -- '--label proposal --state all' "$CALLS"
  md="$GITHUB_WORKSPACE/.proposer/past-proposals.md"
  grep -qxF '## #12 ログを構造化する' "$md"
  grep -qxF -- '- state: open' "$md"
  grep -qxF -- '- state: closed (not_planned), closed at 2026-11-01T00:00:00Z' "$md"
  grep -qxF -- '- last comment by agent[bot]: 不採用: 外部キャッシュは持たない' "$md"
  grep -qxF -- '- state: closed (completed), closed at 2026-10-01T00:00:00Z' "$md"
  grep -qxF '/.proposer/' "$GITHUB_WORKSPACE/.git/info/exclude"
}

@test "提案が無ければその旨を置き、ラベルは proposal-label を使う" {
  echo '[]' > "$FIX/list.json"
  PROPOSAL_LABEL=idea run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF -- '--label idea' "$CALLS"
  grep -qxF '過去の提案は無い。' "$GITHUB_WORKSPACE/.proposer/past-proposals.md"
}

@test "schema に上限を入れ、\$schema と \$id を外す" {
  MAX_PROPOSALS=1 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out schema | jq -c '[.properties.proposals.maxItems, has("$schema"), has("$id"), .title]')" = '[1,false,false,"ProposerResult"]' ]
  out prompt | grep -qF 'Return at most 1 proposals'
}

@test "non-goals のファイルの有無をプロンプトに書く" {
  run bash "$SCRIPT"
  out prompt | grep -qF 'There is no `docs/design-decisions.md`'
  : > "$GITHUB_OUTPUT"
  mkdir -p "$GITHUB_WORKSPACE/docs"
  echo '- 外部キャッシュは持たない' > "$GITHUB_WORKSPACE/docs/design-decisions.md"
  run bash "$SCRIPT"
  out prompt | grep -qF '`docs/design-decisions.md` lists the designs this repository chose not to take'
  ! out prompt | grep -qF '${'
}

@test "上限が整数でなければ止める" {
  MAX_PROPOSALS=abc run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"max-proposals は 0 以上の整数"* ]]
}

@test "instructions-file があればその方針をプロンプトの末尾に入れ、無ければ何も足さない" {
  run bash "$SCRIPT"
  ! out prompt | grep -qF 'Proposal policy'
  : > "$GITHUB_OUTPUT"
  mkdir -p "$GITHUB_WORKSPACE/.github"
  echo 'UI の見た目の提案は出さない' > "$GITHUB_WORKSPACE/.github/proposer.md"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  out prompt | grep -qF '## Proposal policy of this repository'
  [ "$(out prompt | tail -n 1)" = 'UI の見た目の提案は出さない' ]
}

@test "instructions-file が checkout の外を指せば読まない" {
  echo 'secret' > "$BATS_TEST_TMPDIR/outside.md"
  ln -s "$BATS_TEST_TMPDIR/outside.md" "$GITHUB_WORKSPACE/policy.md"
  INSTRUCTIONS_FILE=policy.md run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"checkout の外を指すので読まない"* ]]
  ! out prompt | grep -qF secret
  : > "$GITHUB_OUTPUT"
  INSTRUCTIONS_FILE=../outside.md run bash "$SCRIPT"
  ! out prompt | grep -qF secret
}
