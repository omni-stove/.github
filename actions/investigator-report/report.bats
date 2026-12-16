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
  export INVESTIGATION_ID=inv-1 COMMIT=0123abc
  export AGENT_OUTCOME=success WEBHOOK_URL=https://agent.example/webhooks/investigations AGENT_WEBHOOK_SECRET=k
  unset USAGE CURL_STATUS
  export STRUCTURED='{"answer": "頼んだ人だけ", "sources": [{"path": "src/a.ts", "start_line": 3, "end_line": 9}], "findings": [{"requirement": "国内での処理", "verdict": "configurable", "reason": "r", "sources": []}]}'
}

signature() { printf '%s' "$(cat "$PAYLOAD")" | openssl dgst -sha256 -hmac k -hex | sed 's/^.*= *//'; }

@test "署名付きで schema の形の本文を送る" {
  USAGE='{"provider": "claude", "model": "m", "input_tokens": 1, "output_tokens": 2, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0, "cost_usd": 0.1, "duration_ms": 3}' \
    run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'curl https://agent.example/webhooks/investigations' "$CALLS"
  grep -qF "header X-Investigator-Signature: sha256=$(signature)" "$CALLS"
  [ "$(jq -c '[.investigation_id, .repo, .commit, .run_id, .status, .result.sources[0].end_line, .result.findings[0].verdict, .error, .usage.provider]' "$PAYLOAD")" = \
    '["inv-1","omni-stove/app","0123abc","42","answered",9,"configurable","","claude"]' ]
  [ "$(jq -c 'keys' "$PAYLOAD")" = "$(jq -c '.required | sort' "$BATS_TEST_DIRNAME/../../schemas/investigator-webhook.schema.json")" ]
}

@test "usage が JSON でなければ null にする" {
  USAGE='not json' run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c .usage "$PAYLOAD")" = null ]
}

@test "エージェントが失敗したら、出力が無くても failed を送って落ちる" {
  AGENT_OUTCOME=failure STRUCTURED='' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(jq -c '[.investigation_id, .status, .result]' "$PAYLOAD")" = '["inv-1","failed",null]' ]
  [[ "$(jq -r .error "$PAYLOAD")" == *"outcome: failure"* ]]
}

@test "schema に合わない出力は failed にする" {
  STRUCTURED='{"answer": "a", "sources": [{"path": "a", "start_line": 0, "end_line": 1}], "findings": []}' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(jq -c '[.status, .result]' "$PAYLOAD")" = '["failed",null]' ]
  [[ "$(jq -r .error "$PAYLOAD")" == *"schema に合わない"* ]]
}

@test "webhook に送れなければ落ちる" {
  CURL_STATUS=22 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"agent の webhook に結果を送れなかった"* ]]
}
