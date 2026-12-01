#!/usr/bin/env bash
# planner の結果を検証し、未決の点が無ければ起票し (file.sh)、Issue にコメントし、webhook-url があれば agent に POST する。
# actions/planner-report から呼ばれる。
#
# コメントの末尾に結果の JSON を置き、次の planner はそれを前回の結果として読む (actions/planner-context)。
#
# 入力 (環境変数):
#   ISSUE_NUMBER          - planning ラベルが付いた Issue
#   AGENT_OUTCOME         - エージェントの step の outcome (success 以外は失敗として返す)
#   STRUCTURED            - エージェントの構造化出力 (schemas/planner-result.schema.json)
#   TRUNCATED             - 上限に収まらなかった判断材料 (JSON 配列)
#   WEBHOOK_URL           - agent の webhook。空なら POST しない
#   USAGE                 - エージェントの usage (schemas/agent-usage.schema.json)。空や JSON でなければ null
#   WEBHOOK_USAGE         - true なら webhook の本文に usage を入れる
#   FILE_GH_TOKEN         - 起票に使う agent App のトークン。空なら起票しない
#   TRIGGER_LABEL         - 起票したら親 Issue から外す起動ラベル
#   AGENT_WEBHOOK_SECRET  - 署名の鍵
#   RUN_ID / RUN_URL / GH_REPO
#   GH_CMD / CURL_CMD     - テスト用の差し替え (GH_CMD_FILE は file.sh に渡す gh)
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_CMD="${GH_CMD:-gh}"
CURL_CMD="${CURL_CMD:-curl}"
MARKER='<!-- planner-result -->'
COMMENT_LIMIT=65000
: "${ISSUE_NUMBER:?ISSUE_NUMBER is required}"
: "${GH_REPO:?GH_REPO is required}"

truncated="${TRUNCATED:-}"
jq -e 'type == "array"' >/dev/null 2>&1 <<<"$truncated" || truncated='[]'
status=succeeded
error=""
result="${STRUCTURED:-}"

if [ "${AGENT_OUTCOME:-}" != success ]; then
  status=failed
  error="planner のエージェントが失敗した (outcome: ${AGENT_OUTCOME:-none})"
elif ! errors="$(bash "$SELF_DIR/../agent-run/validate-json-schema.sh" "$SELF_DIR/../../schemas/planner-result.schema.json" <<<"$result" 2>&1)"; then
  status=failed
  error="planner の出力が schema に合わない: ${errors}"
else
  # schema では書けない、計画の中での参照の整合を見る。
  errors="$(jq -r '
    [.issues[].key] as $keys
    | ([$keys | group_by(.)[] | select(length > 1) | "issues[].key \(.[0]) が重複している"])
      + [.issues[] | .key as $k | .blocked_by[] | select(IN($keys[]) | not) | "\($k) の blocked_by \(.) が issues に無い"]
      + (if ([.issues[] | select(.label == "manual")] | length) > 1 then ["manual が2件以上ある"] else [] end)
      + [.questions[] | . as $q | select(([.options[].id] | index($q.recommended)) == null) | "\($q.id) の recommended \($q.recommended) が options に無い"]
    | .[]' <<<"$result")"
  if [ -n "$errors" ]; then
    status=failed
    error="planner の出力の参照が合わない: $(paste -sd ' ' - <<<"$errors")"
  fi
fi
[ "$status" = succeeded ] || result=null

filed=null
filing_note=""
if [ "$status" = succeeded ] && jq -e '.questions == []' >/dev/null <<<"$result"; then
  if [ -z "${FILE_GH_TOKEN:-}" ]; then
    filing_note="agent App のトークンが無いので起票していない (github.token で付けたラベルでは Issue Worker が起動しないため)。"
  elif filed="$(GH_CMD="${GH_CMD_FILE:-$GH_CMD}" GH_TOKEN="$FILE_GH_TOKEN" RESULT="$result" bash "$SELF_DIR/file.sh")"; then
    :
  else
    filed=null
    status=failed
    result=null
    error="起票の途中で失敗した。#${ISSUE_NUMBER} の sub-issue を確かめ、作られた分を閉じて外してから planning を付け直す"
  fi
fi

