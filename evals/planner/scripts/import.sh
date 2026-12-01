#!/usr/bin/env bash
# 運用で planner が計画した Issue を、その計画を立てたときの入力のまま evals/planner/fixtures/<name>/ に落とす。
# 注釈 (annotations.json) は空の雛形だけを置く。人が observed-plan.json と見比べて書く (README.md)。
#
#   bash import.sh <owner/repo> <issue-number> <name> [--until <ISO 8601>]
#
# --until を省くと、Issue に付いた最後の planner の結果コメントの時刻にする。その結果を出した run が見た入力
# (それより前のコメント、その時刻の既定ブランチの先頭のコミット、そのとき open だった Issue) を再現し、
# その結果コメントの計画を observed-plan.json に置く。結果コメントが無ければ今の時刻にする。
# open な Issue の blocked は今の依存関係で近似する (過去の依存関係は API で取れないため)。
#
# 入力 (環境変数):
#   AGENT_API_URL / AGENT_API_TOKEN - 判断材料を取る agent の API (planner.yml の agent-api-url と同じ)。無ければ判断材料なし
#   GH_CMD / CURL_CMD               - テスト用の差し替え
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_CMD="${GH_CMD:-gh}"
CURL_CMD="${CURL_CMD:-curl}"
MARKER='<!-- planner-result -->'

usage() { echo "usage: import.sh <owner/repo> <issue-number> <name> [--until <ISO 8601>]" >&2; exit 2; }
[ $# -ge 3 ] || usage
repo="$1" number="$2" name="$3"
shift 3
until=
while [ $# -gt 0 ]; do
  case "$1" in
    --until) until="${2:?--until needs a time}"; shift 2 ;;
    *) usage ;;
  esac
done
[[ "$name" =~ ^[a-z0-9-]+$ ]] || { echo "name must match ^[a-z0-9-]+$: ${name}" >&2; exit 2; }

dir="$SELF_DIR/../fixtures/$name"
[ ! -e "$dir/issue.json" ] || { echo "fixture already exists: ${dir}" >&2; exit 1; }
mkdir -p "$dir"

issue="$("$GH_CMD" issue view "$number" -R "$repo" --json number,title,body,url,comments)"
is_result='(.author.login == "github-actions" or .author.login == "github-actions[bot]") and (.body | contains($marker))'
replayed=null
if [ -z "$until" ]; then
  replayed="$(jq -c --arg marker "$MARKER" "[.comments[] | select($is_result)] | last" <<<"$issue")"
  until="$(jq -r '.createdAt // empty' <<<"$replayed")"
  [ -n "$until" ] || until="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
fi

jq --arg until "$until" '.comments |= [.[] | select(.createdAt < $until)]' <<<"$issue" > "$dir/issue.json"
if [ "$replayed" != null ]; then
  jq -r '.body' <<<"$replayed" | awk '/^```json$/ { inside = 1; next } inside && /^```$/ { exit } inside { print }' |
    jq . > "$dir/observed-plan.json"
fi

ref="$("$GH_CMD" api "repos/${repo}/commits?until=${until}&per_page=1" --jq '.[0].sha')"
[ -n "$ref" ] || { echo "no commit before ${until} in ${repo}" >&2; exit 1; }

blocked="$("$GH_CMD" api --paginate "repos/${repo}/issues?state=open&per_page=100" \
  --jq '.[] | select(.pull_request == null and (.issue_dependencies_summary.total_blocked_by // 0) > 0) | .number' | jq -sc .)"
"$GH_CMD" issue list -R "$repo" --state all --limit 1000 --json number,title,labels,createdAt,closedAt |
  jq --arg until "$until" --argjson self "$number" --argjson blocked "$blocked" '
    [.[] | select(.number != $self and .createdAt < $until and (.closedAt == null or .closedAt > $until))
     | {number, title, labels: [.labels[].name], blocked: (.number as $n | $blocked | index($n) != null)}]
    | sort_by(.number)' > "$dir/open-issues.json"

echo '[]' > "$dir/references.json"
if [ -n "${AGENT_API_URL:-}" ]; then
  : "${AGENT_API_TOKEN:?AGENT_API_TOKEN is required when AGENT_API_URL is set}"
  api="${AGENT_API_URL%/}"
  list="$("$CURL_CMD" -fsS --get -H "Authorization: Bearer ${AGENT_API_TOKEN}" \
    --data-urlencode "repo=${repo}" --data-urlencode "issue=${number}" "${api}/planner/references")"
  mkdir -p "$dir/references"
  i=0
  while IFS= read -r ref_json; do
    i=$((i + 1))
    id="$(jq -r .id <<<"$ref_json")"
    [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "invalid reference id: ${id}" >&2; exit 1; }
    file="$(printf '%02d' "$i")-${id}"
    "$CURL_CMD" -fsS -H "Authorization: Bearer ${AGENT_API_TOKEN}" -o "$dir/references/$file" "$(jq -r .download_url <<<"$ref_json")"
    jq --argjson ref "$ref_json" --arg file "$file" '. + [$ref | {id, title, url, content_type, file: $file}]' \
      "$dir/references.json" > "$dir/references.json.tmp"
    mv "$dir/references.json.tmp" "$dir/references.json"
  done < <(jq -c '.references[]' <<<"$list")
fi

jq -n --arg repo "$repo" --arg ref "$ref" --arg source "$(jq -r .url <<<"$issue")" --arg until "$until" \
  '{repo: {repository: $repo, ref: $ref}, instructions: "", source: {issue: $source, until: $until}}' > "$dir/fixture.json"
[ -e "$dir/annotations.json" ] ||
  echo '{"open_points": [], "not_to_ask": [], "manual_steps": [], "dependencies": [], "answers": []}' | jq . > "$dir/annotations.json"

echo "wrote ${dir}"
echo "next: fill annotations.json (see evals/planner/README.md)"
