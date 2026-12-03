#!/usr/bin/env bash
# Issue 起点のジョブ (issue-worker.yml) で、エージェントが編集した内容を PR にする。
# エージェントにはコード編集と PR 文面 (構造化出力) だけを担当させ、branch・ラベル・draft の
# 確定と commit / push / PR 作成という決定論手順はこのスクリプトが握る。
#
# PR 文面 (コミットメッセージ・title・本文の各節) はエージェントの構造化出力から取る。
# message / title が空なら既定文言で埋める。PR body は pr-body-template.sh で組み立てる。
# 変更が無ければ (エージェントが何も編集しなかった) PR を作らず、理由を Issue にコメントして終了コード 0。
#
# 入力 (環境変数):
#   STRUCTURED     - エージェントの structured_output (JSON 文字列)。.message/.title と
#                    テンプレ節 (.purpose/.approach/.verification/.review_points) を使う。
#                    .unimplemented が空でなければ、ISSUE の親の open な sub-issue「残り作業」にコメントする。
#                    それが無いか、ISSUE 自身か、コメントできなければ PR の本文に足す。
#                    .nothing_to_do は CLOSE_WHEN_DONE のときだけ使う
#   BRANCH         - 作成する PR の head ブランチ名
#   BASE           - PR の base ブランチ名
#   ISSUE          - 対象 Issue 番号 (任意)。「目的」節の先頭に Closes で参照し、マージで閉じる
#   CLOSE_WHEN_DONE - "true" なら、変更が無く .nothing_to_do が true のとき、理由をコメントして ISSUE を completed で
#                    閉じる (任意)。.message が空か .unimplemented があれば閉じない
#   LABELS         - PR に付けるラベル (スペース区切り、任意)
#   DRAFT          - "true" なら draft PR にする (任意)
#   START_SHA      - エージェント実行前の HEAD (任意)。エージェントが commit してしまった変更も拾う
#   AGENT_OUTCOME  - エージェントのステップの outcome (既定: success)。success 以外なら、変更があれば
#                    draft PR にし、無ければ Issue に失敗を書いて非ゼロで終える
#   GH_TOKEN       - gh 認証用
#   PUSH_TOKEN     - git の fetch / push に使うトークン (空なら既存の認証を使う。create-pr.sh に渡る)
#   GH_CMD / CREATE_PR_CMD - テストで差し替える (既定: gh / 隣の create-pr.sh)
# 出力 (GITHUB_OUTPUT があれば): pr_url / pr_number (PR を作らなかったときは空)
set -euo pipefail

: "${BRANCH:?BRANCH is required}"
: "${BASE:?BASE is required}"

GH_CMD="${GH_CMD:-gh}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CREATE_PR_CMD="${CREATE_PR_CMD:-${SCRIPT_DIR}/create-pr.sh}"

field() {
  printf '%s' "${STRUCTURED:-}" | jq -er --arg k "$1" '.[$k] // ""' 2>/dev/null || echo ""
}
message="$(field message)"
title="$(field title)"
purpose="$(field purpose)"
approach="$(field approach)"
verification="$(field verification)"
review_points="$(field review_points)"
unimplemented="$(field unimplemented)"
nothing_to_do="$(field nothing_to_do)"

# GitHub はコミットメッセージや PR 本文の close 系キーワードでも Issue を閉じる。対象 Issue 以外を
# 閉じないよう、エージェントの文面からはキーワードを外して "#<番号>" だけ残す。
strip_closing_keywords() {
  printf '%s' "$1" | perl -pe 's/\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\b:?\s*(?=(?:[\w.-]+\/[\w.-]+)?#\d)//gi'
}
message="$(strip_closing_keywords "${message}")"
title="$(strip_closing_keywords "${title}")"
purpose="$(strip_closing_keywords "${purpose}")"
approach="$(strip_closing_keywords "${approach}")"
verification="$(strip_closing_keywords "${verification}")"
review_points="$(strip_closing_keywords "${review_points}")"
unimplemented="$(strip_closing_keywords "${unimplemented}")"

# エージェントが途中で落ちたり、ツールを拒否され続けて理由も返さずに終えたりした run を、
# PR も Issue のコメントも無い成功扱いにしないため、変更なしの判定前に覚えておく。
reason="${message}"
reason_given=true
[ -n "${message}${title}" ] || reason_given=false
agent_outcome="${AGENT_OUTCOME:-success}"
[ -n "${message}" ] || message="${title:-Apply changes from issue}"
[ -n "${title}" ] || title="${message}"

output() {
  [ -n "${GITHUB_OUTPUT:-}" ] || return 0
  printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
}

has_changes=false
[ -z "$(git status --porcelain)" ] || has_changes=true
if [ -n "${START_SHA:-}" ] && [ "$(git rev-parse HEAD)" != "${START_SHA}" ]; then
  has_changes=true
fi

