#!/usr/bin/env bats
# report.sh の単体テスト。gh と curl は呼び出しを記録するスタブに差し替える。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/report.sh"
  CALLS="$BATS_TEST_TMPDIR/calls"
  BODY="$BATS_TEST_TMPDIR/body"
  PAYLOAD="$BATS_TEST_TMPDIR/payload"
  : > "$CALLS"
  cat > "$BATS_TEST_TMPDIR/gh" <<STUB
#!/usr/bin/env bash
echo "gh \$1 \$2 \$3" >> "$CALLS"
while [ \$# -gt 0 ]; do [ "\$1" = --body ] && printf '%s' "\$2" > "$BODY"; shift; done
STUB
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
STUB
  chmod +x "$BATS_TEST_TMPDIR/gh" "$BATS_TEST_TMPDIR/curl"
  export GH_CMD="$BATS_TEST_TMPDIR/gh" CURL_CMD="$BATS_TEST_TMPDIR/curl"
  export GH_REPO=omni-stove/app ISSUE_NUMBER=7 RUN_ID=42 RUN_URL=https://github.com/omni-stove/app/actions/runs/42
  export AGENT_OUTCOME=success TRUNCATED='[]'
  unset WEBHOOK_URL AGENT_WEBHOOK_SECRET USAGE WEBHOOK_USAGE
  STRUCTURED="$(cat <<'JSON'
{"title": "通知を足す", "goal": "通知設定を作る", "done_when": "設定画面で通知を切り替えられる",
 "issues": [
  {"key": "base", "label": "implementation", "title": "型を足す", "task": "t", "check": "c", "files": ["src/types.ts"], "blocked_by": [], "existing_issue": null},
  {"key": "ui", "label": "implementation", "title": "画面を作る", "task": "t", "check": "c", "files": ["src/ui.tsx"], "blocked_by": ["base"], "existing_issue": 3},
  {"key": "manual", "label": "manual", "title": "確かめる", "task": "t", "check": "c", "files": [], "blocked_by": ["base", "ui"], "existing_issue": null}
 ],
 "questions": [{"id": "q-screen", "question": "既存の画面は？", "options": [{"id": "a", "label": "置き換える", "description": "d"}, {"id": "b", "label": "残す", "description": "d"}], "recommended": "a"}],
 "decisions": [{"decision": "設定は DB に持つ", "reason": "既存に倣う", "question_id": null}],
 "investigation": {"read_files": ["src/ui.tsx"], "changed_files": [{"path": "src/ui.tsx", "reason": "画面"}], "notes": "n"}}
JSON
)"
  export STRUCTURED
}

@test "結果を表にして JSON と目印付きで Issue にコメントする" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'gh issue comment 7' "$CALLS"
  grep -qF '| ui | implementation (#3) | 画面を作る | `src/ui.tsx` | base |' "$BODY"
  grep -qF '  - `a` 置き換える (推奨): d' "$BODY"
  grep -qF -- '- 設定は DB に持つ (既存に倣う)' "$BODY"
  [ "$(tail -n 1 "$BODY")" = '<!-- planner-result -->' ]
  [ "$(awk '/^```json$/ { i = 1; next } i && /^```$/ { exit } i' "$BODY" | jq -r .title)" = 通知を足す ]
  ! grep -qF curl "$CALLS"
}

@test "webhook に署名付きで schema の形の本文を送る" {
  WEBHOOK_URL=https://agent.example/webhooks/planner AGENT_WEBHOOK_SECRET=k \
    TRUNCATED='[{"id": "spec", "title": "仕様", "action": "skipped", "bytes": 22}]' run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'curl https://agent.example/webhooks/planner' "$CALLS"
  expected="$(printf '%s' "$(cat "$PAYLOAD")" | openssl dgst -sha256 -hmac k -hex | sed 's/^.*= *//')"
  grep -qF "header X-Planner-Signature: sha256=${expected}" "$CALLS"
  [ "$(jq -c '[.repo, .issue, .run_id, .status, .result.title, .truncated_references[0].id, .error]' "$PAYLOAD")" = '["omni-stove/app",7,"42","succeeded","通知を足す","spec",""]' ]
  grep -qF '仕様 (22 バイト): 渡していない' "$BODY"
}

@test "webhook-usage が false なら usage が渡っても本文に入れない" {
  USAGE='{"provider":"claude","model":"m","input_tokens":1,"output_tokens":2,"cache_read_input_tokens":3,"cache_creation_input_tokens":4,"cost_usd":0.5,"duration_ms":6}' \
    WEBHOOK_URL=https://agent.example/w AGENT_WEBHOOK_SECRET=k run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq 'has("usage")' "$PAYLOAD")" = false ]
}

