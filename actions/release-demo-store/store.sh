#!/usr/bin/env bash
# release-demo の動画をオブジェクトストレージ (R2 / S3、S3 API) に置く。actions/release-demo-store から呼ばれる。
# 結果 (schemas/release-demo-webhook.schema.json の一部) を GITHUB_OUTPUT の result に書く。
#
#   OP=draft    OUT_DIR の demo.mp4 / poster.jpg / demo.gif と manifest.json を drafts/<新しい id>/ に上げる。kind: drafted
#   OP=publish  drafts/<DRAFT_ID>/ の 4 つを、その manifest.json の <product>/<version>/ にコピーする。kind: published
#               同じ version が既にあれば上書きする
#   OP=discard  drafts/<DRAFT_ID>/ を消す。無くても成功にする。kind: discarded
#
# 下書きの id は推測できない 32 桁の 16 進で、下書きの URL を知らない人には見つけられない (バケットの一覧は公開しない前提)。
#
# 入力 (環境変数):
#   OP / CONFIG (actions/release-demo-config の config) / DRAFT_ID
#   RESULT   - OP=draft のとき、actions/release-demo-check の result (manifest に入れる)
#   OUT_DIR  - OP=draft のとき、actions/release-demo-render の出力ディレクトリ (fallbacks.json も読む)
#   AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY / GITHUB_OUTPUT
#   AWS_CMD  - テスト用の差し替え
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../release-demo-config/lib.sh
. "$SELF_DIR/../release-demo-config/lib.sh"
AWS_CMD="${AWS_CMD:-aws}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
: "${CONFIG:?CONFIG is required}"
[ -n "${AWS_ACCESS_KEY_ID:-}" ] && [ -n "${AWS_SECRET_ACCESS_KEY:-}" ] ||
  fail "置き場の認証情報 RELEASE_DEMO_S3_ACCESS_KEY_ID / RELEASE_DEMO_S3_SECRET_ACCESS_KEY が secrets に無い"

bucket="$(jq -r .storage.bucket <<<"$CONFIG")"
public="$(jq -r .storage.public_url <<<"$CONFIG")"
endpoint="$(jq -r .storage.endpoint <<<"$CONFIG")"
AWS_DEFAULT_REGION="$(jq -r .storage.region <<<"$CONFIG")"
export AWS_DEFAULT_REGION
# R2 rejects the checksum headers newer AWS CLIs add by default.
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
FILES=(demo.mp4 poster.jpg demo.gif manifest.json)

s3() {
  if [ -n "$endpoint" ]; then "$AWS_CMD" s3 "$@" --endpoint-url "$endpoint" --only-show-errors
  else "$AWS_CMD" s3 "$@" --only-show-errors; fi
}
content_type() {
  case "$1" in
    *.mp4) echo video/mp4 ;; *.jpg) echo image/jpeg ;; *.gif) echo image/gif ;; *.json) echo application/json ;;
  esac
}
urls() { jq -cn --arg b "$public/$1" '{video: "\($b)/demo.mp4", poster: "\($b)/poster.jpg", gif: "\($b)/demo.gif", manifest: "\($b)/manifest.json"}'; }
check_id() { [[ "${DRAFT_ID:-}" =~ ^[0-9a-f]{32}$ ]] || fail "draft_id は 32 桁の 16 進 (got: ${DRAFT_ID:-})"; }

case "${OP:-}" in
  draft)
    : "${OUT_DIR:?OUT_DIR is required}"
    : "${RESULT:?RESULT is required}"
    id="$(openssl rand -hex 16)"
    fallbacks='[]'
    [ ! -f "$OUT_DIR/fallbacks.json" ] || fallbacks="$(jq -c . "$OUT_DIR/fallbacks.json")"
    out="$(jq -c --arg id "$id" --argjson urls "$(urls "drafts/$id")" --argjson fallbacks "$fallbacks" \
      '. + {kind: "drafted", draft_id: $id, urls: $urls, fallbacks: $fallbacks, error: ""}' <<<"$RESULT")"
    jq --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{product, version, range, script, prs, fallbacks, draft_id, created_at: $at}' \
      <<<"$out" > "$OUT_DIR/manifest.json"
    for f in "${FILES[@]}"; do
      [ -s "$OUT_DIR/$f" ] || fail "撮影の出力に $f が無い"
      s3 cp "$OUT_DIR/$f" "s3://${bucket}/drafts/${id}/${f}" --content-type "$(content_type "$f")" --cache-control no-store ||
        fail "下書きの $f を上げられない (s3://${bucket}/drafts/${id}/)"
    done
    echo "下書き: $(jq -r .urls.video <<<"$out")" ;;
  publish)
    check_id
    manifest="$(s3 cp "s3://${bucket}/drafts/${DRAFT_ID}/manifest.json" -)" || fail "下書き ${DRAFT_ID} が無い (消したか、別の置き場)"
    product="$(jq -r '.product // ""' <<<"$manifest")"
    version="$(jq -r '.version // ""' <<<"$manifest")"
    [[ "$product" =~ ^[A-Za-z0-9._-]+$ && "$version" =~ ^[A-Za-z0-9._-]+$ ]] ||
      fail "下書きの manifest の product / version がパスに使えない (${product}/${version})"
    prefix="${product}/${version}"
    for f in "${FILES[@]}"; do
      s3 cp "s3://${bucket}/drafts/${DRAFT_ID}/${f}" "s3://${bucket}/${prefix}/${f}" \
        --content-type "$(content_type "$f")" --metadata-directive REPLACE --cache-control "public, max-age=300" ||
        fail "$f を公開のパスにコピーできない (s3://${bucket}/${prefix}/)"
    done
    out="$(jq -c --argjson urls "$(urls "$prefix")" \
      '{kind: "published", product, version, range, script, prs, fallbacks: (.fallbacks // []), urls: $urls, error: ""}' <<<"$manifest")"
    echo "公開: $(jq -r .urls.video <<<"$out")" ;;
  discard)
    check_id
    s3 rm "s3://${bucket}/drafts/${DRAFT_ID}/" --recursive || fail "下書き ${DRAFT_ID} を消せない"
    out='{"kind":"discarded","error":""}'
    echo "下書き ${DRAFT_ID} を消した" ;;
  *) fail "OP は draft / publish / discard (got: ${OP:-})" ;;
esac

output result "$out"