# PR が無いと Issue 側は無言になるので、理由を Issue にコメントして残す。閉じないときは、コメントの失敗を成否に影響させない。
if [ "$has_changes" = false ]; then
  echo "no changes to commit; skipping PR" >&2
  failed=false
  close=false
  if [ "$agent_outcome" != "success" ]; then
    failed=true
    comment="エージェントが途中で失敗した (${agent_outcome}) ため、PR は作成していない。"
  elif [ "$reason_given" = false ]; then
    failed=true
    comment="エージェントはコードを変更せず、理由も返さずに終了したため、PR は作成していない。ツールの拒否などで作業できなかった可能性がある。"
  elif [ "${CLOSE_WHEN_DONE:-}" = true ] && [ -n "${ISSUE:-}" ] && [ "$nothing_to_do" = true ] \
    && [ -n "$reason" ] && [ -z "$unimplemented" ]; then
    close=true
    # 下の「変更せずに終了した」の書き出しは agent が判断カードにするので、閉じる Issue では使わない。
    comment="やることが残っていないため、変更せずに閉じる。"$'\n\n'"> ${message//$'\n'/$'\n'> }"
  else
    comment="エージェントはコードを変更せずに終了したため、PR は作成していない。"$'\n\n'"> ${message//$'\n'/$'\n'> }"
  fi
  if [ -n "${ISSUE:-}" ]; then
    if [ -n "${GITHUB_RUN_ID:-}" ]; then
      comment="${comment}"$'\n\n'"実行ログ: ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
    fi
    if "${GH_CMD}" issue comment "${ISSUE}" --body "${comment}" >/dev/null; then
      if [ "$close" = true ] && ! "${GH_CMD}" issue close "${ISSUE}" --reason completed >/dev/null; then
        failed=true
        comment="#${ISSUE} を閉じられなかった。"
      fi
    else
      echo "issue comment (no PR) failed (non-fatal)" >&2
      # 理由の無いまま閉じると、何を不要と判断したかを追えない。
      if [ "$close" = true ]; then
        failed=true
        comment="#${ISSUE} に理由をコメントできなかったため、閉じていない。"
      fi
    fi
  fi
  output pr_url ""
  output pr_number ""
  if [ "$failed" = true ]; then
    echo "::error::${comment}"
    exit 1
  fi
  exit 0
fi

unimplemented_section="## 実装しなかったこと"$'\n\n'"${unimplemented}"

# ISSUE の親の open な sub-issue「残り作業」(planner-report/file.sh が作る) に、実装しなかった要求をコメントする。
# コメントできなければ非ゼロを返す。本文を書き換えないのは、並行する Worker の追記を上書きしうるため。
comment_leftover() {
  local parent target
  [ -n "${ISSUE:-}" ] || return 1
  parent="$("${GH_CMD}" api "repos/{owner}/{repo}/issues/${ISSUE}/parent" --jq .number)" || return 1
  target="$("${GH_CMD}" api --paginate "repos/{owner}/{repo}/issues/${parent}/sub_issues" \
    --jq '.[] | select(.state == "open" and .title == "残り作業") | .number')" || return 1
  target="${target%%$'\n'*}"
  [ -n "$target" ] && [ "$target" != "$ISSUE" ] || return 1
  "${GH_CMD}" issue comment "$target" --body "#${ISSUE} の要求のうち、${pr_url} で実装しなかったもの。

${unimplemented}" >/dev/null
}

# 実装しなかった要求を PR の本文に足す。再実行では既にある PR に積むので、本文は作成時ではなくここで足す。
append_to_pr() {
  local current
  current="$("${GH_CMD}" pr view "${pr_url}" --json body --jq .body)" || return 1
  [[ "$current" != *"${unimplemented_section}"* ]] || return 0
  "${GH_CMD}" pr edit "${pr_url}" --body "${current}"$'\n\n'"${unimplemented_section}" >/dev/null
}

# 途中で落ちたエージェントの編集は未完成かもしれないので、レビュー待ちにせず draft で出す。
[ "$agent_outcome" = "success" ] || DRAFT=true

issue_ref=""
[ -z "${ISSUE:-}" ] || issue_ref="- Closes #${ISSUE}"$'\n\n'
body="$(jq -n --arg purpose "${issue_ref}${purpose}" --arg approach "${approach}" \
  --arg verification "${verification}" --arg review_points "${review_points}" '$ARGS.named' \
  | "${SCRIPT_DIR}/pr-body-template.sh")"

extra_args=()
for label in ${LABELS:-}; do
  extra_args+=(--label "${label}")
done
[ "${DRAFT:-}" = "true" ] && extra_args+=(--draft)

pr_url="$("${CREATE_PR_CMD}" "${BRANCH}" "${BASE}" "${message}" "${title}" "${body}" \
  ${extra_args[@]+"${extra_args[@]}"} | tee /dev/stderr | tail -n 1)"
output pr_url "${pr_url}"
output pr_number "$(printf '%s' "${pr_url}" | grep -oE '/pull/[0-9]+' | grep -oE '[0-9]+' | head -1 || true)"

# PR は対象 Issue を必ず閉じるので、実装しなかった要求をここで残さないと追う先が無くなる。
if [ -n "${unimplemented}" ] && ! comment_leftover; then
  append_to_pr || "${GH_CMD}" pr comment "${pr_url}" --body "${unimplemented_section}" >/dev/null || {
    echo "::error::実装しなかったことをどこにも残せなかった: ${unimplemented//$'\n'/%0A}"
    exit 1
  }
fi
