#!/usr/bin/env bats
# file.sh の単体テスト。gh は呼び出しを記録し、issue create には 20 番から順に URL を返すスタブに差し替える。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/file.sh"
  CALLS="$BATS_TEST_TMPDIR/calls"
  STATE="$BATS_TEST_TMPDIR/state"
  mkdir -p "$STATE"
  : > "$CALLS"
  echo 20 > "$STATE/next"
  echo 0 > "$STATE/sub_issues"
  echo '[]' > "$STATE/labels"
  echo '[]' > "$STATE/assignees"
  printf '通知を足したい' > "$STATE/body"
  cat > "$BATS_TEST_TMPDIR/gh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "gh \$*" >> "$CALLS"
jq_arg() { while [ \$# -gt 0 ]; do [ "\$1" = --jq ] && { printf '%s' "\$2"; return; }; shift; done; }
case "\$1 \$2" in
  "issue create")
    n="\$(cat "$STATE/next")"; echo \$((n + 1)) > "$STATE/next"
    echo "https://github.com/o/r/issues/\$n" ;;
  "issue view")
    jq -nr --arg body "\$(cat "$STATE/body")" --argjson labels "\$(cat "$STATE/labels")" --argjson assignees "\$(cat "$STATE/assignees")" --arg url "https://github.com/o/r/issues/\$3" \
      '{body: \$body, url: \$url, labels: [\$labels[] | {name: .}], assignees: [\$assignees[] | {login: .}]}' | jq -r "\$(jq_arg "\$@")" ;;
  "issue edit")
    while [ \$# -gt 0 ]; do [ "\$1" = --body ] && printf '%s' "\$2" > "$STATE/new-body"; shift; done ;;
  "api repos/{owner}/{repo}/issues/7/sub_issues") cat "$STATE/sub_issues" ;;
  api\ repos/*) echo "\${2##*/}00" ;;
esac
STUB
  chmod +x "$BATS_TEST_TMPDIR/gh"
  export GH_CMD="$BATS_TEST_TMPDIR/gh" ISSUE_NUMBER=7 TRIGGER_LABEL=planning
  BASE='{"title": "通知を足す", "goal": "通知設定を作る", "done_when": "切り替えられる", "questions": [],
    "decisions": [{"decision": "DB に持つ", "reason": "", "question_id": "q-db"}], "constraints": ["Node 24"],
    "investigation": {"read_files": [], "changed_files": [], "notes": ""}}'
}

item() { # key label blocked_by(JSON) existing_issue(JSON)
  jq -cn --arg k "$1" --arg l "$2" --argjson b "$3" --argjson e "${4:-null}" \
    '{key: $k, label: $l, title: "\($k) の題", task: "\($k) をする", check: "\($k) を見る", files: (if $l == "manual" then [] else ["src/\($k).ts"] end), blocked_by: $b, existing_issue: $e}'
}

@test "依存の無いものはラベル付きで、あるものはラベル無しで作り、blocked by と Bug の type を張る" {
  export RESULT="$(jq -c --argjson i "[$(item base implementation '[]'),$(item fix bug '["base","ui"]'),$(item ui implementation '[]' 3),$(item check manual '[]')]" '.issues = $i' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF 'gh issue create --title base の題 --body 親: #7

## やること

base をする

## 確認方法

base を見る --label implementation' "$CALLS"
  grep -qxF 'gh issue create --title fix の題 --body 親: #7' "$CALLS"
  grep -qxF 'fix を見る' "$CALLS"
  ! grep -qF 'src/' "$CALLS"
  ! grep -q 'issue create --title ui' "$CALLS"
  grep -qxF 'check を見る --label manual' "$CALLS"
  grep -qxF 'gh api --method POST repos/{owner}/{repo}/issues/7/sub_issues -F sub_issue_id=300' "$CALLS"
  grep -qxF 'gh api --method POST repos/{owner}/{repo}/issues/21/dependencies/blocked_by -F issue_id=2000' "$CALLS"
  grep -qxF 'gh api --method POST repos/{owner}/{repo}/issues/21/dependencies/blocked_by -F issue_id=300' "$CALLS"
  grep -qxF 'gh api --method PATCH repos/{owner}/{repo}/issues/21 -f type=Bug' "$CALLS"
  [ "$(grep -o 'issues/22/dependencies/blocked_by -F issue_id=.*' "$CALLS" | cut -d= -f2 | paste -sd' ' -)" = '2000 2100 300' ]
  [ "$(grep -o 'issues/23/dependencies/blocked_by -F issue_id=.*' "$CALLS" | cut -d= -f2)" = 2200 ]
  ! grep -q 'issues/20/dependencies' "$CALLS"
  grep -qxF 'gh issue create --title 残り作業 --body 親: #7' "$CALLS"
  ! grep -qE '理由が書かれている。 --label' "$CALLS" || false
  grep -qxF 'gh api --method POST repos/{owner}/{repo}/issues/7/sub_issues -F sub_issue_id=2200' "$CALLS"
  [ "$(jq -c '[.parent.number, (.issues | map([.key, .number]))]' <<<"$output")" = '[7,[["base",20],["fix",21],["ui",3],["残り作業",22],["check",23]]]' ]
  grep -qxF '通知設定を作る' "$STATE/new-body"
  ! grep -qE '決めたこと|前提にした制約|ui の題' "$STATE/new-body"
  grep -qxF 'gh issue edit 7 --remove-label planning' "$CALLS"
  grep -qF 'gh issue edit 7 --title 通知を足す --body ' "$CALLS"
}

