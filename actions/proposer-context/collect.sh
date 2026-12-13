#!/usr/bin/env bash
# proposer の入力を checkout の中の作業用ディレクトリ (.proposer/、コミットしない) に置き、
# エージェントに渡すプロンプトと出力の JSON Schema を GITHUB_OUTPUT に書く。actions/proposer-context から呼ばれる。
#
#   .proposer/past-proposals.md   過去の提案 Issue (題名・状態・閉じた理由・閉じた Issue の最後のコメントの先頭)。open と closed の両方
#
# 入力 (環境変数):
#   MAX_PROPOSALS          - 提案の件数の上限 (0 以上の整数)
#   PROPOSAL_LABEL         - 過去の提案 Issue のラベル
#   DESIGN_DECISIONS_PATH  - non-goals を書いたファイルの repo からの相対パス
#   INSTRUCTIONS_FILE      - この repo の提案の方針を書いたファイルの repo からの相対パス。あればプロンプトの末尾に入れる
#   GH_REPO / GITHUB_WORKSPACE / GITHUB_OUTPUT
#   GH_CMD                 - テスト用の差し替え
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_CMD="${GH_CMD:-gh}"
COMMENT_CHARS=500
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
max="${MAX_PROPOSALS:-3}"
label="${PROPOSAL_LABEL:-proposal}"
decisions="${DESIGN_DECISIONS_PATH:-docs/design-decisions.md}"
instructions_file="${INSTRUCTIONS_FILE:-.github/proposer.md}"
[[ "$max" =~ ^[0-9]+$ ]] || { echo "::error::max-proposals は 0 以上の整数 (got: ${max})" >&2; exit 1; }

output() {
  local name="$1" value="$2" delimiter
  delimiter="PROPOSER_$(openssl rand -hex 16)"
  printf '%s<<%s\n%s\n%s\n' "$name" "$delimiter" "$value" "$delimiter" >> "$GITHUB_OUTPUT"
}

workspace="${GITHUB_WORKSPACE:-$PWD}"
dir="$workspace/.proposer"
rm -rf "$dir"
mkdir -p "$dir"
if [ -d "$workspace/.git/info" ] && ! grep -qxF '/.proposer/' "$workspace/.git/info/exclude" 2>/dev/null; then
  echo '/.proposer/' >> "$workspace/.git/info/exclude"
fi

# 閉じた Issue の最後のコメントは閉じた理由を書いたものであることが多いので、先頭だけ添える。
"$GH_CMD" issue list --label "$label" --state all --limit 300 --json number,title,state,stateReason,closedAt,comments |
  jq -r --argjson limit "$COMMENT_CHARS" '
    "# 過去の提案\n",
    if length == 0 then "過去の提案は無い。" else
      (.[] |
        "## #\(.number) \(.title)\n",
        "- state: \(.state | ascii_downcase)\(if (.stateReason // "") != "" then " (\(.stateReason | ascii_downcase))" else "" end)\(if (.closedAt // "") != "" then ", closed at \(.closedAt)" else "" end)",
        (if .state == "CLOSED" and (.comments | length) > 0 then
          (.comments | last | .body | gsub("\\s+"; " ") | if length > $limit then .[:$limit] + "…" else . end) as $c
          | "- last comment by \(.comments | last | .author.login): \($c)"
        else empty end),
        "")
    end' > "$dir/past-proposals.md"

if [ -f "$workspace/$decisions" ]; then
  decisions_note="\`${decisions}\` lists the designs this repository chose not to take (its non-goals): read it first."
else
  decisions_note="There is no \`${decisions}\`: no non-goals are written yet."
fi

policy=""
if [ -f "$workspace/$instructions_file" ]; then
  # checkout の外を指すパス (.. や symlink) は読まない。エージェントの Read を checkout の中に絞るのと同じ理由。
  case "$(readlink -f "$workspace/$instructions_file")" in
    "$(cd "$workspace" && pwd -P)"/*)
      policy="$(printf '## Proposal policy of this repository\n\nFollow this policy, written by the maintainers in `%s`, when choosing and writing the proposals.\n\n%s' \
        "$instructions_file" "$(cat "$workspace/$instructions_file")")" ;;
    *) echo "::warning::instructions-file が checkout の外を指すので読まない: ${instructions_file}" ;;
  esac
fi

prompt="$(cat "$SELF_DIR/prompts/propose.md")"
[ -z "$policy" ] || prompt+=$'\n\n'"$policy"
prompt="${prompt//'${MAX}'/$max}"
prompt="${prompt//'${DECISIONS_NOTE}'/$decisions_note}"

output dir "$dir"
output prompt "$prompt"
# Claude Code の --json-schema は draft-07 の検証器で、2020-12 の "$schema" を解決できずに起動を止めるため、
# "$schema" と "$id" を外して渡す。上限は呼び出しごとに変わるので schema ファイルには書かずここで足す。
output schema "$(jq -c --argjson max "$max" 'del(."$schema", ."$id") | .properties.proposals.maxItems = $max' \
  "$SELF_DIR/../../schemas/proposer-result.schema.json")"
