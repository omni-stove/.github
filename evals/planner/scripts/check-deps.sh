#!/usr/bin/env bash
# 計画 (schemas/planner-result.schema.json) の依存関係を LLM を通さずに検査し、結果を 1 行の JSON で標準出力に出す。
#
#   bash check-deps.sh <plan.json> <annotations.json>
#
#   {"cycles": [循環に入っている key], "unknown_blockers": [{"key", "blocker"}],
#    "constraint_violations": [{"id", "description", "issue", "missing"}], "unchecked": [制約の id],
#    "violations": 上の 3 つの件数の合計}
#
# 注釈の dependencies[] は {id, description, before: [glob], after: [glob]}。after の glob に当たるファイルを変える
# Issue は、before の glob に当たるファイルを変える別の Issue すべてに (blocked_by をたどって) 依存していなければならない。
# 同じ Issue が両方を変えるのは違反にしない。どちらかに当たる Issue が無い制約は、順序を見られないので unchecked に入れる。
# glob は ** が / を含む任意の列、* が / を含まない任意の列。
set -euo pipefail

plan="${1:?plan.json is required}"
annotations="${2:?annotations.json is required}"

jq -c --slurpfile ann "$annotations" '
  def glob_re: "^" + (gsub("(?<c>[.+?^$()\\[\\]{}|\\\\])"; "\\\(.c)") | gsub("\\*\\*"; "\u0000") | gsub("\\*"; "[^/]*") | gsub("\u0000"; ".*")) + "$";
  def touches($globs): . as $files | any($globs[] | glob_re as $re | $files[] | test($re));
  def closure($g; $start):
    {seen: [], todo: ($g[$start] // [])}
    | until(.todo == []; .todo[0] as $x | .todo |= .[1:]
        | if (.seen | index([$x])) then . else .seen += [$x] | .todo += ($g[$x] // []) end)
    | .seen;

  (.issues // []) as $issues
  | ([$issues[].key]) as $keys
  | ($issues | map({key: .key, value: .blocked_by}) | from_entries) as $g
  | ([$keys[] | select(. as $k | closure($g; $k) | index([$k]))] | unique) as $cycles
  | ([$issues[] | .key as $k | .blocked_by[] | select(IN($keys[]) | not) | {key: $k, blocker: .}]) as $unknown
  | (($ann[0].dependencies // []) | map(. as $c
      | ([$issues[] | select(.files | touches($c.before)) | .key]) as $before
      | ([$issues[] | select(.files | touches($c.after)) | .key]) as $after
      | if ($before == [] or $after == []) then {unchecked: $c.id}
        else {violations: [$after[] as $a | ($before - [$a] - closure($g; $a)) | select(. != [])
          | {id: $c.id, description: $c.description, issue: $a, missing: .}]}
        end)) as $checks
  | ([$checks[] | .violations // empty | .[]]) as $violations
  | {cycles: $cycles, unknown_blockers: $unknown, constraint_violations: $violations,
     unchecked: [$checks[] | .unchecked // empty],
     violations: (($cycles | length) + ($unknown | length) + ($violations | length))}
' "$plan"
