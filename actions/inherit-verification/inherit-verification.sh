#!/usr/bin/env bash
# この run が検証するコミットと同じ tree を、同じ workflow の前の run がすでに検証していれば、その結果を返す。
# actions/inherit-verification から呼ばれる。記録は CI Gate が作り直しを積む前に上げる artifact "ci-verified"
# (actions/record-verification)。
#
# tree はこの run の SHA (pull_request ならベースとのマージコミット) のものと比べる。積んだ後にベースが進んで
# マージの結果が変わっていれば一致せず、引き継がない。
# 見るのは同じ workflow・同じ head ブランチ・pull_request の run の新しい方から MAX_RUNS 件。
#
# 出力 (GITHUB_OUTPUT):
#   inherited - 'true' なら引き継いだ
#   results   - 引き継いだ lint / test の結果 (ジョブ ID から result への JSON オブジェクト)
#   run-id    - 記録を上げた run の ID
#
# 入力 (環境変数):
#   REPO          - owner/repo
#   RUN_ID        - この run の ID
#   SHA           - この run が検証するコミット
#   HEAD_REF      - PR の head ブランチ名
#   MAX_RUNS      - 見る run の数 (既定: 5)
#   GH_CMD        - gh コマンド名 (既定: gh)
#   GITHUB_OUTPUT - 出力先
set -euo pipefail

: "${REPO:?REPO is required}"
: "${RUN_ID:?RUN_ID is required}"
: "${SHA:?SHA is required}"
: "${HEAD_REF:?HEAD_REF is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

GH_CMD="${GH_CMD:-gh}"
MAX_RUNS="${MAX_RUNS:-5}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

tree="$("$GH_CMD" api "repos/${REPO}/git/commits/${SHA}" --jq .tree.sha)"
workflow="$("$GH_CMD" api "repos/${REPO}/actions/runs/${RUN_ID}" --jq .workflow_id)"
branch="$(jq -rn --arg v "$HEAD_REF" '$v | @uri')"
runs="$("$GH_CMD" api "repos/${REPO}/actions/workflows/${workflow}/runs?branch=${branch}&event=pull_request&per_page=$((MAX_RUNS + 1))" \
  --jq '.workflow_runs[].id')"

while IFS= read -r run; do
  [ -n "$run" ] && [ "$run" != "$RUN_ID" ] || continue
  artifact="$("$GH_CMD" api "repos/${REPO}/actions/runs/${run}/artifacts?name=ci-verified" \
    --jq '[.artifacts[] | select(.expired | not)][0].id // empty')"
  [ -n "$artifact" ] || continue
  "$GH_CMD" api "repos/${REPO}/actions/artifacts/${artifact}/zip" > "$work/${run}.zip"
  record="$(unzip -p "$work/${run}.zip" record.json)"
  if [ "$(jq -r .tree <<<"$record")" = "$tree" ]; then
    {
      echo "inherited=true"
      echo "results=$(jq -c .results <<<"$record")"
      echo "run-id=${run}"
    } >> "$GITHUB_OUTPUT"
    echo "::notice::run ${run} が同じ tree (${tree}) を検証済みなので、lint / test の結果を引き継ぐ: $(jq -c .results <<<"$record")"
    exit 0
  fi
  echo "run ${run} の検証した tree ($(jq -r .tree <<<"$record")) はこの run の tree (${tree}) と違う"
done < <(head -n "$((MAX_RUNS + 1))" <<<"$runs")

echo "inherited=false" >> "$GITHUB_OUTPUT"
echo "同じ tree (${tree}) を検証した run は無い"
