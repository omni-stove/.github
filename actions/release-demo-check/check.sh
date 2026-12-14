#!/usr/bin/env bash
# release-demo のエージェントの台本を検証し、撮影に進むかと webhook に返す結果の途中までを GITHUB_OUTPUT に書く。
# actions/release-demo-check から呼ばれる。
#
# 出力:
#   render  - true なら撮影に進む (載せうる PR があり、台本が schema に合い、シーンが 1 つ以上)
#   result  - schemas/release-demo-webhook.schema.json の一部 (kind・product・version・range・script・prs・error)。
#             render が true なら kind は空で、撮影の job が drafted にする
#
# 入力 (環境変数):
#   AGENT_OUTCOME  - エージェントの step の outcome (載せうる PR が無くて動かさなかったら skipped)
#   STRUCTURED     - エージェントの構造化出力 (schemas/release-demo-script.schema.json)
#   COUNT / PRS    - actions/release-demo-context の count / prs
#   CONFIG         - actions/release-demo-config の config
#   BASE / HEAD / VERSION / MAX_SCENES / GITHUB_OUTPUT
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../release-demo-config/lib.sh
. "$SELF_DIR/../release-demo-config/lib.sh"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
: "${CONFIG:?CONFIG is required}"
max="${MAX_SCENES:-6}"
[[ "$max" =~ ^[0-9]+$ ]] || max=6

result() {
  jq -cn --argjson config "$CONFIG" --arg version "${VERSION:-}" --arg base "${BASE:-}" --arg head "${HEAD:-}" \
    --arg kind "$1" --argjson script "$2" --argjson prs "$3" --arg error "$4" \
    '{kind: $kind, product: $config.product, version: $version, range: {base: $base, head: $head},
      script: $script, prs: $prs, error: $error}'
}

render=false
if [ "${COUNT:-0}" = 0 ]; then
  out="$(result no_changes null '[]' "")"
elif [ "${AGENT_OUTCOME:-}" != success ]; then
  out="$(result failed null '[]' "台本のエージェントが失敗した (outcome: ${AGENT_OUTCOME:-none})")"
else
  schema="$(mktemp)"
  trap 'rm -f "$schema"' EXIT
  jq --argjson max "$max" '.properties.scenes.maxItems = $max' "$SELF_DIR/../../schemas/release-demo-script.schema.json" > "$schema"
  if ! errors="$(bash "$SELF_DIR/../agent-run/validate-json-schema.sh" "$schema" <<<"${STRUCTURED:-}" 2>&1)"; then
    out="$(result failed null '[]' "台本が schema に合わない: ${errors}")"
  else
    script="$(jq -c . <<<"$STRUCTURED")"
    if [ "$(jq '.scenes | length' <<<"$script")" = 0 ]; then
      out="$(result no_changes "$script" '[]' "")"
    else
      prs="$(jq -c --argjson script "$script" '
        ([$script.scenes[].prs[]] | unique) as $named
        | [.[] | select(("\(.repo)#\(.number)") as $k | $named | index([$k]))]' <<<"${PRS:-[]}")"
      out="$(result "" "$script" "$prs" "")"
      render=true
    fi
  fi
fi

echo "台本: $(jq -r 'if .kind == "" then "\(.script.scenes | length) シーン" else .kind end' <<<"$out")"
output result "$out"
output render "$render"
