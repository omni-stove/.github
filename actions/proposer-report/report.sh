#!/usr/bin/env bash
# proposer の結果を検証し、agent の webhook に署名付きで POST する。actions/proposer-report から呼ばれる。
#
# 入力 (環境変数):
#   AGENT_OUTCOME         - エージェントの step の outcome (success 以外は失敗として返す)
#   STRUCTURED            - エージェントの構造化出力 (schemas/proposer-result.schema.json)
#   MAX_PROPOSALS         - 提案の件数の上限
#   WEBHOOK_URL           - agent の webhook
#   USAGE                 - エージェントの usage (schemas/agent-usage.schema.json)。空や JSON でなければ null
#   AGENT_WEBHOOK_SECRET  - 署名の鍵
#   RUN_ID / RUN_URL / GH_REPO
#   CURL_CMD              - テスト用の差し替え
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CURL_CMD="${CURL_CMD:-curl}"
: "${GH_REPO:?GH_REPO is required}"
: "${WEBHOOK_URL:?WEBHOOK_URL is required}"
: "${AGENT_WEBHOOK_SECRET:?AGENT_WEBHOOK_SECRET is required}"
max="${MAX_PROPOSALS:-3}"
[[ "$max" =~ ^[0-9]+$ ]] || max=3

status=succeeded
error=""
result="${STRUCTURED:-}"
schema="$(mktemp)"
trap 'rm -f "$schema"' EXIT
jq --argjson max "$max" '.properties.proposals.maxItems = $max' "$SELF_DIR/../../schemas/proposer-result.schema.json" > "$schema"

if [ "${AGENT_OUTCOME:-}" != success ]; then
  status=failed
  error="proposer のエージェントが失敗した (outcome: ${AGENT_OUTCOME:-none})"
elif ! errors="$(bash "$SELF_DIR/../agent-run/validate-json-schema.sh" "$schema" <<<"$result" 2>&1)"; then
  status=failed
  error="proposer の出力が schema に合わない: ${errors}"
fi
if [ "$status" = succeeded ]; then
  proposals="$(jq -c .proposals <<<"$result")"
else
  proposals='[]'
fi

usage="${USAGE:-}"
jq -e 'type == "object"' >/dev/null 2>&1 <<<"$usage" || usage=null

payload="$(jq -cn --arg repo "$GH_REPO" --arg run_id "${RUN_ID:-}" --arg run_url "${RUN_URL:-}" --arg status "$status" \
  --argjson proposals "$proposals" --arg error "$error" --argjson usage "$usage" \
  '{repo: $repo, run_id: $run_id, run_url: $run_url, status: $status, proposals: $proposals, error: $error, usage: $usage}')"
signature="$(printf '%s' "$payload" | openssl dgst -sha256 -hmac "$AGENT_WEBHOOK_SECRET" -hex | sed 's/^.*= *//')"
printf '%s' "$payload" | "$CURL_CMD" -fsS --retry 3 --retry-all-errors -X POST \
  -H 'Content-Type: application/json' -H "X-Proposer-Signature: sha256=${signature}" \
  --data-binary @- "$WEBHOOK_URL" >/dev/null ||
  { echo "::error::agent の webhook に結果を送れなかった (${WEBHOOK_URL})" >&2; exit 1; }
echo "webhook に送った提案: $(jq length <<<"$proposals") 件 (status: ${status})"

if [ "$status" = failed ]; then
  echo "::error::${error}" >&2
  exit 1
fi