@test "webhook-usage が true なら usage を本文に入れて署名する" {
  USAGE='{"provider":"claude","model":"m","input_tokens":1,"output_tokens":2,"cache_read_input_tokens":3,"cache_creation_input_tokens":4,"cost_usd":0.5,"duration_ms":6}' \
    WEBHOOK_USAGE=true WEBHOOK_URL=https://agent.example/w AGENT_WEBHOOK_SECRET=k run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.usage.input_tokens, .usage.cost_usd]' "$PAYLOAD")" = '[1,0.5]' ]
  expected="$(printf '%s' "$(cat "$PAYLOAD")" | openssl dgst -sha256 -hmac k -hex | sed 's/^.*= *//')"
  grep -qF "header X-Planner-Signature: sha256=${expected}" "$CALLS"
}

@test "webhook-usage が true でも usage が取れなければ null を入れる" {
  USAGE= WEBHOOK_USAGE=true AGENT_OUTCOME=failure STRUCTURED= WEBHOOK_URL=https://agent.example/w AGENT_WEBHOOK_SECRET=k run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  [ "$(jq -c '[.status, .usage]' "$PAYLOAD")" = '["failed",null]' ]
}

@test "エージェントが失敗したら failed を送って落ちる" {
  AGENT_OUTCOME=failure STRUCTURED= WEBHOOK_URL=https://agent.example/w AGENT_WEBHOOK_SECRET=k run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  [ "$(jq -c '[.status, .result]' "$PAYLOAD")" = '["failed",null]' ]
  grep -qF 'planner が失敗した' "$BODY"
}

@test "schema に合わない出力は failed にする" {
  STRUCTURED='{"title": "x"}' WEBHOOK_URL=https://agent.example/w AGENT_WEBHOOK_SECRET=k run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$(jq -r .error "$PAYLOAD")" == *'$.goal is required'* ]]
}

@test "blocked_by と recommended の参照が合わなければ failed にする" {
  STRUCTURED="$(jq -c '.issues[1].blocked_by = ["nope"] | .questions[0].recommended = "z"' <<<"$STRUCTURED")" run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  grep -qF 'ui の blocked_by nope が issues に無い' "$BODY"
  grep -qF 'q-screen の recommended z が options に無い' "$BODY"
}

@test "未決の点が残っていれば起票せず、webhook の filed は null" {
  FILE_GH_TOKEN=app WEBHOOK_URL=https://agent.example/w AGENT_WEBHOOK_SECRET=k run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c .filed "$PAYLOAD")" = null ]
  ! grep -qF '起票' "$BODY"
}

@test "未決の点が無ければ agent App のトークンで起票し、コメントは一文と JSON だけにし、作った Issue は webhook で返す" {
  cat > "$BATS_TEST_TMPDIR/file-gh" <<STUB
#!/usr/bin/env bash
echo "file-gh GH_TOKEN=\$GH_TOKEN \$1 \$2" >> "$CALLS"
case "\$1 \$2" in
  "issue create") echo "https://github.com/o/r/issues/30" ;;
  "issue view") case "\$*" in *labels*) echo "" ;; *body*) echo "依頼" ;; *) echo "https://github.com/o/r/issues/7" ;; esac ;;
  api\ repos/*sub_issues) echo 0 ;;
  api\ repos/*) echo 1 ;;
esac
STUB
  chmod +x "$BATS_TEST_TMPDIR/file-gh"
  STRUCTURED="$(jq -c '.questions = [] | .issues = [.issues[0]]' <<<"$STRUCTURED")" FILE_GH_TOKEN=app \
    WEBHOOK_URL=https://agent.example/w AGENT_WEBHOOK_SECRET=k \
    GH_CMD="$BATS_TEST_TMPDIR/gh" run env GH_CMD_FILE="$BATS_TEST_TMPDIR/file-gh" bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'file-gh GH_TOKEN=app issue edit' "$CALLS"
  [ "$(jq -c '.filed.parent' "$PAYLOAD")" = '{"number":7,"url":"https://github.com/o/r/issues/7"}' ]
  grep -qxF '未決の点が無いので起票した。' "$BODY"
  ! grep -qE '^## |^\| ' "$BODY"
  [ "$(tail -n 1 "$BODY")" = '<!-- planner-result -->' ]
}

@test "agent App のトークンが無ければ起票せずにそう書く" {
  STRUCTURED="$(jq -c '.questions = []' <<<"$STRUCTURED")" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'agent App のトークンが無いので起票していない' "$BODY"
}
