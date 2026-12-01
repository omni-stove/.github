#!/usr/bin/env bash
# fixture 1 件の採点結果を 1 行の JSON で標準出力に出す。planner-eval.yml の各 fixture の job の最後に呼ばれる。
#
#   bash score.sh <fixture-dir> <out-dir>
#
# <out-dir> に planner-eval.yml が置いたもの:
#   plan.json / plan-outcome / plan-usage.json    planner の構造化出力・step の outcome・usage
#   judge.json / judge-outcome / judge-usage.json judge の構造化出力・outcome・usage
# 無いファイルや空のファイルは、その段が走らなかったか失敗したものとして扱う。
#
# 再現率・適合率は judge の項目ごとの判定から数える。judge が返さなかった注釈の項目は外れとして数え、注釈に無い ID は捨てる。
# 分母が 0 のものは null にする (未決の点が無いケースの再現率、質問しなかった計画の適合率など)。
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixture="${1:?fixture dir is required}"
out="${2:?out dir is required}"

read_json() {
  if [ -s "$1" ] && jq -e . >/dev/null 2>&1 < "$1"; then cat "$1"; else echo null; fi
}
read_text() {
  if [ -s "$1" ]; then tr -d '\n' < "$1"; else echo skipped; fi
}

plan="$(read_json "$out/plan.json")"
judge="$(read_json "$out/judge.json")"
deps=null
if [ "$plan" != null ]; then
  deps="$(bash "$SELF_DIR/check-deps.sh" "$out/plan.json" "$fixture/annotations.json")"
fi

jq -cn \
  --arg fixture "$(basename "$fixture")" \
  --arg plan_outcome "$(read_text "$out/plan-outcome")" \
  --arg judge_outcome "$(read_text "$out/judge-outcome")" \
  --argjson plan "$plan" --argjson judge "$judge" --argjson deps "$deps" \
  --argjson plan_usage "$(read_json "$out/plan-usage.json")" \
  --argjson judge_usage "$(read_json "$out/judge-usage.json")" \
  --slurpfile ann "$fixture/annotations.json" '
  def ratio($n; $d): if $d == 0 then null else ($n / $d * 1000 | round / 1000) end;
  def ids($xs): [$xs[]?.id];
  $ann[0] as $a
  | (if $plan != null and $plan_outcome == "success" then "ok" else "plan_failed" end) as $status
  | (if $status == "ok" and ($judge == null or $judge_outcome != "success") then "judge_failed" else $status end) as $status
  | ($judge // {}) as $j
  | ids($a.open_points) as $open
  | ([$j.open_points[]? | select(.found and IN(.id; $open[])) | .id] | unique) as $found
  | ([$plan.questions[]?.id]) as $asked
  | ([$j.questions[]? | select(IN(.id; $asked[]))] | unique_by(.id)) as $graded
  | ([$graded[] | select(.matches != null and IN(.matches; $open[]))] | length) as $matched
  | ([$graded[] | select(.not_to_ask != null and IN(.not_to_ask; ids($a.not_to_ask)[]))] | length) as $should_not
  | ids($a.manual_steps) as $manual
  | ([$j.manual_steps[]? | select(.covered and IN(.id; $manual[])) | .id] | unique) as $covered
  | ids($a.answers) as $answers
  | ([$j.answers[]? | select(.reflected and IN(.id; $answers[])) | .id] | unique) as $reflected
  | {
      fixture: $fixture,
      status: $status,
      issues: (if $plan == null then null else ($plan.issues | length) end),
      open_points: {total: ($open | length), found: ($found | length),
        recall: (if $status == "ok" then ratio($found | length; $open | length) else null end)},
      questions: {total: ($asked | length), matched: $matched, should_not_ask: $should_not,
        precision: (if $status == "ok" then ratio($matched; $asked | length) else null end)},
      manual_steps: {total: ($manual | length), covered: ($covered | length),
        recall: (if $status == "ok" then ratio($covered | length; $manual | length) else null end)},
      answers: {total: ($answers | length), reflected: ($reflected | length),
        rate: (if $status == "ok" then ratio($reflected | length; $answers | length) else null end)},
      dependencies: $deps,
      plan_usage: $plan_usage,
      judge_usage: $judge_usage
    }'
