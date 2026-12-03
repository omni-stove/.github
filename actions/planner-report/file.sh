#!/usr/bin/env bash
# 未決の点の無い planner の結果を起票し、作った Issue を JSON で標準出力に出す。report.sh から呼ばれる。
#   {"parent": {"number", "url"}, "issues": [{"key", "number", "url"}]}
#
# - issues が bug / implementation の 1 件だけなら子を作らず、親 Issue にそのラベルを付ける
# - それ以外は issues を親の sub-issue として作る。blocked_by の無いものはラベル付きで作り (labeled で Issue Worker が
#   着手する)、あるものはラベル無しで作って blocked by を張る (unblock.yml が後でラベルを付ける)。bug には Bug の
#   issue type を付ける。manual はラベル付きで、他のすべての子に blocked by を張る
# - manual 以外の子が 2 件以上なら、実装しなかった要求を集める「残り作業」Issue もラベル無しの sub-issue として作る。manual 以外の
#   すべての子に blocked by を張り、manual はこれも待つ。出力の issues には
#   key「残り作業」で入れる
# - existing_issue のある項目は作らず、その Issue を sub-issue にする
# - 作る子 Issue には親 Issue の assignee をそのまま付ける
# - 子 Issue の本文はやることと確認方法だけにする。実装の仕方は Worker に任せる
# - 親 Issue のタイトルを計画の title に替え (1 件だけのときも親として同じ title を使う)、本文の末尾に目的と完了条件だけを書き、起動ラベルを外す。決めたことは子 Issue の task が持ち、分割は sub-issue が示す
#
# 入力 (環境変数):
#   ISSUE_NUMBER   - 親 Issue (planning ラベルが付いた Issue)
#   RESULT         - schemas/planner-result.schema.json の形の計画 (検証済み、questions は空)
#   TRIGGER_LABEL  - 外す起動ラベル
#   GH_TOKEN       - agent App のトークン (github.token で付けたラベルでは Issue Worker が起動しないため)
#   GH_CMD         - テスト用の差し替え
set -euo pipefail

GH_CMD="${GH_CMD:-gh}"
MARKER='<!-- planner-plan -->'
: "${ISSUE_NUMBER:?ISSUE_NUMBER is required}"
: "${RESULT:?RESULT is required}"
parent="$ISSUE_NUMBER"

fail() {
  echo "file: $1" >&2
  exit 1
}

jq -e '.questions == []' >/dev/null <<<"$RESULT" || fail "未決の点が残っているので起票しない"
existing="$("$GH_CMD" api "repos/{owner}/{repo}/issues/${parent}/sub_issues" --jq 'length')"
[ "$existing" = 0 ] || fail "#${parent} には既に sub-issue があるので起票し直さない。計画し直すなら sub-issue を閉じて外してから planning を付け直す"

worker_label="$("$GH_CMD" issue view "$parent" --json labels --jq '[.labels[].name | select(IN("bug", "implementation", "prototype", "security"))] | first // ""')"
[ -z "$worker_label" ] || fail "#${parent} には既に ${worker_label} が付いているので起票し直さない"

issue_id() { "$GH_CMD" api "repos/{owner}/{repo}/issues/$1" --jq .id; }

plan_section="$(jq -r --arg marker "$MARKER" '
  $marker, "## 目的\n", .goal, "\n**完了条件**: \(.done_when)"
' <<<"$RESULT")"

single="$(jq -r 'if (.issues | length) == 1 and .issues[0].label != "manual" and .issues[0].existing_issue == null then .issues[0].label else "" end' <<<"$RESULT")"
filed='[]'
if [ -n "$single" ]; then
  plan_section+=$'\n\n'"$(jq -r '.issues[0] | "## やること\n\n\(.task)\n\n## 確認方法\n\n\(.check)"' <<<"$RESULT")"
