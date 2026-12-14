#!/usr/bin/env bats
# store.sh の単体テスト。aws は呼び出しを記録するスタブに差し替える。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/store.sh"
  CALLS="$BATS_TEST_TMPDIR/calls"
  : > "$CALLS"
  cat > "$BATS_TEST_TMPDIR/aws" <<STUB
#!/usr/bin/env bash
echo "aws \$*" >> "$CALLS"
case "\$*" in
  *"manifest.json - "*) cat "$BATS_TEST_TMPDIR/manifest" 2>/dev/null || exit 1 ;;
esac
exit "\${AWS_STATUS:-0}"
STUB
  chmod +x "$BATS_TEST_TMPDIR/aws"
  export AWS_CMD="$BATS_TEST_TMPDIR/aws" AWS_ACCESS_KEY_ID=k AWS_SECRET_ACCESS_KEY=s
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out" RUNNER_TEMP="$BATS_TEST_TMPDIR"
  : > "$GITHUB_OUTPUT"
  export CONFIG='{"product":"app","storage":{"kind":"r2","bucket":"demos","endpoint":"https://acc.r2.example","region":"auto","public_url":"https://demos.example.com"}}'
  export OUT_DIR="$BATS_TEST_TMPDIR/render"
  mkdir -p "$OUT_DIR"
  for f in demo.mp4 poster.jpg demo.gif; do echo x > "$OUT_DIR/$f"; done
  echo '[{"scene":1,"error":"timeout"}]' > "$OUT_DIR/fallbacks.json"
  export RESULT='{"kind":"","product":"app","version":"v1.1","range":{"base":"b","head":"h"},"script":{"headline":"h","scenes":[]},"prs":[{"repo":"o/app","number":3,"title":"t","url":"u"}],"error":""}'
  export DRAFT_ID=0123456789abcdef0123456789abcdef
  unset AWS_STATUS
}

out() {
  awk -v name="$1" '
    index($0, name "<<") == 1 { delim = substr($0, length(name) + 3); inside = 1; next }
    inside && $0 == delim { exit }
    inside { print }' "$GITHUB_OUTPUT"
}

@test "draft: 推測できない drafts/<id>/ に 4 つを上げ、manifest と下書きの URL を返す" {
  OP=draft run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  result="$(out result)"
  id="$(jq -r .draft_id <<<"$result")"
  [[ "$id" =~ ^[0-9a-f]{32}$ ]]
  [ "$(jq -c '[.kind, .version, .urls.video, .urls.manifest, .fallbacks[0].scene, .prs[0].number]' <<<"$result")" = \
    "[\"drafted\",\"v1.1\",\"https://demos.example.com/drafts/${id}/demo.mp4\",\"https://demos.example.com/drafts/${id}/manifest.json\",1,3]" ]
  for f in demo.mp4 poster.jpg demo.gif manifest.json; do
    grep -qF "aws s3 cp ${OUT_DIR}/${f} s3://demos/drafts/${id}/${f}" "$CALLS"
  done
  grep -qF -- "--content-type video/mp4 --cache-control no-store --endpoint-url https://acc.r2.example" "$CALLS"
  [ "$(jq -c '[.product, .version, .draft_id, .script.headline]' "$OUT_DIR/manifest.json")" = "[\"app\",\"v1.1\",\"${id}\",\"h\"]" ]
}

@test "publish: 下書きの manifest の <product>/<version>/ にコピーし、公開の URL を返す" {
  jq '. + {draft_id: "x", fallbacks: []}' <<<"$RESULT" > "$BATS_TEST_TMPDIR/manifest"
  OP=publish run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  for f in demo.mp4 poster.jpg demo.gif manifest.json; do
    grep -qF "aws s3 cp s3://demos/drafts/${DRAFT_ID}/${f} s3://demos/app/v1.1/${f}" "$CALLS"
  done
  [ "$(out result | jq -c '[.kind, .urls.video, .urls.gif, .script.headline]')" = \
    '["published","https://demos.example.com/app/v1.1/demo.mp4","https://demos.example.com/app/v1.1/demo.gif","h"]' ]
}

@test "publish: 下書きが無いか、manifest の version がパスに使えなければ落ちる" {
  OP=publish run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"下書き ${DRAFT_ID} が無い"* ]]
  jq '.version = "../x"' <<<"$RESULT" > "$BATS_TEST_TMPDIR/manifest"
  OP=publish run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"パスに使えない"* ]]
}

@test "discard: drafts/<id>/ を消す" {
  OP=discard run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF "aws s3 rm s3://demos/drafts/${DRAFT_ID}/ --recursive" "$CALLS"
  [ "$(out result)" = '{"kind":"discarded","error":""}' ]
}

@test "draft_id の形が違う、認証情報が無いときは何もせず落ちる" {
  OP=discard DRAFT_ID='../app' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"32 桁の 16 進"* ]]
  OP=draft AWS_SECRET_ACCESS_KEY= run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"RELEASE_DEMO_S3_ACCESS_KEY_ID"* ]]
  [ ! -s "$CALLS" ]
}
