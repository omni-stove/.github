#!/usr/bin/env bash
# planner の入力を checkout の中の作業用ディレクトリ (.planner/、コミットしない) に置き、
# エージェントに渡すプロンプトと出力の JSON Schema を GITHUB_OUTPUT に書く。actions/planner-context から呼ばれる。
#
#   .planner/references/index.md   判断材料の一覧 (agent の API が返した順)。原文は同じディレクトリに置く
#   .planner/issue.md              Issue のタイトル・本文・コメント (planner の結果コメントは除く)
#   .planner/previous.json         前回の planner の結果。無ければ置かない
#   .planner/open-issues.tsv       open な Issue (number / labels / blocked / title)
#
# 入力 (環境変数):
#   ISSUE_NUMBER        - planning ラベルが付いた Issue
#   SENDER              - ラベルを付けた login
#   ALLOWED_USERS       - 起動を許す login (カンマ区切り)。空なら誰でも
#   AGENT_API_URL       - agent の API のベース URL。空なら判断材料を取りに行かない
#   AGENT_API_TOKEN     - agent の API の Bearer token
#   MAX_REFERENCE_BYTES - 判断材料の合計の上限 (バイト)
#   GH_REPO / GITHUB_WORKSPACE / GITHUB_OUTPUT
#   GH_CMD / CURL_CMD   - テスト用の差し替え
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_CMD="${GH_CMD:-gh}"
CURL_CMD="${CURL_CMD:-curl}"
MARKER='<!-- planner-result -->'
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
: "${ISSUE_NUMBER:?ISSUE_NUMBER is required}"

output() {
  local name="$1" value="$2" delimiter
  delimiter="PLANNER_$(openssl rand -hex 16)"
  printf '%s<<%s\n%s\n%s\n' "$name" "$delimiter" "$value" "$delimiter" >> "$GITHUB_OUTPUT"
}

if [ -n "${ALLOWED_USERS:-}" ]; then
  sender="$(tr '[:upper:]' '[:lower:]' <<<"${SENDER:-}")"
  allowed="$(tr '[:upper:]' '[:lower:]' <<<"$ALLOWED_USERS" | tr ',' '\n' | tr -d ' \t')"
  if [ -z "$sender" ] || ! grep -qxF -- "$sender" <<<"$allowed"; then
    echo "::notice::skipped: the planning label was added by '${SENDER:-}', who is not in allowed-users"
    output skip true
    exit 0
  fi
fi

workspace="${GITHUB_WORKSPACE:-$PWD}"
dir="$workspace/.planner"
rm -rf "$dir"
mkdir -p "$dir/references"
if [ -d "$workspace/.git/info" ] && ! grep -qxF '/.planner/' "$workspace/.git/info/exclude" 2>/dev/null; then
  echo '/.planner/' >> "$workspace/.git/info/exclude"
fi

issue="$("$GH_CMD" issue view "$ISSUE_NUMBER" --json number,title,body,url,comments)"
# 目印は誰でもコメントに書けるので、report が github.token で書いたものに限る。
is_result='(.author.login == "github-actions" or .author.login == "github-actions[bot]") and (.body | contains($marker))'
jq -r --arg marker "$MARKER" "
  \"# #\(.number) \(.title)\n\n\(.url)\n\n## 本文\n\n\(.body)\n\n## コメント\n\",
  (.comments[] | select(($is_result) | not) | \"### \(.author.login) (\(.createdAt))\n\n\(.body)\n\")
" <<<"$issue" > "$dir/issue.md"
previous="$(jq -r --arg marker "$MARKER" "[.comments[] | select($is_result)] | last | .body // \"\"" <<<"$issue" |
  awk '/^```json$/ { inside = 1; next } inside && /^```$/ { exit } inside { print }')"
if [ -n "$previous" ] && jq -e 'type == "object"' >/dev/null 2>&1 <<<"$previous"; then
  printf '%s\n' "$previous" > "$dir/previous.json"
fi

blocked=" $("$GH_CMD" api --paginate "repos/{owner}/{repo}/issues?state=open&per_page=100" \
  --jq '.[] | select(.pull_request == null and (.issue_dependencies_summary.total_blocked_by // 0) > 0) | .number' | tr '\n' ' ')"
"$GH_CMD" issue list --state open --limit 200 --json number,title,labels |
  jq -r --arg blocked "$blocked" --argjson self "$ISSUE_NUMBER" '
    .[] | select(.number != $self) | .number as $n
    | "\($n)\t\([.labels[].name] | join(","))\t\(if ($blocked | contains(" \($n) ")) then "blocked" else "-" end)\t\(.title)"' \
  > "$dir/open-issues.tsv"

