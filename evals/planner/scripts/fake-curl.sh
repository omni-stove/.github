#!/usr/bin/env bash
# actions/planner-context の collect.sh が agent の API を呼ぶ curl の代わりに、fixture の判断材料を返す。
# planner-eval.yml が CURL_CMD に渡す。
#
#   curl ... <api>/planner/references      -> references.json の一覧を API の形 (schemas/planner-references.schema.json) で返す
#   curl ... -o <file> <api>/planner/references/<id>
#                                           -> references/ の原文を <file> に置く
#
# 入力 (環境変数):
#   FIXTURE_DIR - fixture のディレクトリ (references.json と references/)
set -euo pipefail

: "${FIXTURE_DIR:?FIXTURE_DIR is required}"
out=
url=
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H|--data-urlencode) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done

case "$url" in
  */planner/references)
    jq --arg base "$url" '{references: [.[] | {id, title, url, content_type, download_url: "\($base)/\(.id)"}]}' \
      "$FIXTURE_DIR/references.json"
    ;;
  */planner/references/*)
    id="${url##*/}"
    file="$(jq -r --arg id "$id" '.[] | select(.id == $id) | .file' "$FIXTURE_DIR/references.json")"
    [ -n "$file" ] || { echo "fake-curl: no reference ${id}" >&2; exit 22; }
    if [ -n "$out" ]; then cp "$FIXTURE_DIR/references/$file" "$out"; else cat "$FIXTURE_DIR/references/$file"; fi
    ;;
  *)
    echo "fake-curl: unsupported url: ${url}" >&2
    exit 22
    ;;
esac
