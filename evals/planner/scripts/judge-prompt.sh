#!/usr/bin/env bash
# LLM judge に渡すプロンプト (judge.md、Issue、注釈、計画) を標準出力に出す。planner-eval.yml の judge の step が使う。
#
#   bash judge-prompt.sh <fixture-dir> <plan.json>
#
# 依存関係の制約は check-deps.sh が決定的に見るので、judge には渡さない。
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixture="${1:?fixture dir is required}"
plan="${2:?plan.json is required}"

cat "$SELF_DIR/../judge.md"
printf '\n## Issue\n\n'
jq -r '"# \(.title)\n\n\(.body)\n", (.comments[] | "### \(.author.login)\n\n\(.body)\n")' "$fixture/issue.json"
printf '\n## Annotations\n\n```json\n'
jq 'del(.dependencies)' "$fixture/annotations.json"
printf '```\n\n## Plan\n\n```json\n'
jq . "$plan"
printf '```\n'