else
  # 1 周目で全部作ってから 2 周目で blocked by を張るので、blocked_by が後ろの key を指していてもよい。
  numbers='{}'
  assignees="$("$GH_CMD" issue view "$parent" --json assignees --jq '[.assignees[].login] | join(",")')"
  create_args=()
  [ -z "$assignees" ] || create_args=(--assignee "$assignees")
  while IFS= read -r item; do
    key="$(jq -r .key <<<"$item")"
    label="$(jq -r .label <<<"$item")"
    existing_issue="$(jq -r '.existing_issue // ""' <<<"$item")"
    if [ -n "$existing_issue" ]; then
      number="$existing_issue"
      url="$("$GH_CMD" issue view "$number" --json url --jq .url)"
    else
      title="$(jq -r .title <<<"$item")"
      body="$(jq -r --arg parent "$parent" '"親: #\($parent)\n\n## やること\n\n\(.task)\n\n## 確認方法\n\n\(.check)"' <<<"$item")"
      if [ "$label" = manual ]; then
        "$GH_CMD" label create manual --description "Done by hand on the user's machine, not by the issue worker" >/dev/null 2>&1 || true
      fi
      if [ "$label" = manual ] || jq -e '.blocked_by == []' >/dev/null <<<"$item"; then
        url="$("$GH_CMD" issue create --title "$title" --body "$body" --label "$label" "${create_args[@]}")"
      else
        url="$("$GH_CMD" issue create --title "$title" --body "$body" "${create_args[@]}")"
      fi
      number="${url##*/}"
    fi
    # Issue は既にあるので、つなぎ損ねても作り直さずに警告で済ませる。
    child_id="$(issue_id "$number")" &&
      "$GH_CMD" api --method POST "repos/{owner}/{repo}/issues/${parent}/sub_issues" -F "sub_issue_id=${child_id}" >/dev/null ||
      echo "::warning::${url} を #${parent} の sub-issue にできなかった" >&2
    numbers="$(jq -c --arg k "$key" --argjson n "$number" '. + {($k): $n}' <<<"$numbers")"
    filed="$(jq -c --arg k "$key" --argjson n "$number" --arg u "$url" '. + [{key: $k, number: $n, url: $u}]' <<<"$filed")"
  done < <(jq -c '.issues[]' <<<"$RESULT")

  leftover=null
  if [ "$(jq '[.issues[] | select(.label != "manual")] | length' <<<"$RESULT")" -gt 1 ]; then
    leftover_body="$(printf '親: #%s\n\n## やること\n\n同じ親の Issue で実装しなかった要求を、この Issue のコメントに集める。待っている Issue がすべて閉じたら、コメントの各項目を今のコードで確かめ、やるもの・解消済みのもの・もう不要なものに分け、やるものをまとめて実装する。やらない項目は理由を書く。やるものが無ければ、変更せずに閉じる。' "$parent")"
    # 他の子は既に着手されているので、作り損ねても起票を失敗にしない。実装しなかった要求は PR の本文に書かれる。
    # タイトルは create-issue-pr.sh と resolve-issue.sh が残り作業 Issue を見分けるのに使うので変えない。
    if url="$("$GH_CMD" issue create --title "残り作業" --body "$leftover_body" ${create_args[@]+"${create_args[@]}"})"; then
      leftover="${url##*/}"
      # 計画の key は英小文字・数字・ハイフンだけなので重ならない。
      filed="$(jq -c --argjson n "$leftover" --arg u "$url" '. + [{key: "残り作業", number: $n, url: $u}]' <<<"$filed")"
      child_id="$(issue_id "$leftover")" &&
        "$GH_CMD" api --method POST "repos/{owner}/{repo}/issues/${parent}/sub_issues" -F "sub_issue_id=${child_id}" >/dev/null ||
        echo "::warning::${url} を #${parent} の sub-issue にできなかった" >&2
    else
      echo "::warning::#${parent} の残り作業 Issue を作れなかった" >&2
    fi
  fi

  while IFS=$'\t' read -r number waits type; do
    for w in $waits; do
      id="$(issue_id "$w")" &&
        "$GH_CMD" api --method POST "repos/{owner}/{repo}/issues/${number}/dependencies/blocked_by" -F "issue_id=${id}" >/dev/null ||
        echo "::warning::#${number} を #${w} の blocked by にできなかった" >&2
    done
    if [ "$type" = bug ]; then
      "$GH_CMD" api --method PATCH "repos/{owner}/{repo}/issues/${number}" -f type=Bug >/dev/null ||
        echo "::warning::#${number} に Bug の issue type を付けられなかった。unblock では implementation が付く" >&2
    fi
  done < <(jq -r --argjson n "$numbers" --argjson leftover "$leftover" '
    [.issues[] | select(.label != "manual") | $n[.key]] as $children
    | (if $leftover == null then empty else "\($leftover)\t\($children | map(tostring) | join(" "))\t-" end),
      (.issues[] | select(.existing_issue == null)
    | (if .label == "manual" then $children + [$leftover // empty] else [.blocked_by[] | $n[.]] end) as $waits
    | select(($waits | length) > 0)
    | "\($n[.key])\t\($waits | map(tostring) | join(" "))\t\(if .label == "bug" then "bug" else "-" end)")' <<<"$RESULT")
fi

body="$("$GH_CMD" issue view "$parent" --json body --jq .body)"
body="${body%%"$MARKER"*}"
body="${body%"${body##*[![:space:]]}"}"
"$GH_CMD" issue edit "$parent" --title "$(jq -r .title <<<"$RESULT")" --body "${body:+${body}$'\n\n'}${plan_section}" >/dev/null
"$GH_CMD" issue edit "$parent" --remove-label "${TRIGGER_LABEL:-planning}" >/dev/null || true
# 起動ラベルを外してから付ける。両方付いた状態の labeled で Issue Worker と planner が同時に走らないように。
[ -z "$single" ] || "$GH_CMD" issue edit "$parent" --add-label "$single" >/dev/null

parent_url="$("$GH_CMD" issue view "$parent" --json url --jq .url)"
jq -cn --argjson number "$parent" --arg url "$parent_url" --argjson issues "$filed" \
  '{parent: {number: $number, url: $url}, issues: $issues}'
