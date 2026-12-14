#!/usr/bin/env bash
# release-demo の各 job の結果を 1 つにまとめ、agent の webhook に
# schemas/release-demo-webhook.schema.json の形で署名付きで POST する。actions/release-demo-report から呼ばれる。
#
# mode の結果を出す job (draft は台本の job と、撮影に進んだなら撮影の job、publish / discard は置き場の job) の result を使い、
# result が無ければ (job が途中で落ちた) その job の error で failed にする。
#
# 入力 (環境変数):
#   MODE / TRIGGER / DRAFT_ID (dispatch で渡された下書きの id)
#   SCRIPT_RESULT / SCRIPT_ERROR / RENDER     - 台本の job の result / error / render
#   RENDER_RESULT / RENDER_ERROR              - 撮影の job
#   STORE_RESULT / STORE_ERROR                - publish / discard の job
#   USAGE                 - 台本のエージェントの usage (schemas/agent-usage.schema.json)。空や JSON でなければ null
#   WEBHOOK_URL / AGENT_WEBHOOK_SECRET
#   RUN_ID / RUN_URL / GH_REPO
#   CURL_CMD              - テスト用の差し替え
set -euo pipefail

CURL_CMD="${CURL_CMD:-curl}"
: "${GH_REPO:?GH_REPO is required}"
: "${WEBHOOK_URL:?WEBHOOK_URL is required}"
: "${AGENT_WEBHOOK_SECRET:?AGENT_WEBHOOK_SECRET is required}"
mode="${MODE:-draft}"

json_or_empty() { jq -e 'type == "object"' >/dev/null 2>&1 <<<"$1" && jq -c . <<<"$1" || echo '{}'; }
script_result="$(json_or_empty "${SCRIPT_RESULT:-}")"

failed() { jq -cn --arg error "$1" '{kind: "failed", error: $error}'; }
case "$mode" in
  draft)
    if [ "$script_result" = '{}' ]; then
      result="$(failed "${SCRIPT_ERROR:-台本の job が失敗した}")"
    elif [ "${RENDER:-}" = true ]; then
      render_result="$(json_or_empty "${RENDER_RESULT:-}")"
      if [ "$render_result" = '{}' ]; then
        result="$(jq -c --arg error "${RENDER_ERROR:-撮影の job が失敗した}" '. + {kind: "failed", error: $error}' <<<"$script_result")"
      else
        result="$(jq -c --argjson r "$render_result" '. + $r' <<<"$script_result")"
      fi
    else
      result="$script_result"
    fi ;;
  publish | discard)
    result="$(json_or_empty "${STORE_RESULT:-}")"
    [ "$result" != '{}' ] || result="$(failed "${STORE_ERROR:-置き場の job が失敗した}")" ;;
  *) result="$(failed "mode は draft / publish / discard (got: ${mode})")"; mode=draft ;;
esac

usage="${USAGE:-}"
jq -e 'type == "object"' >/dev/null 2>&1 <<<"$usage" || usage=null

payload="$(jq -cn --argjson r "$result" --arg repo "$GH_REPO" --arg run_id "${RUN_ID:-}" --arg run_url "${RUN_URL:-}" \
  --arg mode "$mode" --arg trigger "${TRIGGER:-}" --arg draft_id "${DRAFT_ID:-}" --argjson usage "$usage" '
  ($r.kind // "" | if . == "" then "failed" else . end) as $kind
  | {
    repo: $repo, run_id: $run_id, run_url: $run_url, kind: $kind, mode: $mode, trigger: $trigger,
    product: ($r.product // ""), version: ($r.version // ""),
    range: {base: ($r.range.base // ""), head: ($r.range.head // "")},
    draft_id: (if $kind == "drafted" then ($r.draft_id // "") elif $mode != "draft" then $draft_id else "" end),
    previous_draft_id: (if $mode == "draft" then $draft_id else "" end),
    urls: {video: ($r.urls.video // ""), poster: ($r.urls.poster // ""), gif: ($r.urls.gif // ""), manifest: ($r.urls.manifest // "")},
    script: ($r.script // null),
    prs: (if $kind == "drafted" or $kind == "published" then ($r.prs // []) else [] end),
    fallbacks: (if $kind == "drafted" or $kind == "published" then ($r.fallbacks // []) else [] end),
    error: (if $kind == "failed" then ($r.error // "" | if . == "" then "原因が分からない失敗" else . end) else "" end),
    usage: (if $mode == "draft" then $usage else null end)
  }')"
signature="$(printf '%s' "$payload" | openssl dgst -sha256 -hmac "$AGENT_WEBHOOK_SECRET" -hex | sed 's/^.*= *//')"
printf '%s' "$payload" | "$CURL_CMD" -fsS --retry 3 --retry-all-errors -X POST \
  -H 'Content-Type: application/json' -H "X-Release-Demo-Signature: sha256=${signature}" \
  --data-binary @- "$WEBHOOK_URL" >/dev/null ||
  { echo "::error::agent の webhook に結果を送れなかった (${WEBHOOK_URL})" >&2; exit 1; }
kind="$(jq -r .kind <<<"$payload")"
echo "webhook に送った: ${kind}"

if [ "$kind" = failed ]; then
  echo "::error::$(jq -r .error <<<"$payload")" >&2
  exit 1
fi
