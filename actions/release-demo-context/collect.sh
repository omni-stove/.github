#!/usr/bin/env bash
# release-demo の台本の材料を checkout の中の作業用ディレクトリ (.release-demo/、コミットしない) に置き、
# エージェントに渡すプロンプトと出力の JSON Schema を GITHUB_OUTPUT に書く。actions/release-demo-context から呼ばれる。
#
#   .release-demo/prs.md                    範囲内の PR (題名・本文・ラベル・変更したファイル・diff のパス)
#   .release-demo/diffs/<owner>__<name>__<number>.diff   除外したパスを除いた diff (DIFF_CHARS で切る)
#   .release-demo/surface/<owner>/<name>/   caller の repo 以外の surface の既定ブランチ
#   .release-demo/previous-script.json      作り直しのとき、前の下書きの台本
#
# PR は caller の repo では base..head に merge commit があるもの、他の repo (surface と sources) では
# base と head のコミット日時の間に merge したもの。除外のラベルが付いた PR と、除外のパスだけを変えた PR は外す。
#
# 出力: prompt / schema / prs (載せうる PR の [{repo, number, title, url}]) / count (その件数)
#
# 入力 (環境変数):
#   CONFIG        - actions/release-demo-config の config
#   BASE / HEAD / VERSION - actions/release-demo-context の range.sh の出力
#   MAX_SCENES    - シーンの数の上限
#   DRAFT_ID      - 作り直すときの前の下書きの id (空なら作り直しではない)
#   INSTRUCTIONS  - 作り直しの指示
#   GH_TOKEN      - PR を読み、surface を clone するトークン
#   GH_REPO / GITHUB_WORKSPACE / GITHUB_OUTPUT
#   GH_CMD / CURL_CMD / GIT_URL_BASE - テスト用の差し替え
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../release-demo-config/lib.sh
. "$SELF_DIR/../release-demo-config/lib.sh"
GH_CMD="${GH_CMD:-gh}"
CURL_CMD="${CURL_CMD:-curl}"
GIT_URL_BASE="${GIT_URL_BASE:-https://github.com}"
BODY_CHARS=4000
DIFF_CHARS=20000
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
: "${GH_REPO:?GH_REPO is required}"
: "${CONFIG:?CONFIG is required}"
: "${BASE:?BASE is required}"
: "${HEAD:?HEAD is required}"
max="${MAX_SCENES:-6}"
[[ "$max" =~ ^[1-9][0-9]*$ ]] || fail "max-scenes は 1 以上の整数 (got: ${max})"

workspace="${GITHUB_WORKSPACE:-$PWD}"
dir="$workspace/.release-demo"
rm -rf "$dir"
mkdir -p "$dir/diffs" "$dir/surface"
if [ -d "$workspace/.git/info" ] && ! grep -qxF '/.release-demo/' "$workspace/.git/info/exclude" 2>/dev/null; then
  echo '/.release-demo/' >> "$workspace/.git/info/exclude"
fi

from="$(git -C "$workspace" show -s --format=%ct "$BASE")"
to="$(git -C "$workspace" show -s --format=%ct "$HEAD")"
iso() { jq -rn --argjson t "$1" '$t | todate'; }
git -C "$workspace" rev-list "${BASE}..${HEAD}" > "$dir/commits"

repos="$(jq -r --arg self "$GH_REPO" '
  ([.surface[].repo] | unique) as $surfaces
  | [$self] + $surfaces + .sources
  | reduce .[] as $r ([]; if index([$r]) then . else . + [$r] end)
  | .[] | "\(.)\t\(if ($surfaces | index([.])) then "surface" else "source" end)"' <<<"$CONFIG")"

all='[]'
while IFS=$'\t' read -r repo role; do
  if [ "$repo" = "$GH_REPO" ]; then
    # A rebase or squash merge stamps its commit with the merge time, so a day either side of the range covers the
    # PRs whose merge commit is in base..head; the commit list then decides.
    window="merged:$(iso $((from - 86400)))..$(iso $((to + 86400)))"
  else
    window="merged:$(iso "$from")..$(iso "$to")"
  fi
  list="$("$GH_CMD" pr list -R "$repo" --state merged --search "$window" --limit 200 \
    --json number,title,body,labels,mergedAt,mergeCommit,url,files)" || fail "${repo} の PR を読めない (agent App がその repo に install されているか確かめる)"
  if [ "$repo" = "$GH_REPO" ]; then
    list="$(jq -c --rawfile commits "$dir/commits" '($commits | split("\n")) as $c | [.[] | select(.mergeCommit.oid as $o | $c | index([$o]))]' <<<"$list")"
  fi
  all="$(jq -c --arg repo "$repo" --arg role "$role" --argjson items "$list" '. + [$items[] | . + {repo: $repo, role: $role}]' <<<"$all")"
done <<<"$repos"

# Glob to regex: ** spans directories (and **/ may match none), * and ? stay within one.
prs="$(jq -c --argjson config "$CONFIG" '
  def glob: "^" + (gsub("(?<c>[.+^$(){}|\\[\\]\\\\])"; "\\\(.c)")
    | gsub("\\*\\*/"; "\u0001") | gsub("\\*\\*"; "\u0002") | gsub("\\*"; "[^/]*") | gsub("\\?"; "[^/]")
    | gsub("\u0001"; "(.*/)?") | gsub("\u0002"; ".*")) + "$";
  ($config.exclude.labels) as $labels
  | [$config.exclude.paths[] | glob] as $paths
  | [.[]
    | select([.labels[].name] | any(. as $l | $labels | index([$l])) | not)
    | .kept = [.files[].path | select(. as $p | $paths | any(. as $re | $p | test($re)) | not)]
    | select((.files | length) == 0 or (.kept | length) > 0)]
  | sort_by(.mergedAt)' <<<"$all")"
