#!/usr/bin/env bats
# evals/planner/scripts の単体テストと、全 fixture が planner-context にそのまま通るかの検査。LLM は呼ばない。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPTS="${BATS_TEST_DIRNAME}"
  EVAL="${BATS_TEST_DIRNAME}/.."
  ROOT="${BATS_TEST_DIRNAME}/../../.."
  VALIDATE="$ROOT/actions/agent-run/validate-json-schema.sh"
  TMP="$BATS_TEST_TMPDIR"
}

plan_with() {
  jq -n --argjson issues "$1" --argjson questions "${2:-[]}" '{
    title: "t", goal: "g", done_when: "d", issues: $issues, questions: $questions, decisions: [], constraints: [],
    investigation: {read_files: [], changed_files: [], notes: ""}}' > "$TMP/plan.json"
}

issue() {
  jq -nc --arg key "$1" --arg label "$2" --argjson files "$3" --argjson blocked "$4" \
    '{key: $key, label: $label, title: $key, task: "t", check: "c", files: $files, blocked_by: $blocked, existing_issue: null}'
}

@test "every fixture has the files the eval reads and annotations that match annotations.schema.json" {
  for dir in "$EVAL"/fixtures/*/; do
    for file in fixture.json issue.json open-issues.json references.json annotations.json; do
      [ -f "$dir/$file" ] || { echo "missing $dir$file"; false; }
    done
    bash "$VALIDATE" "$EVAL/annotations.schema.json" < "$dir/annotations.json"
    jq -e '(.repo.local != null) != (.repo.repository != null)' "$dir/fixture.json" >/dev/null
    if jq -e '.repo.local' "$dir/fixture.json" >/dev/null; then
      [ -d "$EVAL/repos/$(jq -r .repo.local "$dir/fixture.json")" ]
    fi
    jq -r '.[].file' "$dir/references.json" | while read -r f; do [ -f "$dir/references/$f" ]; done
  done
}

@test "the suite has 8 or more fixtures, 2 or more of them replans" {
  [ "$(find "$EVAL/fixtures" -name annotations.json | wc -l)" -ge 8 ]
  [ "$(jq -s '[.[] | select(.answers != [])] | length' "$EVAL"/fixtures/*/annotations.json)" -ge 2 ]
}

