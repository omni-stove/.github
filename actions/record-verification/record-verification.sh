#!/usr/bin/env bash
# CI Gate が作り直しの差分を積む前に、この run の lint / test が積んだ後のコミットと同じ tree を検証したかを確かめ、
# そうなら検証の記録を書く。actions/record-verification から呼ばれる。作業ツリーはこの run の github.sha を checkout
# しておく。
#
# 引き継げるのは次をすべて満たすとき。満たさなければ inherit=false を返し、次の run が普通に検証する。
#   - ジョブの中で push した patch (pushed の印) が無い
#   - lint / test のジョブ (needs のうち precheck.yml と ci.yml の呼び出しを除いたもの) のどれもが、名前が
#     <ジョブ ID> か <ジョブ ID>-… の regen artifact を上げている
#   - すべての regen artifact に tree があり、同じ値で、空でない patch の 1 つを HEAD に当てた tree と一致する
# tree はジョブが報告した値を信じず、ここで patch を当てて求め直した値と突き合わせる。
#
# 出力 (GITHUB_OUTPUT):
#   inherit   - 'true' なら OUT_DIR/patch に積む patch 1 つを、OUT_DIR/record/record.json に記録を書いた
#   patch-dir - 積む patch のディレクトリ (inherit なら OUT_DIR/patch、そうでなければ PATCH_DIR)
#
# 入力 (環境変数):
#   PATCH_DIR     - download-artifact が regen-* を落としたディレクトリ
#   RESULTS       - 呼び出し側の toJSON(needs)
#   OUT_DIR       - 書き出し先
#   RUN_ID        - この run の ID (記録に残す。次の run の自動修正が失敗ログを引く)
#   GIT_CMD       - git コマンド名 (既定: git)
#   GITHUB_OUTPUT - 出力先
set -euo pipefail

: "${PATCH_DIR:?PATCH_DIR is required}"
: "${RESULTS:?RESULTS is required}"
: "${OUT_DIR:?OUT_DIR is required}"
: "${RUN_ID:?RUN_ID is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

GIT_CMD="${GIT_CMD:-git}"

skip() {
  echo "inherit=false" >> "$GITHUB_OUTPUT"
  echo "patch-dir=${PATCH_DIR}" >> "$GITHUB_OUTPUT"
  echo "::notice::検証を次の run に引き継がない: $1"
  exit 0
}

[ -z "$(find "$PATCH_DIR" -type f -name pushed)" ] || skip "ジョブの中で push した差分がある"

checks=$(jq -c '[to_entries[] | select((.value.outputs // {}) | has("proceed") or has("review-result") | not) | {key, value: .value.result}] | from_entries' <<<"$RESULTS")
[ "$checks" != '{}' ] || skip "lint / test のジョブが無い"

dirs=()
while IFS= read -r d; do dirs+=("$d"); done < <(find "$PATCH_DIR" -mindepth 1 -maxdepth 1 -type d -name 'regen-*' | sort)
[ "${#dirs[@]}" -gt 0 ] || skip "作り直しの artifact が無い"

while IFS= read -r job; do
  found=false
  for d in "${dirs[@]}"; do
    name="${d##*/regen-}"
    if [ "$name" = "$job" ] || [[ "$name" == "$job"-* ]]; then found=true; fi
  done
  [ "$found" = true ] || skip "${job} が検証した tree を残していない"
done < <(jq -r 'keys[]' <<<"$checks")

tree=""
patch=""
for d in "${dirs[@]}"; do
  [ -s "$d/tree" ] || skip "${d##*/} が検証した tree を残していない (pathspec の外にも変更があった)"
  t="$(tr -d '[:space:]' < "$d/tree")"
  [ -z "$tree" ] || [ "$t" = "$tree" ] || skip "ジョブごとに検証した tree が違う (${d##*/}: ${t}、他: ${tree})"
  tree="$t"
  [ -n "$patch" ] || [ ! -s "$d/regen.patch" ] || patch="$d/regen.patch"
done
[ -n "$patch" ] || skip "積む差分が無い"

index="$(mktemp)"
trap 'rm -f "$index"' EXIT
rm -f "$index"
GIT_INDEX_FILE="$index" "${GIT_CMD}" read-tree HEAD
GIT_INDEX_FILE="$index" "${GIT_CMD}" apply --cached --binary "$patch" || skip "${patch#"$PATCH_DIR"/} が HEAD に当たらない"
actual="$(GIT_INDEX_FILE="$index" "${GIT_CMD}" write-tree)"
[ "$actual" = "$tree" ] || skip "patch を当てた tree (${actual}) がジョブの報告 (${tree}) と違う"

mkdir -p "$OUT_DIR/patch/regen" "$OUT_DIR/record"
cp "$patch" "$OUT_DIR/patch/regen/regen.patch"
jq -n --arg tree "$tree" --arg run "$RUN_ID" --argjson results "$checks" \
  '{tree: $tree, run_id: ($run | tonumber), results: $results}' > "$OUT_DIR/record/record.json"
echo "inherit=true" >> "$GITHUB_OUTPUT"
echo "patch-dir=${OUT_DIR}/patch" >> "$GITHUB_OUTPUT"
echo "検証した tree ${tree} を次の run に引き継ぐ: $(jq -c . <<<"$checks")"