count="$(jq length <<<"$prs")"

{
  echo "# 範囲内の PR"
  echo
  echo "${GH_REPO} の ${BASE:0:7}..${HEAD:0:7} ($(iso "$from") から $(iso "$to") まで)。${count} 件。"
  echo
  [ "$count" != 0 ] || echo "載せうる PR は無い。"
} > "$dir/prs.md"
while IFS= read -r pr; do
  repo="$(jq -r .repo <<<"$pr")"
  number="$(jq -r .number <<<"$pr")"
  diff_file="diffs/${repo/\//__}__${number}.diff"
  jq -r '.kept[]' <<<"$pr" > "$dir/kept"
  "$GH_CMD" pr diff "$number" -R "$repo" 2>/dev/null |
    awk 'NR == FNR { keep[$0] = 1; next }
         /^diff --git / { path = $4; sub(/^b\//, "", path); on = (path in keep) }
         on' "$dir/kept" - | head -c "$DIFF_CHARS" > "$dir/$diff_file" || true
  jq -r --arg diff ".release-demo/$diff_file" --argjson limit "$BODY_CHARS" '
    "## \(.repo)#\(.number) \(.title)\n",
    "- role: \(if .role == "surface" then "surface (filmed)" else "source (not filmed)" end)",
    "- url: \(.url)",
    "- merged at: \(.mergedAt)",
    "- labels: \([.labels[].name] | join(", "))",
    "- files: \(.kept | join(", "))",
    "- diff: `\($diff)`",
    "",
    ((.body // "") | if length > $limit then .[:$limit] + "…" else . end),
    ""' <<<"$pr" >> "$dir/prs.md"
done < <(jq -c '.[]' <<<"$prs")
rm -f "$dir/kept" "$dir/commits"

surfaces=""
while IFS=$'\t' read -r repo url; do
  [ -n "$repo" ] || continue
  if [ "$repo" = "$GH_REPO" ]; then
    where="the repository root"
  else
    where="\`.release-demo/surface/${repo}\`"
    if [ "$count" != 0 ]; then
      auth="Authorization: Basic $(printf 'x-access-token:%s' "${GH_TOKEN:-}" | base64 | tr -d '\n')"
      git -c "http.extraHeader=${auth}" clone -q --depth 1 "${GIT_URL_BASE}/${repo}.git" "$dir/surface/$repo" ||
        fail "surface ${repo} を clone できない (agent App がその repo に install されているか確かめる)"
      rm -rf "$dir/surface/$repo/.git"
    fi
  fi
  surfaces+="- \`${repo}\` served at ${url}: ${where}"$'\n'
done < <(jq -r '.surface[] | "\(.repo)\t\(.url)"' <<<"$CONFIG")
[ -n "$surfaces" ] || surfaces="- none: every scene must be a card"$'\n'

redo=""
if [ -n "${DRAFT_ID:-}" ]; then
  [[ "$DRAFT_ID" =~ ^[0-9a-f]{32}$ ]] || fail "draft_id は 32 桁の 16 進 (got: ${DRAFT_ID})"
  manifest_url="$(jq -r '.storage.public_url' <<<"$CONFIG")/drafts/${DRAFT_ID}/manifest.json"
  if "$CURL_CMD" -fsS "$manifest_url" | jq -e '.script | type == "object"' >/dev/null 2>&1; then
    "$CURL_CMD" -fsS "$manifest_url" | jq '.script' > "$dir/previous-script.json"
    redo="This revises an earlier script, \`.release-demo/previous-script.json\`. Keep what the reviewer's instructions below do not ask to change."
  else
    echo "::warning::前の下書きの台本を読めない (${manifest_url})。作り直しの指示だけで書く"
  fi
  if [ -n "${INSTRUCTIONS:-}" ]; then
    redo="$(printf '%s\n\n## Reviewer instructions\n\nThe reviewer of the earlier draft asked for the following; follow it.\n\n%s' "${redo:-This revises an earlier draft of the video.}" "$INSTRUCTIONS")"
  fi
fi

audience="$(jq -r '.audience.who | if . == "" then "the users of the product" else . end' <<<"$CONFIG")"
language="$(jq -r '.audience.language' <<<"$CONFIG")"
prompt="$(cat "$SELF_DIR/prompts/script.md")"
prompt="${prompt//'${RANGE}'/"\`${GH_REPO}\` ${BASE:0:7}..${HEAD:0:7}, version ${VERSION:-}"}"
prompt="${prompt//'${AUDIENCE}'/$audience}"
prompt="${prompt//'${LANGUAGE}'/$language}"
prompt="${prompt//'${SURFACES}'/${surfaces%$'\n'}}"
prompt="${prompt//'${MAX_SCENES}'/$max}"
[ -z "$redo" ] || prompt+=$'\n\n## Revision\n\n'"$redo"

output prompt "$prompt"
# Claude Code の --json-schema は draft-07 の検証器で、2020-12 の "$schema" を解決できずに起動を止めるため外す。
output schema "$(jq -c --argjson max "$max" 'del(."$schema", ."$id") | .properties.scenes.maxItems = $max' \
  "$SELF_DIR/../../schemas/release-demo-script.schema.json")"
output prs "$(jq -c '[.[] | {repo, number, title, url}]' <<<"$prs")"
output count "$count"
echo "載せうる PR: ${count} 件"