@test "planner-context collects every fixture through the fake gh and curl" {
  for dir in "$EVAL"/fixtures/*/; do
    name="$(basename "$dir")"
    work="$TMP/work-$name"
    mkdir -p "$work"
    git -C "$work" init -q
    api=
    [ "$(jq length "$dir/references.json")" -eq 0 ] || api=https://fixture.invalid/api
    GITHUB_WORKSPACE="$work" GITHUB_OUTPUT="$TMP/out-$name" ISSUE_NUMBER="$(jq .number "$dir/issue.json")" \
      FIXTURE_DIR="$dir" GH_CMD="$SCRIPTS/fake-gh.sh" CURL_CMD="$SCRIPTS/fake-curl.sh" \
      AGENT_API_URL="$api" AGENT_API_TOKEN=fixture GH_REPO=omni-stove/.github \
      bash "$ROOT/actions/planner-context/collect.sh"
    grep -qF "$(jq -r .title "$dir/issue.json")" "$work/.planner/issue.md"
    [ "$(wc -l < "$work/.planner/open-issues.tsv")" -eq "$(jq length "$dir/open-issues.json")" ]
    [ "$(find "$work/.planner/references" -type f ! -name index.md | wc -l)" -eq "$(jq length "$dir/references.json")" ]
    if [ "$(jq '.answers | length' "$dir/annotations.json")" -gt 0 ]; then
      bash "$VALIDATE" "$ROOT/schemas/planner-result.schema.json" < "$work/.planner/previous.json"
    fi
  done
}

@test "fake-gh marks blocked open issues for the api call and refuses calls collect.sh does not make" {
  mkdir -p "$TMP/fx"
  echo '[{"number": 3, "title": "a", "labels": ["bug"], "blocked": true}, {"number": 4, "title": "b", "labels": [], "blocked": false}]' > "$TMP/fx/open-issues.json"
  FIXTURE_DIR="$TMP/fx" run bash "$SCRIPTS/fake-gh.sh" api --paginate 'repos/{owner}/{repo}/issues?state=open' \
    --jq '.[] | select((.issue_dependencies_summary.total_blocked_by // 0) > 0) | .number'
  [ "$status" -eq 0 ]
  [ "$output" = 3 ]
  FIXTURE_DIR="$TMP/fx" run bash "$SCRIPTS/fake-gh.sh" issue list --state open --json number,title,labels
  [ "$(jq -c '.[0].labels' <<<"$output")" = '[{"name":"bug"}]' ]
  FIXTURE_DIR="$TMP/fx" run bash "$SCRIPTS/fake-gh.sh" issue comment 3 --body x
  [ "$status" -ne 0 ]
}

@test "check-deps finds cycles, unknown blockers and order violations, and skips constraints no issue touches" {
  plan_with "[$(issue a implementation '["src/migrations/003.sql"]' '[]'),
    $(issue b implementation '["src/notify/send.ts"]' '["zz"]'),
    $(issue c implementation '["src/jobs/run.ts"]' '["d"]'),
    $(issue d implementation '["src/other.ts"]' '["c"]')]"
  echo '{"dependencies": [
    {"id": "m", "description": "d", "before": ["src/migrations/**"], "after": ["src/notify/*.ts", "src/jobs/**"]},
    {"id": "none", "description": "d", "before": ["docs/**"], "after": ["src/**"]}]}' > "$TMP/ann.json"
  run bash "$SCRIPTS/check-deps.sh" "$TMP/plan.json" "$TMP/ann.json"
  [ "$status" -eq 0 ]
  [ "$(jq -c .cycles <<<"$output")" = '["c","d"]' ]
  [ "$(jq -c .unknown_blockers <<<"$output")" = '[{"key":"b","blocker":"zz"}]' ]
  [ "$(jq -c '[.constraint_violations[] | [.issue, .missing]]' <<<"$output")" = '[["b",["a"]],["c",["a"]]]' ]
  [ "$(jq -c .unchecked <<<"$output")" = '["none"]' ]
  [ "$(jq .violations <<<"$output")" -eq 5 ]
}

@test "check-deps accepts a transitive dependency and both sides in one issue" {
  plan_with "[$(issue a implementation '["src/migrations/003.sql", "src/notify/a.ts"]' '[]'),
    $(issue b implementation '["src/x.ts"]' '["a"]'),
    $(issue c implementation '["src/notify/b.ts"]' '["b"]')]"
  echo '{"dependencies": [{"id": "m", "description": "d", "before": ["src/migrations/**"], "after": ["src/notify/**"]}]}' > "$TMP/ann.json"
  run bash "$SCRIPTS/check-deps.sh" "$TMP/plan.json" "$TMP/ann.json"
  [ "$(jq .violations <<<"$output")" -eq 0 ]
}

@test "score counts recall and precision from the judge, ignores ids not in the annotations, and nulls empty denominators" {
  mkdir -p "$TMP/fx" "$TMP/out"
  echo '{"open_points": [{"id": "p1", "point": "x"}, {"id": "p2", "point": "y"}], "not_to_ask": [{"id": "n1", "point": "z"}],
    "manual_steps": [], "dependencies": [], "answers": [{"id": "a1", "expectation": "e"}]}' > "$TMP/fx/annotations.json"
  plan_with "[$(issue a implementation '["x"]' '[]')]" \
    '[{"id": "q1", "question": "?", "options": [], "recommended": ""}, {"id": "q2", "question": "?", "options": [], "recommended": ""}]'
  cp "$TMP/plan.json" "$TMP/out/plan.json"
  echo success > "$TMP/out/plan-outcome"
  echo success > "$TMP/out/judge-outcome"
  echo '{"open_points": [{"id": "p1", "found": true, "question_ids": ["q1"], "reason": ""}, {"id": "ghost", "found": true, "question_ids": [], "reason": ""}],
    "questions": [{"id": "q1", "matches": "p1", "not_to_ask": null, "reason": ""}, {"id": "q2", "matches": null, "not_to_ask": "n1", "reason": ""}],
    "manual_steps": [], "answers": [{"id": "a1", "reflected": true, "reason": ""}]}' > "$TMP/out/judge.json"
  echo '{"provider": "claude", "model": "m", "input_tokens": 1, "output_tokens": 2, "cache_read_input_tokens": 3, "cache_creation_input_tokens": 4, "cost_usd": 0.5, "duration_ms": 6}' > "$TMP/out/plan-usage.json"
  run bash "$SCRIPTS/score.sh" "$TMP/fx" "$TMP/out"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.status, .open_points.recall, .questions.precision, .questions.should_not_ask, .manual_steps.recall, .answers.rate, .dependencies.violations, .plan_usage.cost_usd, .judge_usage]' <<<"$output")" = '["ok",0.5,0.5,1,null,1,0,0.5,null]' ]
}

@test "score marks a failed plan and a failed judge without rates" {
  mkdir -p "$TMP/fx" "$TMP/out"
  echo '{"open_points": [{"id": "p1", "point": "x"}], "not_to_ask": [], "manual_steps": [], "dependencies": [], "answers": []}' > "$TMP/fx/annotations.json"
  echo failure > "$TMP/out/plan-outcome"
  run bash "$SCRIPTS/score.sh" "$TMP/fx" "$TMP/out"
  [ "$(jq -c '[.status, .open_points.recall, .dependencies]' <<<"$output")" = '["plan_failed",null,null]' ]
  plan_with "[$(issue a implementation '["x"]' '[]')]"
  cp "$TMP/plan.json" "$TMP/out/plan.json"
  echo success > "$TMP/out/plan-outcome"
  echo failure > "$TMP/out/judge-outcome"
  run bash "$SCRIPTS/score.sh" "$TMP/fx" "$TMP/out"
  [ "$(jq -c '[.status, .open_points.recall, .dependencies.violations]' <<<"$output")" = '["judge_failed",null,0]' ]
}

@test "summary prints a row per fixture and totals that pool the counts" {
  mkdir -p "$TMP/scores"
  echo '{"fixture": "b", "status": "ok", "issues": 2, "open_points": {"total": 3, "found": 1, "recall": 0.333}, "questions": {"total": 1, "matched": 1, "should_not_ask": 0, "precision": 1},
    "manual_steps": {"total": 0, "covered": 0, "recall": null}, "answers": {"total": 0, "reflected": 0, "rate": null},
    "dependencies": {"violations": 1, "unchecked": ["x"]}, "plan_usage": {"input_tokens": 10, "output_tokens": 5, "cache_read_input_tokens": 90, "cache_creation_input_tokens": 0, "cost_usd": 0.25}, "judge_usage": {"cost_usd": 0.01}}' > "$TMP/scores/b.json"
  echo '{"fixture": "a", "status": "ok", "issues": 1, "open_points": {"total": 1, "found": 1, "recall": 1}, "questions": {"total": 3, "matched": 1, "should_not_ask": 2, "precision": 0.333},
    "manual_steps": {"total": 1, "covered": 1, "recall": 1}, "answers": {"total": 2, "reflected": 1, "rate": 0.5},
    "dependencies": {"violations": 0, "unchecked": []}, "plan_usage": null, "judge_usage": null}' > "$TMP/scores/a.json"
  run bash "$SCRIPTS/summary.sh" "$TMP/scores" "claude / high" claude-sonnet-5-5
  [ "$status" -eq 0 ]
  [[ "$output" == *"| a | ok | 1 | 100% (1/1) | 33.3% (1/3) | 2 | 100% (1/1) | 50% (1/2) | 0 | - | - | - |"* ]]
  [[ "$output" == *"| b | ok | 2 | 33.3% (1/3) | 100% (1/1) | 0 | - | - | 1 (未検査 1) | 100 / 5 | \$0.25 | \$0.01 |"* ]]
  [[ "$output" == *"| **合計 (ok 2/2)** | | | 50% | 50% | 2 | 100% | 50% | 1 | | \$0.25 | \$0.01 |"* ]]
}

@test "judge-prompt carries the issue, the annotations without dependencies, and the plan" {
  plan_with "[$(issue a implementation '["x"]' '[]')]"
  run bash "$SCRIPTS/judge-prompt.sh" "$EVAL/fixtures/toy-notify-email-replan" "$TMP/plan.json"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Grade a plan"* ]]
  [[ "$output" == *"q-mail-provider: resend"* ]]
  [[ "$output" == *'"provider-resend"'* ]]
  [[ "$output" != *'"migration-first"'* ]]
  [[ "$output" == *'"done_when": "d"'* ]]
}

@test "import replays the last planner run: comments, commit, open issues and observed plan as of that run" {
  cat > "$TMP/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "issue view") cat <<'JSON'
{"number": 5, "title": "T", "body": "B", "url": "https://github.com/o/r/issues/5", "comments": [
 {"author": {"login": "u"}, "body": "first", "createdAt": "2026-11-01T00:00:00Z"},
 {"author": {"login": "github-actions"}, "body": "## 計画\n\n```json\n{\"title\": \"old\"}\n```\n\n<!-- planner-result -->", "createdAt": "2026-11-02T00:00:00Z"},
 {"author": {"login": "u"}, "body": "answer", "createdAt": "2026-11-03T00:00:00Z"},
 {"author": {"login": "github-actions"}, "body": "## 計画\n\n```json\n{\"title\": \"new\"}\n```\n\n<!-- planner-result -->", "createdAt": "2026-11-04T00:00:00Z"},
 {"author": {"login": "u"}, "body": "later", "createdAt": "2026-11-05T00:00:00Z"}]}
JSON
  ;;
  "api repos/o/r/commits?until=2026-11-04T00:00:00Z&per_page=1") echo abc123 ;;
  "api --paginate") echo 8 ;;
  "issue list") echo '[{"number": 5, "title": "self", "labels": [], "createdAt": "2026-10-01T00:00:00Z", "closedAt": null},
    {"number": 7, "title": "open", "labels": [{"name": "bug"}], "createdAt": "2026-10-01T00:00:00Z", "closedAt": null},
    {"number": 8, "title": "closed later", "labels": [], "createdAt": "2026-10-01T00:00:00Z", "closedAt": "2026-11-10T00:00:00Z"},
    {"number": 9, "title": "closed before", "labels": [], "createdAt": "2026-10-01T00:00:00Z", "closedAt": "2026-10-10T00:00:00Z"},
    {"number": 10, "title": "child", "labels": [], "createdAt": "2026-11-04T00:00:01Z", "closedAt": null}]' ;;
  *) echo "unexpected: $*" >&2; exit 1 ;;
esac
STUB
  chmod +x "$TMP/gh"
  cp -R "$EVAL/scripts" "$TMP/scripts"
  mkdir -p "$TMP/fixtures"
  GH_CMD="$TMP/gh" run bash "$TMP/scripts/import.sh" o/r 5 sample
  [ "$status" -eq 0 ]
  dir="$TMP/fixtures/sample"
  [ "$(jq -c '[.comments[].createdAt[8:10]]' "$dir/issue.json")" = '["01","02","03"]' ]
  [ "$(jq -r .title "$dir/observed-plan.json")" = new ]
  [ "$(jq -c '.repo' "$dir/fixture.json")" = '{"repository":"o/r","ref":"abc123"}' ]
  [ "$(jq -c '[.[] | [.number, .blocked]]' "$dir/open-issues.json")" = '[[7,false],[8,true]]' ]
  [ "$(jq -c . "$dir/references.json")" = '[]' ]
  bash "$VALIDATE" "$EVAL/annotations.schema.json" < "$dir/annotations.json"
  GH_CMD="$TMP/gh" run bash "$TMP/scripts/import.sh" o/r 5 sample
  [ "$status" -ne 0 ]
}
