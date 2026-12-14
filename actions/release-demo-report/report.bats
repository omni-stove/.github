#!/usr/bin/env bats
# report.sh の単体テスト。curl は呼び出しを記録するスタブに差し替える。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/report.sh"
  CALLS="$BATS_TEST_TMPDIR/calls"
  PAYLOAD="$BATS_TEST_TMPDIR/payload"
  : > "$CALLS"
  cat > "$BATS_TEST_TMPDIR/curl" <<STUB
#!/usr/bin/env bash
url=
while [ \$# -gt 0 ]; do
  case "\$1" in
    -H) echo "header \$2" >> "$CALLS"; shift 2 ;;
    -X|--data-binary|--retry) shift 2 ;;
    -*) shift ;;
    *) url="\$1"; shift ;;
  esac
done
echo "curl \$url" >> "$CALLS"
cat > "$PAYLOAD"
exit "\${CURL_STATUS:-0}"
STUB
  chmod +x "$BATS_TEST_TMPDIR/curl"
  export CURL_CMD="$BATS_TEST_TMPDIR/curl"
  export GH_REPO=omni-stove/app RUN_ID=42 RUN_URL=https://github.com/omni-stove/app/actions/runs/42
  export WEBHOOK_URL=https://agent.example/webhooks/release-demos AGENT_WEBHOOK_SECRET=k TRIGGER=release
  unset MODE DRAFT_ID SCRIPT_RESULT SCRIPT_ERROR RENDER RENDER_RESULT RENDER_ERROR STORE_RESULT STORE_ERROR USAGE CURL_STATUS
  BASE_RESULT='{"kind":"","product":"app","version":"v1.1","range":{"base":"b","head":"h"},"script":{"headline":"h","scenes":[]},"prs":[{"repo":"o/app","number":3,"title":"t","url":"u"}],"error":""}'
  USAGE_JSON='{"provider": "claude", "model": "m", "input_tokens": 1, "output_tokens": 2, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0, "cost_usd": 0.1, "duration_ms": 3}'
}

signature() { printf '%s' "$(cat "$PAYLOAD")" | openssl dgst -sha256 -hmac k -hex | sed 's/^.*= *//'; }

# The payload must match schemas/release-demo-webhook.schema.json, with its $refs inlined.
valid() {
  local schemas="${BATS_TEST_DIRNAME}/../../schemas" schema="$BATS_TEST_TMPDIR/schema.json"
  jq --slurpfile script "$schemas/release-demo-script.schema.json" --slurpfile usage "$schemas/agent-usage.schema.json" '
    .properties.script.anyOf[0] = ($script[0] | del(."$schema", ."$id"))
    | .properties.usage.anyOf[0] = ($usage[0] | del(."$schema", ."$id"))' "$schemas/release-demo-webhook.schema.json" > "$schema"
  bash "${BATS_TEST_DIRNAME}/../agent-run/validate-json-schema.sh" "$schema" < "$PAYLOAD"
}

@test "draft: 台本の結果に撮影の結果を重ね、署名付きで送る" {
  MODE=draft DRAFT_ID=00000000000000000000000000000000 SCRIPT_RESULT="$BASE_RESULT" RENDER=true USAGE="$USAGE_JSON" \
    RENDER_RESULT='{"kind":"drafted","draft_id":"abc","urls":{"video":"v","poster":"p","gif":"g","manifest":"m"},"fallbacks":[{"scene":0,"error":"e"}],"error":""}' \
    run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'curl https://agent.example/webhooks/release-demos' "$CALLS"
  grep -qF "header X-Release-Demo-Signature: sha256=$(signature)" "$CALLS"
  [ "$(jq -c '[.kind, .mode, .trigger, .version, .draft_id, .previous_draft_id, .urls.video, .prs[0].number, .fallbacks[0].scene, .usage.provider]' "$PAYLOAD")" = \
    '["drafted","draft","release","v1.1","abc","00000000000000000000000000000000","v",3,0,"claude"]' ]
  valid
}

@test "draft: 変更が無ければ no_changes、台本の job が落ちていれば failed で送る" {
  MODE=draft SCRIPT_RESULT='{"kind":"no_changes","product":"app","version":"v1.1","range":{"base":"b","head":"h"},"script":null,"prs":[],"error":""}' RENDER=false \
    run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.kind, .script, .prs, .draft_id, .error, .usage]' "$PAYLOAD")" = '["no_changes",null,[],"","",null]' ]
  valid
  MODE=draft SCRIPT_ERROR='trigger: workflow には release-workflow が要る' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(jq -c '[.kind, .error, .version]' "$PAYLOAD")" = '["failed","trigger: workflow には release-workflow が要る",""]' ]
  valid
}

@test "draft: 撮影の job が落ちたら、台本までの結果を付けて failed" {
  MODE=draft SCRIPT_RESULT="$BASE_RESULT" RENDER=true RENDER_ERROR='動画を作れなかった: x' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(jq -c '[.kind, .error, .version, .script.headline, .prs]' "$PAYLOAD")" = '["failed","動画を作れなかった: x","v1.1","h",[]]' ]
  valid
}

@test "publish / discard: 置き場の job の結果を、渡された下書きの id で送る" {
  MODE=publish DRAFT_ID=d1 USAGE="$USAGE_JSON" \
    STORE_RESULT="$(jq -c '. + {kind: "published", urls: {video: "pv", poster: "pp", gif: "pg", manifest: "pm"}, fallbacks: []}' <<<"$BASE_RESULT")" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.kind, .mode, .draft_id, .previous_draft_id, .urls.video, .usage]' "$PAYLOAD")" = '["published","publish","d1","","pv",null]' ]
  valid
  MODE=discard DRAFT_ID=d1 STORE_RESULT='{"kind":"discarded","error":""}' run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.kind, .draft_id, .script, .urls.video]' "$PAYLOAD")" = '["discarded","d1",null,""]' ]
  valid
  MODE=discard DRAFT_ID=d1 STORE_ERROR='下書き d1 を消せない' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(jq -c '[.kind, .error]' "$PAYLOAD")" = '["failed","下書き d1 を消せない"]' ]
}

@test "webhook に送れなければ落ちる" {
  MODE=discard STORE_RESULT='{"kind":"discarded","error":""}' CURL_STATUS=22 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"agent の webhook に結果を送れなかった"* ]]
}
