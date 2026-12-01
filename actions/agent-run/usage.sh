#!/usr/bin/env bash
# 実行 JSONL から usage (トークン数・コスト・実行時間) を集計し、schemas/agent-usage.schema.json の形の 1 行の JSON を
# GITHUB_OUTPUT の usage に書き、ログとジョブサマリーにも出す。actions/agent-run から、エージェントが失敗しても呼ばれる。
# 取れない項目は null にする。
#
# claude: claude-code-action の execution_file (JSON 配列または JSONL) の最後の result メッセージから取る。
# codex:  CODEX_HOME/sessions の最新の rollout JSONL の最後の token_count (total_token_usage) から取る。codex exec --json の
#         形なら turn.completed の usage を足し合わせる。実行時間は最初と最後の timestamp の差。コストは返さないので null。
# input_tokens はキャッシュから読んだ分を含めない。Codex の input_tokens はキャッシュ分を含むので差し引いて
# Claude の数え方にそろえる。
#
# 入力 (環境変数):
#   PROVIDER              - claude | codex
#   MODEL                 - 実際に渡したモデル
#   CLAUDE_EXECUTION_FILE - claude-code-action の execution_file
#   CODEX_HOME            - Codex の CODEX_HOME
#   GITHUB_OUTPUT / GITHUB_STEP_SUMMARY
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
provider="${PROVIDER:-}"
model="${MODEL:-}"
file=""
case "$provider" in
  claude) file="${CLAUDE_EXECUTION_FILE:-}" ;;
  codex)
    if [ -n "${CODEX_HOME:-}" ]; then
      file="$(mktemp)"
      [ -n "$(bash "$SELF_DIR/copy-codex-execution-log.sh" "$CODEX_HOME" "$file")" ] || file=""
    fi
    ;;
esac

empty="$(jq -cn --arg provider "$provider" --arg model "$model" '{
  provider: $provider, model: (if $model == "" then null else $model end),
  input_tokens: null, output_tokens: null, cache_read_input_tokens: null, cache_creation_input_tokens: null,
  cost_usd: null, duration_ms: null
}')"

case "$provider" in
  claude)
    program='
      (map(select(type == "object" and .type == "result")) | last) as $r
      | if $r == null then $empty else $empty + {
          input_tokens: $r.usage.input_tokens,
          output_tokens: $r.usage.output_tokens,
          cache_read_input_tokens: $r.usage.cache_read_input_tokens,
          cache_creation_input_tokens: $r.usage.cache_creation_input_tokens,
          cost_usd: $r.total_cost_usd,
          duration_ms: $r.duration_ms
        } end'
    ;;
  codex)
    program='
      def ms: if type == "string" then (capture("^(?<s>[^.Z+]+)(?<f>\\.[0-9]+)?") as $t
        | (($t.s + "Z") | fromdateiso8601) * 1000 + ((($t.f // ".0") | tonumber) * 1000)) else null end;
      def tokens($u): {
        input_tokens: (if $u.input_tokens == null then null else $u.input_tokens - ($u.cached_input_tokens // 0) end),
        output_tokens: $u.output_tokens,
        cache_read_input_tokens: $u.cached_input_tokens
      };
      (map(select(type == "object" and .type == "event_msg" and .payload.type == "token_count"
        and .payload.info.total_token_usage != null)) | last) as $count
      | [.[] | select(type == "object" and .type == "turn.completed" and .usage != null) | .usage] as $turns
      | [.[] | select(type == "object") | .timestamp | ms | select(. != null)] as $times
      | $empty
        + (if $count != null then tokens($count.payload.info.total_token_usage)
           elif ($turns | length) > 0 then tokens(reduce $turns[] as $t ({input_tokens: 0, cached_input_tokens: 0, output_tokens: 0};
             .input_tokens += ($t.input_tokens // 0)
             | .cached_input_tokens += ($t.cached_input_tokens // 0)
             | .output_tokens += ($t.output_tokens // 0)))
           else {} end)
        + (if ($times | length) > 1 then {duration_ms: (($times | max) - ($times | min) | round)} else {} end)'
    ;;
  *)
    echo "::error::provider must be claude or codex: ${provider}" >&2
    exit 1
    ;;
esac

usage="$empty"
if [ -n "$file" ] && [ -s "$file" ]; then
  # 壊れた行が混じっても usage のために止めない。読めた行だけで数える。
  usage="$(jq -cn --argjson empty "$empty" "[inputs] | $program" < <(jq -c 'if type == "array" then .[] else . end' "$file" 2>/dev/null || true))" ||
    usage="$empty"
fi

echo "usage: ${usage}"
printf 'usage=%s\n' "$usage" >> "$GITHUB_OUTPUT"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  jq -r '"| \(.provider) | \(.model // "-") | \(.input_tokens // "-") | \(.output_tokens // "-") | \(.cache_read_input_tokens // "-") | \(.cache_creation_input_tokens // "-") | \(.cost_usd // "-") | \(.duration_ms // "-") |"' <<<"$usage" |
    { printf '%s\n' '### Agent usage' '' '| provider | model | input | output | cache read | cache write | cost (USD) | duration (ms) |' '| --- | --- | --- | --- | --- | --- | --- | --- |'; cat; echo; } >> "$GITHUB_STEP_SUMMARY"
fi
