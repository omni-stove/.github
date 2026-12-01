#!/usr/bin/env bash
# fixture ごとの採点結果 (score.sh の出力を 1 件 1 ファイルで置いたディレクトリ) を Markdown の表にして標準出力に出す。
# planner-eval.yml の report の job がジョブサマリーに書く。
#
#   bash summary.sh <results-dir> [<planner-model>] [<judge-model>]
#
# 合計の行の再現率・適合率は fixture ごとの値の平均ではなく、件数を足し合わせてから割る (件数の少ない fixture に引きずられないため)。
set -euo pipefail

dir="${1:?results dir is required}"
planner_model="${2:-}"
judge_model="${3:-}"

shopt -s nullglob
files=("$dir"/*.json)
if [ "${#files[@]}" -eq 0 ]; then
  echo "採点結果が無い。"
  exit 0
fi

echo "## Planner eval"
echo
[ -z "$planner_model" ] || echo "- planner: \`${planner_model}\`"
[ -z "$judge_model" ] || echo "- judge: \`${judge_model}\`"
echo
jq -rs '
  def pct: if . == null then "-" else "\(. * 1000 | round / 10)%" end;
  def rate($r; $n; $d): if $d == 0 then "-" else "\($r | pct) (\($n)/\($d))" end;
  def ratio($n; $d): if $d == 0 then null else $n / $d end;
  def cost: if . == null then "-" else "$\(. * 10000 | round / 10000)" end;
  def tokens($u): if $u == null or $u.input_tokens == null then "-"
    else "\(($u.input_tokens // 0) + ($u.cache_read_input_tokens // 0) + ($u.cache_creation_input_tokens // 0)) / \($u.output_tokens // 0)" end;
  def deps: if . == null then "-" else "\(.violations)\(if (.unchecked | length) > 0 then " (未検査 \(.unchecked | length))" else "" end)" end;
  def sum(f): map(f // 0) | add // 0;
  sort_by(.fixture) as $rows
  | ($rows | map(select(.status == "ok"))) as $ok
  | "| fixture | 状態 | Issue 数 | 未決の点 再現率 | 質問 適合率 | 聞くべきでない質問 | manual 再現率 | 回答の反映 | 依存関係の違反 | tokens (in/out) | planner コスト | judge コスト |",
    "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |",
    ($rows[] |
      "| \(.fixture) | \(.status) | \(.issues // "-") "
      + "| \(rate(.open_points.recall; .open_points.found; .open_points.total)) "
      + "| \(rate(.questions.precision; .questions.matched; .questions.total)) "
      + "| \(.questions.should_not_ask) "
      + "| \(rate(.manual_steps.recall; .manual_steps.covered; .manual_steps.total)) "
      + "| \(rate(.answers.rate; .answers.reflected; .answers.total)) "
      + "| \(.dependencies | deps) | \(tokens(.plan_usage)) | \(.plan_usage.cost_usd | cost) | \(.judge_usage.cost_usd | cost) |"),
    ("| **合計 (ok \($ok | length)/\($rows | length))** | | "
      + "| \(ratio($ok | sum(.open_points.found); $ok | sum(.open_points.total)) | pct) "
      + "| \(ratio($ok | sum(.questions.matched); $ok | sum(.questions.total)) | pct) "
      + "| \($ok | sum(.questions.should_not_ask)) "
      + "| \(ratio($ok | sum(.manual_steps.covered); $ok | sum(.manual_steps.total)) | pct) "
      + "| \(ratio($ok | sum(.answers.reflected); $ok | sum(.answers.total)) | pct) "
      + "| \($ok | sum(.dependencies.violations)) | "
      + "| \(if ($rows | map(.plan_usage.cost_usd) | any(. != null)) then ($rows | sum(.plan_usage.cost_usd) | cost) else "-" end) "
      + "| \(if ($rows | map(.judge_usage.cost_usd) | any(. != null)) then ($rows | sum(.judge_usage.cost_usd) | cost) else "-" end) |")
' "${files[@]}"
echo
echo "再現率・適合率の括弧内は件数。分母が 0 なら -。状態が ok でない fixture は合計に入れない (コストは入れる)。詳細は artifact の planner-eval-results。"
