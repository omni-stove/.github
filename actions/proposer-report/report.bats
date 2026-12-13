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
  export AGENT_OUTCOME=success WEBHOOK_URL=https://agent.example/webhooks/proposals AGENT_WEBHOOK_SECRET=k
  unset USAGE MAX_PROPOSALS CURL_STATUS
  export STRUCTURED='{"proposals": [{"title": "ログを構造化する", "body": "何を・なぜ", "files": ["src/log.ts"]}, {"title": "型を締める", "body": "b", "files": []}]}'
}

signature() { printf '%s' "$(cat "$PAYLOAD")" | openssl dgst -sha256 -hmac k -hex | sed 's/^.*= *//'; }

@test "署名付きで schema の形の本文を送る" {
  USAGE='{"provider": "claude", "model": "m", "input_tokens": 1, "output_tokens": 2, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0, "cost_usd": 0.1, "duration_ms": 3}' \
    run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'curl https://agent.example/webhooks/proposals' "$CALLS"
  grep -qF "header X-Proposer-Signature: sha256=$(signature)" "$CALLS"
  [ "$(jq -c '[.repo, .run_id, .run_url, .status, (.proposals | length), .proposals[0].title, .error, .usage.provider]' "$PAYLOAD")" = \
    '["omni-stove/app","42","https://github.com/omni-stove/app/actions/runs/42","succeeded",2,"ログを構造化する","","claude"]' ]
}

@test "提案が 0 件でも succeeded で送り、usage が無ければ null にする" {
  STRUCTURED='{"proposals": []}' USAGE='not json' run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.status, .proposals, .usage]' "$PAYLOAD")" = '["succeeded",[],null]' ]
}

@test "エージェントが失敗したら failed を送って落ちる" {
  AGENT_OUTCOME=failure run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(jq -c '[.status, .proposals]' "$PAYLOAD")" = '["failed",[]]' ]
  [[ "$(jq -r .error "$PAYLOAD")" == *"outcome: failure"* ]]
}

@test "上限を超える提案や schema に合わない出力は failed にする" {
  MAX_PROPOSALS=1 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$(jq -r .error "$PAYLOAD")" == *"schema に合わない"* ]]
  STRUCTURED='{"proposals": [{"title": "t"}]}' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(jq -r .status "$PAYLOAD")" = failed ]
}

@test "webhook に送れなければ落ちる" {
  CURL_STATUS=22 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"agent の webhook に結果を送れなかった"* ]]
}