@test "作る子 Issue には親の assignee を付け、既存の Issue には付けない" {
  echo '["alice","bob"]' > "$STATE/assignees"
  export RESULT="$(jq -c --argjson i "[$(item base implementation '[]'),$(item fix bug '["base"]'),$(item ui implementation '[]' 3)]" '.issues = $i' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF 'base を見る --label implementation --assignee alice,bob' "$CALLS"
  grep -qxF 'fix を見る --assignee alice,bob' "$CALLS"
  ! grep -qE 'issue edit 3 ' "$CALLS"
}

@test "親に assignee が無ければ子にも付けない" {
  export RESULT="$(jq -c --argjson i "[$(item base implementation '[]'),$(item fix bug '["base"]')]" '.issues = $i' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -qF -- '--assignee' "$CALLS"
}

@test "1 件だけなら子を作らず、親の本文に目的とやることを足して起動ラベルを外してからラベルを付ける" {
  export RESULT="$(jq -c --argjson i "[$(item only bug '[]')]" '.issues = $i' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -q 'issue create' "$CALLS"
  [ "$(head -n 1 "$STATE/new-body")" = '通知を足したい' ]
  grep -qxF '<!-- planner-plan -->' "$STATE/new-body"
  ! grep -qF 'DB に持つ' "$STATE/new-body"
  grep -qxF 'only をする' "$STATE/new-body"
  grep -qF 'gh issue edit 7 --title 通知を足す --body ' "$CALLS"
  ! grep -qF 'only の題' "$CALLS"
  [ "$(grep -n 'remove-label planning' "$CALLS" | cut -d: -f1)" -lt "$(grep -n 'add-label bug' "$CALLS" | cut -d: -f1)" ]
  [ "$(jq -c .issues <<<"$output")" = '[]' ]
}

@test "前回の計画の節は置き換える" {
  printf '通知を足したい\n\n<!-- planner-plan -->\n## 目的\n古い' > "$STATE/body"
  export RESULT="$(jq -c --argjson i "[$(item only implementation '[]')]" '.issues = $i' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -qF '古い' "$STATE/new-body"
  [ "$(grep -c 'planner-plan' "$STATE/new-body")" -eq 1 ]
}

@test "未決の点が残っている・既に sub-issue がある・Worker のラベルが付いているなら起票しない" {
  export RESULT="$(jq -c --argjson i "[$(item only bug '[]')]" '.issues = $i | .questions = [{"id": "q"}]' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  export RESULT="$(jq -c '.questions = []' <<<"$RESULT")"
  echo 2 > "$STATE/sub_issues"
  run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"既に sub-issue"* ]]
  echo 0 > "$STATE/sub_issues"
  echo '["bug"]' > "$STATE/labels"
  run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"既に bug"* ]]
  ! grep -qE 'issue (create|edit)' "$CALLS"
}

@test "manual 以外の子が 1 件でも残り作業を足し、manual はそれだけを待つ" {
  export RESULT="$(jq -c --argjson i "[$(item check manual '["ui"]'),$(item ui implementation '[]' 3)]" '.issues = $i' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.issues[] | [.key, .number]]' <<<"$output")" = '[["ui",3],["残り作業",20],["check",21]]' ]
  [ "$(grep -o 'issues/[0-9]*/dependencies.*' "$CALLS" | paste -sd' ' -)" = 'issues/20/dependencies/blocked_by -F issue_id=300 issues/21/dependencies/blocked_by -F issue_id=2000' ]
}

@test "manual だけの計画では残り作業を作らず、manual は何も待たない" {
  export RESULT="$(jq -c --argjson i "[$(item check manual '[]')]" '.issues = $i' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -qF '残り作業' "$CALLS" || false
  ! grep -qF 'dependencies' "$CALLS" || false
}

@test "残り作業を作れなければ失敗する" {
  sed -i.bak 's|"issue create")|"issue create") [ "$4" != 残り作業 ] \|\| exit 1|' "$GH_CMD"
  export RESULT="$(jq -c --argjson i "[$(item base implementation '[]'),$(item ui implementation '[]')]" '.issues = $i' <<<"$BASE")"
  run bash "$SCRIPT"
  [ "$status" -ne 0 ]
}
