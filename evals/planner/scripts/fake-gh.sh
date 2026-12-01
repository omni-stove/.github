#!/usr/bin/env bash
# actions/planner-context の collect.sh が呼ぶ gh の代わりに、fixture のファイルを返す。
# planner-eval.yml が GH_CMD に渡す。collect.sh が呼ぶ 3 つの形だけを受け、ほかは失敗させる
# (知らない呼び出しを黙って通すと、collect.sh が変わったときに eval が実データと別の入力で回るため)。
#
#   gh issue view <n> --json ...                          -> issue.json
#   gh api --paginate repos/{owner}/{repo}/issues?... --jq <expr>
#                                                          -> open-issues.json を REST の形にして <expr> を通す
#   gh issue list --state open --limit 200 --json ...     -> open-issues.json
#
# 入力 (環境変数):
#   FIXTURE_DIR - fixture のディレクトリ (issue.json と、あれば open-issues.json)
set -euo pipefail

: "${FIXTURE_DIR:?FIXTURE_DIR is required}"
open_issues() {
  if [ -f "$FIXTURE_DIR/open-issues.json" ]; then cat "$FIXTURE_DIR/open-issues.json"; else echo '[]'; fi
}

case "${1:-} ${2:-}" in
  "issue view")
    cat "$FIXTURE_DIR/issue.json"
    ;;
  "issue list")
    open_issues | jq '[.[] | {number, title, labels: [.labels[] | {name: .}]}]'
    ;;
  api\ *)
    expr=
    while [ $# -gt 0 ]; do
      case "$1" in
        --jq) expr="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    [ -n "$expr" ] || { echo "fake-gh: gh api without --jq is not supported" >&2; exit 1; }
    open_issues | jq '[.[] | {number, title, pull_request: null,
      issue_dependencies_summary: {total_blocked_by: (if .blocked then 1 else 0 end)}}]' | jq -r "$expr"
    ;;
  *)
    echo "fake-gh: unsupported call: gh $*" >&2
    exit 1
    ;;
esac