truncated='[]'
origin() { sed -E 's#^([a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]+).*#\1#' <<<"$1"; }
{
  echo "# 判断材料"
  echo
} > "$dir/references/index.md"
if [ -n "${AGENT_API_URL:-}" ]; then
  : "${AGENT_API_TOKEN:?AGENT_API_TOKEN is required when agent-api-url is set}"
  api="${AGENT_API_URL%/}"
  repo="${GH_REPO:?GH_REPO is required}"
  list="$("$CURL_CMD" -fsS --get -H "Authorization: Bearer ${AGENT_API_TOKEN}" \
    --data-urlencode "repo=${repo}" --data-urlencode "issue=${ISSUE_NUMBER}" "${api}/planner/references")" ||
    { echo "::error::agent の API から判断材料の一覧を取れなかった (${api}/planner/references)" >&2; exit 1; }
  jq -e '.references | type == "array"' >/dev/null 2>&1 <<<"$list" ||
    { echo "::error::agent の API の返した判断材料の一覧が {\"references\": [...]} でない" >&2; exit 1; }
  budget="${MAX_REFERENCE_BYTES:-600000}"
  i=0
  while IFS= read -r ref; do
    i=$((i + 1))
    id="$(jq -r .id <<<"$ref")"
    title="$(jq -r .title <<<"$ref")"
    url="$(jq -r .url <<<"$ref")"
    type="$(jq -r .content_type <<<"$ref")"
    download="$(jq -r .download_url <<<"$ref")"
    [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "::error::判断材料の id が不正: ${id}" >&2; exit 1; }
    # token を agent 以外に送らない。
    [ "$(origin "$download")" = "$(origin "$api")" ] ||
      { echo "::error::判断材料 ${id} の download_url が agent-api-url と別のオリジン: ${download}" >&2; exit 1; }
    case "$type" in
      application/pdf) ext=.pdf ;;
      image/png) ext=.png ;;
      image/jpeg) ext=.jpg ;;
      image/gif) ext=.gif ;;
      image/webp) ext=.webp ;;
      application/json) ext=.json ;;
      text/html) ext=.html ;;
      text/csv) ext=.csv ;;
      text/*) ext=.md ;;
      *) ext= ;;
    esac
    file="$(printf '%02d' "$i")-${id}${ext}"
    "$CURL_CMD" -fsS -H "Authorization: Bearer ${AGENT_API_TOKEN}" -o "$dir/references/$file" "$download" ||
      { echo "::error::判断材料 ${id} を取れなかった (${download})" >&2; exit 1; }
    bytes="$(wc -c < "$dir/references/$file" | tr -d ' ')"
    note=
    if [ "$bytes" -gt "$budget" ]; then
      if [[ "$type" == text/* || "$type" == application/json ]] && [ "$budget" -gt 0 ]; then
        head -c "$budget" "$dir/references/$file" > "$dir/references/$file.part"
        mv "$dir/references/$file.part" "$dir/references/$file"
        action=truncated
        note=" (先頭 ${budget} バイトだけ。残りは渡していない)"
        budget=0
      else
        rm -f "$dir/references/$file"
        action=skipped
        note=" (上限を超えるため渡していない)"
        file=
      fi
      truncated="$(jq -c --arg id "$id" --arg title "$title" --arg action "$action" --argjson bytes "$bytes" \
        '. + [{id: $id, title: $title, action: $action, bytes: $bytes}]' <<<"$truncated")"
    else
      budget=$((budget - bytes))
    fi
    {
      echo "## ${i}. ${title}${note}"
      echo
      echo "- 元の URL: ${url}"
      echo "- 種類: ${type}"
      [ -z "$file" ] || echo "- ファイル: .planner/references/${file}"
      echo
    } >> "$dir/references/index.md"
  done < <(jq -c '.references[]' <<<"$list")
  [ "$i" -gt 0 ] || echo "判断材料は無い。" >> "$dir/references/index.md"
else
  echo "判断材料は無い。" >> "$dir/references/index.md"
fi

output skip false
output dir "$dir"
output truncated "$truncated"
output prompt "$(cat "$SELF_DIR/prompts/plan.md")"
# Claude Code の --json-schema は draft-07 の検証器で、2020-12 の "$schema" を解決できずに起動を止めるため、
# "$schema" と "$id" を外して渡す。本文のキーワードは draft-07 でも同じ意味になる。
output schema "$(jq -c 'del(."$schema", ."$id")' "$SELF_DIR/../../schemas/planner-result.schema.json")"
