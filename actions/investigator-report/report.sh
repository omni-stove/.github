#!/usr/bin/env bash
# investigator の答えを検証し、agent の webhook に署名付きで POST する。actions/investigator-report から呼ばれる。
# failed を送ったときと、webhook に送れなかったときは 1 で終わる。
#
# 入力 (環境変数):
#   AGENT_OUTCOME         - エージェントの step の outcome (success 以外は失敗として返す)
#   STRUCTURED            - エージェントの構造化出力 (schemas/investigator-result.schema.json)
#   INVESTIGATION_ID      - 質問の id
#   COMMIT                - エージェントが読んだ commit SHA
#   WEBHOOK_URL           - agent の webhook
#   USAGE                 - エージェントの usage (schemas/agent-usage.schema.json)。空や JSON でなければ null
#   AGENT_WEBHOOK_SECRET  - 署名の鍵
#   RUN_ID / RUN_URL / GH_REPO
#   CURL_CMD              - テスト用の差し替え
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CURL_CMD="${CURL_CMD:-curl}"
: "${GH_REPO:?GH_REPO is required}"
: "${INVESTIGATION_ID:?INVESTIGATION_ID is required}"
: "${COMMIT:?COMMIT is required}"
: "${WEBHOOK_URL:?WEBHOOK_URL is required}"
: "${AGENT_WEBHOOK_SECRET:?AGENT_WEBHOOK_SECRET is required}"

status=answered
error=""
result="${STRUCTURED:-}"
if [ "${AGENT_OUTCOME:-}" != success ]; then
  status=failed
  error="investigator のエージェントが失敗した (outcome: ${AGENT_OUTCOME:-none})"
elif ! errors="$(bash "$SELF_DIR/../agent-run/validate-json-schema.sh" \
  "$SELF_DIR/../../schemas/investigator-result.schema.json" <<<"$result" 2>&1)"; then
  status=failed
  error="investigator の出力が schema に合わない: ${errors}"
fi
[ "$status" = answered ] || result=null

usage="${USAGE:-}"
jq -e 'type == "object"' >/dev/null 2>&1 <<<"$usage" || usage=null

payload="$(jq -cn --arg investigation_id "$INVESTIGATION_ID" --arg repo "$GH_REPO" --arg commit "$COMMIT" \
  --arg run_id "${RUN_ID:-}" --arg run_url "${RUN_URL:-}" --arg status "$status" \
  --argjson result "$result" --arg error "$error" --argjson usage "$usage" \
  '{investigation_id: $investigation_id, repo: $repo, commit: $commit, run_id: $run_id, run_url: $run_url,
    status: $status, result: $result, error: $error, usage: $usage}')"
signature="$(printf '%s' "$payload" | openssl dgst -sha256 -hmac "$AGENT_WEBHOOK_SECRET" -hex | sed 's/^.*= *//')"
printf '%s' "$payload" | "$CURL_CMD" -fsS --retry 3 --retry-all-errors -X POST \
  -H 'Content-Type: application/json' -H "X-Investigator-Signature: sha256=${signature}" \
  --data-binary @- "$WEBHOOK_URL" >/dev/null ||
  { echo "::error::agent の webhook に結果を送れなかった (${WEBHOOK_URL})" >&2; exit 1; }
echo "webhook に答えを送った (status: ${status})"

if [ "$status" = failed ]; then
  echo "::error::${error}" >&2
  exit 1
fi
