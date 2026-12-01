#!/usr/bin/env bash
# 作業ツリーのうち PATHSPEC の範囲を HEAD と比べ、追加・変更・削除を git apply できる binary patch にして OUT に書く。
# actions/regen-diff から呼ばれる。差分が無ければ空のファイルを書く。
# TREE_OUT を渡すと、作業ツリー全体が HEAD に patch を当てたものと同じとき、その tree の SHA を書く。
# この後でジョブが走らせる検査は、その tree を検証したことになる (CI Gate が検証済みの tree として次の run に引き継ぐ)。
# PATHSPEC の外にも変更があれば、検査した中身は patch を当てたコミットと違うので書かない。
#
# 入力 (環境変数):
#   PATHSPEC      - 範囲 (git の pathspec。1 行に 1 つ。空行は無視する)
#   OUT           - patch の書き出し先
#   TREE_OUT      - tree の SHA の書き出し先 (任意)
#   GIT_CMD       - git コマンド名 (既定: git)
#   GITHUB_OUTPUT - 出力先 (changed)
set -euo pipefail

: "${PATHSPEC:?PATHSPEC is required}"
: "${OUT:?OUT is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

GIT_CMD="${GIT_CMD:-git}"

specs=()
while IFS= read -r spec; do
  spec="$(printf '%s' "$spec" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  [ -z "$spec" ] || specs+=("$spec")
done <<<"$PATHSPEC"
[ "${#specs[@]}" -gt 0 ] || { echo "::error::pathspec が空"; exit 1; }

mkdir -p "$(dirname "$OUT")"

# 新しくできたファイル (Unity の .meta など) も拾うには index に載せる必要がある。呼び出し側のジョブの index を
# 書き換えないよう、写しの index に載せて比べる。add を pathspec で絞らないのは、まだどのファイルにも当たらない
# pathspec (.meta の無いリポジトリの "*.meta" など) で add が落ちるため。
index="$(mktemp)"
patched="$(mktemp)"
trap 'rm -f "$index" "$patched"' EXIT
# -p で index の mtime を保つ。写しの mtime が新しいと、index と同じ秒に書き換えた同じ大きさのファイルを git が
# 変更無しと見なす (racy git の判定が効かない)。
cp -p "$("${GIT_CMD}" rev-parse --git-path index)" "$index"
GIT_INDEX_FILE="$index" "${GIT_CMD}" add -A
GIT_INDEX_FILE="$index" "${GIT_CMD}" diff --cached --binary HEAD -- "${specs[@]}" > "$OUT"

if [ -n "${TREE_OUT:-}" ]; then
  mkdir -p "$(dirname "$TREE_OUT")"
  rm -f "$TREE_OUT"
  rm -f "$patched"
  GIT_INDEX_FILE="$patched" "${GIT_CMD}" read-tree HEAD
  [ ! -s "$OUT" ] || GIT_INDEX_FILE="$patched" "${GIT_CMD}" apply --cached --binary "$OUT"
  whole="$(GIT_INDEX_FILE="$index" "${GIT_CMD}" write-tree)"
  if [ "$whole" = "$(GIT_INDEX_FILE="$patched" "${GIT_CMD}" write-tree)" ]; then
    echo "$whole" > "$TREE_OUT"
  else
    echo "::warning::pathspec の外にも変更があるので、このジョブの検査は次の run に引き継がない:"
    GIT_INDEX_FILE="$index" "${GIT_CMD}" diff --cached --name-status HEAD -- . "${specs[@]/#/:(exclude)}"
  fi
fi

if [ -s "$OUT" ]; then
  echo "changed=true" >> "$GITHUB_OUTPUT"
  echo "::notice::作り直しで差分が出た:"
  GIT_INDEX_FILE="$index" "${GIT_CMD}" diff --cached --name-status HEAD -- "${specs[@]}"
else
  echo "changed=false" >> "$GITHUB_OUTPUT"
  echo "No regenerated changes."
fi
