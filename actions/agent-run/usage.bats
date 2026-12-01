#!/usr/bin/env bats
# usage.sh の単体テスト。provider ごとの実行ログの形から usage を集計できるかを見る。

setup() {
  DIR="$(mktemp -d)"
  export GITHUB_OUTPUT="$DIR/github-output" GITHUB_STEP_SUMMARY="$DIR/summary"
  unset CLAUDE_EXECUTION_FILE CODEX_HOME
}

teardown() {
  rm -rf "$DIR"
}

usage() {
  sed -n 's/^usage=//p' "$GITHUB_OUTPUT"
}

@test "Claude の result メッセージからトークン数・コスト・実行時間を取る" {
  cat > "$DIR/execution.json" <<'JSON'
[{"type":"system"},{"type":"assistant","message":{"content":[]}},
 {"type":"result","total_cost_usd":0.42,"duration_ms":1234,"usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":300,"cache_creation_input_tokens":40}}]
JSON
  PROVIDER=claude MODEL=claude-opus-5-5 CLAUDE_EXECUTION_FILE="$DIR/execution.json" run bash "${BATS_TEST_DIRNAME}/usage.sh"
  [ "$status" -eq 0 ]
  [ "$(usage)" = '{"provider":"claude","model":"claude-opus-5-5","input_tokens":10,"output_tokens":20,"cache_read_input_tokens":300,"cache_creation_input_tokens":40,"cost_usd":0.42,"duration_ms":1234}' ]
  grep -qF '| claude | claude-opus-5-5 | 10 | 20 | 300 | 40 | 0.42 | 1234 |' "$GITHUB_STEP_SUMMARY"
}

@test "Codex の rollout の最後の token_count からキャッシュ分を除いた入力を取り、実行時間を timestamp から出す" {
  mkdir -p "$DIR/codex-home/sessions/2026"
  cat > "$DIR/codex-home/sessions/2026/rollout.jsonl" <<'JSONL'
{"timestamp":"2026-12-01T00:00:00.500Z","type":"session_meta","payload":{}}
{"timestamp":"2026-12-01T00:00:01.000Z","type":"event_msg","payload":{"type":"token_count","info":null}}
{"timestamp":"2026-12-01T00:00:02.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":5,"output_tokens":1}}}}
{"timestamp":"2026-12-01T00:00:30.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":50}}}}
{"timestamp":"2026-12-01T00:01:03.250Z","type":"event_msg","payload":{"type":"task_complete"}}
JSONL
  PROVIDER=codex MODEL=gpt-sol CODEX_HOME="$DIR/codex-home" run bash "${BATS_TEST_DIRNAME}/usage.sh"
  [ "$status" -eq 0 ]
  [ "$(usage)" = '{"provider":"codex","model":"gpt-sol","input_tokens":400,"output_tokens":50,"cache_read_input_tokens":600,"cache_creation_input_tokens":null,"cost_usd":null,"duration_ms":62750}' ]
}

@test "Codex の exec --json の形なら turn.completed の usage を足し合わせる" {
  mkdir -p "$DIR/codex-home/sessions"
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":5}}' \
    '{"type":"turn.completed","usage":{"input_tokens":200,"cached_input_tokens":60,"output_tokens":7}}' > "$DIR/codex-home/sessions/exec.jsonl"
  PROVIDER=codex MODEL=gpt-sol CODEX_HOME="$DIR/codex-home" run bash "${BATS_TEST_DIRNAME}/usage.sh"
  [ "$status" -eq 0 ]
  [ "$(usage | jq -c '[.input_tokens, .output_tokens, .cache_read_input_tokens, .duration_ms]')" = '[200,12,100,null]' ]
}

@test "実行ログが無ければ全項目 null で出して落ちない" {
  PROVIDER=claude MODEL=claude-opus-5-5 CLAUDE_EXECUTION_FILE="$DIR/missing.json" run bash "${BATS_TEST_DIRNAME}/usage.sh"
  [ "$status" -eq 0 ]
  [ "$(usage | jq -c '[.provider, .model, .input_tokens, .cost_usd]')" = '["claude","claude-opus-5-5",null,null]' ]
}

@test "壊れた行があっても読めた行までで集計する" {
  printf '%s\n' '{"type":"result","total_cost_usd":0.1,"usage":{"input_tokens":1,"output_tokens":2}}' 'not json' > "$DIR/execution.jsonl"
  PROVIDER=claude MODEL=m CLAUDE_EXECUTION_FILE="$DIR/execution.jsonl" run bash "${BATS_TEST_DIRNAME}/usage.sh"
  [ "$status" -eq 0 ]
  [ "$(usage | jq -c '[.input_tokens, .output_tokens, .cost_usd, .cache_read_input_tokens]')" = '[1,2,0.1,null]' ]
}

@test "出した usage は schemas/agent-usage.schema.json に合う" {
  printf '%s\n' '{"type":"result","total_cost_usd":0.1,"duration_ms":5,"usage":{"input_tokens":1,"output_tokens":2,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}' > "$DIR/execution.jsonl"
  PROVIDER=claude MODEL=m CLAUDE_EXECUTION_FILE="$DIR/execution.jsonl" run bash "${BATS_TEST_DIRNAME}/usage.sh"
  [ "$status" -eq 0 ]
  usage | bash "${BATS_TEST_DIRNAME}/validate-json-schema.sh" "${BATS_TEST_DIRNAME}/../../schemas/agent-usage.schema.json"
  PROVIDER=codex MODEL= run bash "${BATS_TEST_DIRNAME}/usage.sh"
  sed -n 's/^usage=//p' "$GITHUB_OUTPUT" | tail -n 1 | bash "${BATS_TEST_DIRNAME}/validate-json-schema.sh" "${BATS_TEST_DIRNAME}/../../schemas/agent-usage.schema.json"
}
