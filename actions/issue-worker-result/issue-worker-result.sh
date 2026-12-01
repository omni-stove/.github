#!/usr/bin/env bash
# Issue Worker の 1 回の実行を schemas/issue-worker-result.schema.json の形の JSON にして result に出す。
#
# 入力 (env):
#   MODE          actions/resolve-issue の mode (fix | security-fix | proto | implement)
#   ISSUE_NUMBER  作業した Issue 番号
#   LABEL         この実行を起動したラベル
#   PR_NUMBER     開いたか更新した PR の番号。無ければ空
#   STRUCTURED    エージェントの構造化出力。preview_paths を読む。空や JSON でなければ無いものとして扱う
# 出力 ($GITHUB_OUTPUT): result
#
# preview_paths は PR があって 1 件以上あるときだけ載せる。
set -euo pipefail

: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

fail() {
  echo "::error::$*" >&2
  exit 1
}

# result の mode は agent が Issue のラベルと同じ語で受け取るため、ブランチ名に使う resolve-issue の mode から読み替える。
case "${MODE:-}" in
  fix) result_mode=bug ;;
  security-fix) result_mode=security ;;
  proto) result_mode=prototype ;;
  implement) result_mode=implementation ;;
  *) fail "unknown mode: ${MODE:-}" ;;
esac

[[ "${ISSUE_NUMBER:-}" =~ ^[0-9]+$ ]] || fail "ISSUE_NUMBER must be a number: ${ISSUE_NUMBER:-}"
[ -n "${LABEL:-}" ] || fail 'LABEL is required'
[[ "${PR_NUMBER:-}" =~ ^[0-9]*$ ]] || fail "PR_NUMBER must be a number: ${PR_NUMBER:-}"

preview_paths='[]'
if [ -n "${PR_NUMBER:-}" ] && [ -n "${STRUCTURED:-}" ]; then
  preview_paths="$(jq -c '[.preview_paths? // [] | .[]? | strings | select(startswith("/"))] | .[:5]' <<<"$STRUCTURED" 2>/dev/null || echo '[]')"
fi

result="$(jq -nc \
  --arg mode "$result_mode" \
  --argjson issue "$ISSUE_NUMBER" \
  --arg label "$LABEL" \
  --arg pr "${PR_NUMBER:-}" \
  --argjson preview_paths "$preview_paths" \
  '{mode: $mode, issue: $issue, label: $label}
   + (if $pr == "" then {} else {pr: ($pr | tonumber)} end)
   + (if ($preview_paths | length) == 0 then {} else {preview_paths: $preview_paths} end)')"

echo "result=$result" >> "$GITHUB_OUTPUT"
echo "result: $result"
