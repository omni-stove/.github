#!/usr/bin/env bash
# release-demo の範囲 base..head と version を決め、checkout を head に切り替えて GITHUB_OUTPUT に書く。
# actions/release-demo-context から呼ばれる。
#
# 型ごとの「リリースの位置」(新しい順):
#   release   draft でも prerelease でもない Release のタグ
#   deploy    environment の deployment のうち success の status を持つものの SHA
#   workflow  release-workflow の成功した run の head_sha
#   tag       tag-pattern に合うタグ (作った日の新しい順)
# head は dispatch の HEAD、無ければ起動したイベントの位置、それも無ければ最新の位置。
# base は dispatch の BASE、無ければ head より後ろ (古い側) の位置のうち、head と違い head の祖先である最初のもの。
# 祖先に限るのは、ロールバックのデプロイや別ブランチのタグを前回とみなさないため。
#
# 出力: base / head (commit SHA)、version (head のタグ、無ければ YYYY-MM-DD-<sha7>。パスに使えない文字は -)
#
# 入力 (環境変数):
#   TRIGGER / BASE / HEAD / TAG_PATTERN / ENVIRONMENT / RELEASE_WORKFLOW
#   GITHUB_EVENT_NAME / GITHUB_EVENT_PATH / GITHUB_SHA / GH_REPO / GITHUB_OUTPUT
#   GH_CMD  - テスト用の差し替え
# checkout は全履歴とタグを持っていること (actions/checkout の fetch-depth: 0)。
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../release-demo-config/lib.sh
. "$SELF_DIR/../release-demo-config/lib.sh"
GH_CMD="${GH_CMD:-gh}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
: "${GH_REPO:?GH_REPO is required}"
trigger="${TRIGGER:-}"
pattern="${TAG_PATTERN:-*}"
event="${GITHUB_EVENT_PATH:-/dev/null}"
[ -s "$event" ] || event=/dev/null

commit_of() { git rev-parse -q --verify "$1^{commit}" 2>/dev/null; }
event_field() { jq -r "$1 // empty" "$event" 2>/dev/null || true; }

# The release points newest first, one "<sha>\t<tag>" per line (tag empty when the point is not a tag).
points() {
  case "$trigger" in
    release)
      "$GH_CMD" api "repos/${GH_REPO}/releases?per_page=100" \
        --jq '[.[] | select(.draft | not) | select(.prerelease | not)] | sort_by(.published_at) | reverse | .[].tag_name' |
        while IFS= read -r tag; do
          sha="$(commit_of "refs/tags/$tag")" || continue
          printf '%s\t%s\n' "$sha" "$tag"
        done ;;
    tag)
      git tag -l "$pattern" --sort=-creatordate | while IFS= read -r tag; do
        printf '%s\t%s\n' "$(commit_of "refs/tags/$tag")" "$tag"
      done ;;
    deploy)
      "$GH_CMD" api "repos/${GH_REPO}/deployments?environment=${ENVIRONMENT:-production}&per_page=50" --jq '.[] | "\(.id)\t\(.sha)"' |
        while IFS=$'\t' read -r id sha; do
          ok="$("$GH_CMD" api "repos/${GH_REPO}/deployments/${id}/statuses?per_page=100" --jq '[.[] | select(.state == "success")] | length')"
          if [ "$ok" != 0 ]; then printf '%s\t\n' "$sha"; fi
        done ;;
    workflow)
      [ -n "${RELEASE_WORKFLOW:-}" ] || fail "trigger: workflow には release-workflow が要る"
      id="$("$GH_CMD" api "repos/${GH_REPO}/actions/workflows?per_page=100" \
        --jq ".workflows[] | select(.name == \"${RELEASE_WORKFLOW}\" or (.path | endswith(\"/${RELEASE_WORKFLOW}\"))) | .id" | head -n1)"
      [ -n "$id" ] || fail "release-workflow '${RELEASE_WORKFLOW}' が ${GH_REPO} に無い"
      "$GH_CMD" api "repos/${GH_REPO}/actions/workflows/${id}/runs?status=success&per_page=50" --jq '.workflow_runs[].head_sha' |
        while IFS= read -r sha; do printf '%s\t\n' "$sha"; done ;;
    *) fail "trigger は release / deploy / workflow / tag (got: ${trigger})" ;;
  esac
}

head_tag=""
if [ -n "${HEAD:-}" ]; then
  head="$(commit_of "$HEAD")" || fail "head '${HEAD}' が見つからない"
  [ -z "$(git tag -l "$HEAD")" ] || head_tag="$HEAD"
else
  case "${GITHUB_EVENT_NAME:-}:${trigger}" in
    release:release) head_tag="$(event_field .release.tag_name)" ;;
    push:tag) head_tag="$(event_field .ref | sed 's#^refs/tags/##')" ;;
    deployment_status:deploy) head="$(event_field .deployment.sha)" ;;
    workflow_run:workflow) head="$(event_field .workflow_run.head_sha)" ;;
  esac
  if [ -n "$head_tag" ]; then
    head="$(commit_of "refs/tags/$head_tag")" || fail "タグ ${head_tag} が checkout に無い"
  fi
fi

all=""
if [ -z "${head:-}" ] || [ -z "${BASE:-}" ]; then
  all="$(points)"
fi
if [ -z "${head:-}" ]; then
  [ -n "$all" ] || fail "${trigger} のリリースの位置が 1 つも無い。head を指定して dispatch する"
  IFS=$'\t' read -r head head_tag <<<"$(head -n1 <<<"$all")"
fi
head="$(commit_of "$head")" || fail "head ${head} が checkout に無い"

if [ -n "${BASE:-}" ]; then
  base="$(commit_of "$BASE")" || fail "base '${BASE}' が見つからない"
else
  candidates="$(awk -F'\t' -v h="$head" 'found { print } $1 == h { found = 1 }' <<<"$all")"
  grep -q "^${head}"$'\t' <<<"$all" || candidates="$all"
  base=""
  while IFS=$'\t' read -r sha _; do
    [ -n "$sha" ] && [ "$sha" != "$head" ] || continue
    if git merge-base --is-ancestor "$sha" "$head" 2>/dev/null; then base="$sha"; break; fi
  done <<<"$candidates"
  [ -n "$base" ] || fail "head ${head:0:7} より前の ${trigger} の位置が見つからない (初めてのリリースなら base を指定して dispatch する)"
fi
[ "$base" != "$head" ] || fail "base と head が同じ (${head:0:7})"
git merge-base --is-ancestor "$base" "$head" || fail "base ${base:0:7} が head ${head:0:7} の祖先ではない"

if [ -z "$head_tag" ]; then
  head_tag="$(git tag -l "$pattern" --points-at "$head" --sort=-v:refname | head -n1)"
fi
if [ -n "$head_tag" ]; then
  version="$head_tag"
else
  version="$(TZ=UTC git show -s --date=format-local:%Y-%m-%d --format=%cd "$head")-${head:0:7}"
fi
version="$(printf '%s' "$version" | tr -c 'A-Za-z0-9._-' '-')"

git checkout -q --detach "$head"
echo "範囲: ${base:0:7}..${head:0:7} (version ${version})"
output base "$base"
output head "$head"
output version "$version"
