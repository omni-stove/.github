#!/usr/bin/env bash
# investigator のエージェントに渡すプロンプトと出力の JSON Schema を GITHUB_OUTPUT に書く。
# actions/investigator-context から呼ばれる。
#
# 入力 (環境変数):
#   QUESTION               - 質問。空なら失敗する
#   DESIGN_DECISIONS_PATH  - 設計で採らなかった案を書いたファイルの repo からの相対パス。あれば先に読ませる
#   GITHUB_WORKSPACE / GITHUB_OUTPUT
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
decisions="${DESIGN_DECISIONS_PATH:-docs/design-decisions.md}"
[[ "${QUESTION:-}" =~ [^[:space:]] ]] || { echo "::error::question が空" >&2; exit 1; }

output() {
  local name="$1" value="$2" delimiter
  delimiter="INVESTIGATOR_$(openssl rand -hex 16)"
  printf '%s<<%s\n%s\n%s\n' "$name" "$delimiter" "$value" "$delimiter" >> "$GITHUB_OUTPUT"
}

read_decisions=""
[ ! -f "${GITHUB_WORKSPACE:-$PWD}/$decisions" ] ||
  read_decisions="First read \`${decisions}\`, the design decisions and the alternatives turned down. "

prompt="$(cat "$SELF_DIR/prompts/investigate.md")"
prompt="${prompt//'${READ_DECISIONS}'/$read_decisions}"

# 質問は置き換えのあとに足す。先に入れると、質問の中の ${READ_DECISIONS} まで置き換わる。
output prompt "$prompt"$'\n\n'"$QUESTION"
# "$schema" と "$id" を外す理由は proposer-context の collect.sh と同じ。
output schema "$(jq -c 'del(."$schema", ."$id")' "$SELF_DIR/../../schemas/investigator-result.schema.json")"