if [ "$status" = succeeded ]; then
  summary="$(jq -r '
    "## 計画\n\n\(.goal)\n\n**完了条件**: \(.done_when)\n",
    "| key | label | title | 変更ファイル | blocked by |",
    "| --- | --- | --- | --- | --- |",
    (.issues[] | "| \(.key) | \(.label)\(if .existing_issue then " (#\(.existing_issue))" else "" end) | \(.title) | \(.files | map("`\(.)`") | join("<br>")) | \(.blocked_by | join(", ")) |"),
    (if (.questions | length) > 0 then
      "\n## 未決の点\n",
      (.questions[] | . as $q | "- **\(.id)**: \(.question)", (.options[] | "  - `\(.id)` \(.label)\(if .id == $q.recommended then " (推奨)" else "" end): \(.description)"))
    else empty end),
    (if (.decisions | length) > 0 then "\n## 決めたこと\n", (.decisions[] | (if .reason == "" then "" else " (" + .reason + ")" end) as $why | "- \(.decision)\($why)") else empty end),
    (if (.constraints | length) > 0 then "\n## 前提にした制約\n", (.constraints[] | "- \(.)") else empty end)
  ' <<<"$result")"
  if [ "$truncated" != '[]' ]; then
    summary+=$'\n\n'"$(jq -r '"## 渡しきれなかった判断材料\n", (.[] | "- \(.title) (\(.bytes) バイト): \(if .action == "truncated" then "先頭だけ渡した" else "渡していない" end)")' <<<"$truncated")"
  fi
  if [ "$filed" != null ]; then
    summary+=$'\n\n'"$(jq -r '"## 起票した Issue\n", "- 親: \(.parent.url)", (.issues[] | "- \(.key): \(.url)")' <<<"$filed")"
  elif [ -n "$filing_note" ]; then
    summary+=$'\n\n'"${filing_note}"
  fi
  json="$(jq . <<<"$result")"
  body="${summary}"$'\n\n'"<details><summary>結果の JSON</summary>"$'\n\n```json\n'"${json}"$'\n```\n\n</details>\n\n'"${MARKER}"
  if [ "${#body}" -gt "$COMMENT_LIMIT" ]; then
    body="計画が長いため表は省いた。${RUN_URL:-}"$'\n\n<details><summary>結果の JSON</summary>\n\n```json\n'"${json}"$'\n```\n\n</details>\n\n'"${MARKER}"
  fi
  if [ "${#body}" -gt "$COMMENT_LIMIT" ]; then
    body="計画の JSON がコメントの上限を超えたため、Issue には載せていない。次の planner は前回の結果なしで計画し直す。${RUN_URL:-}"
  fi
else
  body="planner が失敗した: ${error}"$'\n\n'"${RUN_URL:-}"
fi
"$GH_CMD" issue comment "$ISSUE_NUMBER" --body "$body" >/dev/null

if [ -n "${WEBHOOK_URL:-}" ]; then
  : "${AGENT_WEBHOOK_SECRET:?AGENT_WEBHOOK_SECRET is required when webhook-url is set}"
  payload="$(jq -cn --arg repo "$GH_REPO" --argjson issue "$ISSUE_NUMBER" --arg run_id "${RUN_ID:-}" --arg run_url "${RUN_URL:-}" \
    --arg status "$status" --argjson result "$result" --argjson truncated "$truncated" --arg error "$error" --argjson filed "$filed" \
    '{repo: $repo, issue: $issue, run_id: $run_id, run_url: $run_url, status: $status, result: $result, filed: $filed, truncated_references: $truncated, error: $error}')"
  if [ "${WEBHOOK_USAGE:-false}" = true ]; then
    usage="${USAGE:-}"
    jq -e 'type == "object"' >/dev/null 2>&1 <<<"$usage" || usage=null
    payload="$(jq -c --argjson usage "$usage" '. + {usage: $usage}' <<<"$payload")"
    echo "webhook の本文に入れた usage: ${usage}"
  fi
  signature="$(printf '%s' "$payload" | openssl dgst -sha256 -hmac "$AGENT_WEBHOOK_SECRET" -hex | sed 's/^.*= *//')"
  printf '%s' "$payload" | "$CURL_CMD" -fsS --retry 3 --retry-all-errors -X POST \
    -H 'Content-Type: application/json' -H "X-Planner-Signature: sha256=${signature}" \
    --data-binary @- "$WEBHOOK_URL" >/dev/null ||
    { echo "::error::agent の webhook に結果を送れなかった (${WEBHOOK_URL})" >&2; exit 1; }
fi

if [ "$status" = failed ]; then
  echo "::error::${error}" >&2
  exit 1
fi
