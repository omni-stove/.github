#!/usr/bin/env bats
# create-issue-pr.sh の単体テスト。git は dirty 判定をスタブし、create-pr.sh は呼び出しを記録する
# スタブに差し替える (実 commit / push / PR 作成はしない)。pr-body-template.sh は実物を使う。

setup() {
  ROOT="$(mktemp -d)"
  CALLS="${ROOT}/calls"
  : > "$CALLS"
  DIRTY="${ROOT}/dirty"
  echo 1 > "$DIRTY"
  SCRIPT="${BATS_TEST_DIRNAME}/create-issue-pr.sh"

  export CREATE_PR_CMD="${ROOT}/create-pr"
  cat > "$CREATE_PR_CMD" <<STUB
#!/usr/bin/env bash
echo "create-pr \$*" >> "$CALLS"
echo "https://github.com/o/r/pull/777"
STUB
  chmod +x "$CREATE_PR_CMD"

  STUB_DIR="${ROOT}/bin"
  mkdir -p "$STUB_DIR"
  cat > "${STUB_DIR}/git" <<STUB
#!/usr/bin/env bash
case "\$1" in
  status) [ "\$(cat "$DIRTY")" = "0" ] || echo " M file" ;;
  rev-parse) echo "\${HEAD_SHA:-abc}" ;;
esac
STUB
  chmod +x "${STUB_DIR}/git"
  PATH="${STUB_DIR}:${PATH}"

  export GH_CMD="${STUB_DIR}/gh"
  cat > "$GH_CMD" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" >> "${ROOT}/gh-calls"
STUB
  chmod +x "$GH_CMD"
  export GITHUB_OUTPUT="${ROOT}/output"
  : > "$GITHUB_OUTPUT"
  export BASE=main
}

teardown() {
  rm -rf "$ROOT"
}

@test "errors when BRANCH or BASE is missing" {
  BASE=main run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  BASE= BRANCH=b run bash "$SCRIPT"
  [ "$status" -ne 0 ]
}

@test "skips the PR when the working tree is clean and writes empty outputs" {
  echo 0 > "$DIRTY"
  STRUCTURED='{"message":"修正不要"}' BRANCH=agent-fix/issue-1 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -q 'create-pr' "$CALLS"
  grep -qx 'pr_url=' "$GITHUB_OUTPUT"
  grep -qx 'pr_number=' "$GITHUB_OUTPUT"
}

@test "treats commits the agent made as changes when START_SHA differs" {
  echo 0 > "$DIRTY"
  START_SHA=before HEAD_SHA=after BRANCH=b run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q 'create-pr b main' "$CALLS"
}

@test "passes branch, base, message, title and the template body to create-pr.sh" {
  STRUCTURED='{"message":"fix: bug","title":"バグを直す","purpose":"本文"}' \
    BRANCH=agent-fix/issue-1 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q 'create-pr agent-fix/issue-1 main fix: bug バグを直す ## 目的' "$CALLS"
  grep -q '本文' "$CALLS"
  grep -qx 'pr_url=https://github.com/o/r/pull/777' "$GITHUB_OUTPUT"
  grep -qx 'pr_number=777' "$GITHUB_OUTPUT"
}

@test "defaults empty fields" {
  STRUCTURED='{}' BRANCH=b run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q 'create-pr b main Apply changes from issue Apply changes from issue ## 目的' "$CALLS"
  grep -q '(記載なし)' "$CALLS"
  ! grep -q '## 実装方針' "$CALLS"
  ! grep -q '## 確認方法' "$CALLS"
  ! grep -q '## 見て欲しいポイント' "$CALLS"
}

@test "defaults to title for message when only title is present" {
  STRUCTURED='{"title":"T"}' BRANCH=b run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q 'create-pr b main T T ## 目的' "$CALLS"
}

@test "passes labels and draft through" {
  STRUCTURED='{"message":"m","title":"t"}' \
    BRANCH=b LABELS='prototype App:web' DRAFT=true run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q -- '--label prototype --label App:web --draft' "$CALLS"
}

@test "always closes the issue" {
  STRUCTURED='{"message":"m","title":"t","purpose":"p"}' BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q -- '- Closes #7' "$CALLS"
  ! grep -q 'refs' "$CALLS"
}

@test "strips closing keywords the agent wrote so only the target issue closes" {
  STRUCTURED='{"message":"Fixes #99","title":"resolves #42","purpose":"Closes #99 と closes: #42 を直す","approach":"fixed #7","verification":"v","review_points":"r"}' \
    BRANCH=b ISSUE=99 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(grep -ciE '(close[sd]?|fix(e[sd])?|resolve[sd]?):? *#' "$CALLS")" -eq 1 ]
  grep -q -- '- Closes #99' "$CALLS"
  grep -q '#99 と #42 を直す' "$CALLS"
}

@test "assembles all four template sections" {
  STRUCTURED='{"message":"m","title":"t","purpose":"落ちるのを直す","approach":"null ガードを追加","verification":"一覧画面で確かめる","review_points":"境界値"}' \
    BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q '## 目的' "$CALLS"
  grep -q '落ちるのを直す' "$CALLS"
  grep -q '## 実装方針' "$CALLS"
  grep -q 'null ガードを追加' "$CALLS"
  grep -q '## 確認方法' "$CALLS"
  grep -q '一覧画面で確かめる' "$CALLS"
  grep -q '## 見て欲しいポイント' "$CALLS"
  grep -q '境界値' "$CALLS"
}

@test "comments the no-PR reason and run URL on the issue when clean" {
  echo 0 > "$DIRTY"
  STRUCTURED='{"message":"着手条件を確認できない\n依存 Issue に接続できない","title":"t"}' \
    GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=123 \
    BRANCH=b ISSUE=810 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'issue' "${ROOT}/gh-calls"
  grep -qx 'comment' "${ROOT}/gh-calls"
  grep -qx '810' "${ROOT}/gh-calls"
  grep -qx '> 着手条件を確認できない' "${ROOT}/gh-calls"
  grep -qx '> 依存 Issue に接続できない' "${ROOT}/gh-calls"
  grep -q '実行ログ: https://github.com/o/r/actions/runs/123' "${ROOT}/gh-calls"
}

@test "does not fail when commenting the no-PR reason fails, and does not call gh without ISSUE" {
  echo 0 > "$DIRTY"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$GH_CMD"
  STRUCTURED='{"message":"m","title":"t"}' BRANCH=b ISSUE=811 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  printf '#!/usr/bin/env bash\necho "gh should not be called" >&2\nexit 3\n' > "$GH_CMD"
  STRUCTURED='{"message":"m","title":"t"}' BRANCH=b run bash "$SCRIPT"
  [ "$status" -eq 0 ]
}

@test "fails and says so on the issue when the agent ends clean without a reason" {
  echo 0 > "$DIRTY"
  STRUCTURED='' BRANCH=b ISSUE=812 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  grep -q '理由も返さずに終了した' "${ROOT}/gh-calls"
  grep -qx 'pr_url=' "$GITHUB_OUTPUT"
}

@test "fails and says so on the issue when the agent step failed with no changes" {
  echo 0 > "$DIRTY"
  STRUCTURED='{"message":"m"}' AGENT_OUTCOME=failure BRANCH=b ISSUE=813 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  grep -q 'エージェントが途中で失敗した (failure)' "${ROOT}/gh-calls"
}

@test "opens a draft PR from what a failed agent left" {
  AGENT_OUTCOME=failure BRANCH=b run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q -- '--draft' "$CALLS"
}

# leftover_gh <sub-issues JSON>: gh that serves the parent and its sub-issues and fails the commands matching $GH_FAIL
leftover_gh() {
  printf '%s' "$1" > "${ROOT}/subs"
  cat > "$GH_CMD" <<STUB
#!/usr/bin/env bash
printf '%s\n' "gh \$*" >> "${ROOT}/gh-calls"
[ -z "\${GH_FAIL:-}" ] || ! [[ "\$1 \$2" =~ \$GH_FAIL ]] || exit 1
case "\$*" in
  *issues/7/parent*) echo 3 ;;
  *issues/3/sub_issues*) jq -r "\${@: -1}" "${ROOT}/subs" ;;
  "pr view"*) echo 今の本文 ;;
esac
STUB
}
SUBS='[{"number":7,"state":"open","title":"a"},{"number":8,"state":"closed","title":"残り作業"},{"number":9,"state":"open","title":"残り作業"}]'
UNDONE='{"message":"m","title":"t","unimplemented":"- fixes #5 の配線"}'

@test "comments unimplemented requirements on the parent's open leftover issue" {
  leftover_gh "$SUBS"
  STRUCTURED="$UNDONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'gh issue comment 9 --body #7 の要求のうち、https://github.com/o/r/pull/777 で実装しなかったもの。' "${ROOT}/gh-calls"
  grep -qx -- '- #5 の配線' "${ROOT}/gh-calls"
  ! grep -qE 'issue create|pr edit' "${ROOT}/gh-calls" || false
}

@test "appends to the PR body when there is no leftover issue, it is the issue itself, or the comment fails" {
  for subs in '[{"number":9,"state":"closed","title":"残り作業"}]' '[{"number":7,"state":"open","title":"残り作業"}]'; do
    rm -f "${ROOT}/gh-calls"
    leftover_gh "$subs"
    STRUCTURED="$UNDONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -qx 'gh pr edit https://github.com/o/r/pull/777 --body 今の本文' "${ROOT}/gh-calls"
    grep -qx '## 実装しなかったこと' "${ROOT}/gh-calls"
    ! grep -q 'issue comment' "${ROOT}/gh-calls" || false
  done
  for fail in '^issue comment' '^api'; do
    rm -f "${ROOT}/gh-calls"
    leftover_gh "$SUBS"
    GH_FAIL="$fail" STRUCTURED="$UNDONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -q 'gh pr edit' "${ROOT}/gh-calls"
  done
}

@test "falls back to a PR comment, and fails when nothing can be written" {
  leftover_gh '[]'
  GH_FAIL='^pr edit' STRUCTURED="$UNDONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q 'gh pr comment https://github.com/o/r/pull/777' "${ROOT}/gh-calls"
  GH_FAIL='.' STRUCTURED="$UNDONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"#5 の配線"* ]]
  grep -qx 'pr_number=777' "$GITHUB_OUTPUT"
}

@test "writes nothing extra when everything is implemented" {
  STRUCTURED='{"message":"m","title":"t","unimplemented":""}' BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "${ROOT}/gh-calls" ]
}

DONE='{"message":"解消済み","nothing_to_do":true,"unimplemented":""}'

@test "closes the issue as completed with the reason when nothing is left to do" {
  echo 0 > "$DIRTY"
  leftover_gh '[]'
  CLOSE_WHEN_DONE=true STRUCTURED="$DONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'gh issue comment 7 --body やることが残っていないため、変更せずに閉じる。' "${ROOT}/gh-calls"
  grep -qx '> 解消済み' "${ROOT}/gh-calls"
  grep -qx 'gh issue close 7 --reason completed' "${ROOT}/gh-calls"
}

@test "keeps the issue open unless the mode, outcome, reason and items all allow closing" {
  echo 0 > "$DIRTY"
  leftover_gh '[]'
  STRUCTURED="$DONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
  CLOSE_WHEN_DONE=true AGENT_OUTCOME=failure STRUCTURED="$DONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
  for s in '{"message":"m","nothing_to_do":false}' '{"title":"t","nothing_to_do":true}' '{"message":"m","nothing_to_do":true,"unimplemented":"- x"}'; do
    CLOSE_WHEN_DONE=true STRUCTURED="$s" BRANCH=b ISSUE=7 run bash "$SCRIPT"
    [ "$status" -eq 0 ]
  done
  [ "$(grep -c 'エージェントはコードを変更せずに終了した' "${ROOT}/gh-calls")" -eq 4 ]
  ! grep -q 'issue close' "${ROOT}/gh-calls" || false
}

@test "does not close an issue whose reason could not be commented, and fails when closing fails" {
  echo 0 > "$DIRTY"
  leftover_gh '[]'
  GH_FAIL='^issue comment' CLOSE_WHEN_DONE=true STRUCTURED="$DONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  ! grep -q 'issue close' "${ROOT}/gh-calls" || false
  GH_FAIL='^issue close' CLOSE_WHEN_DONE=true STRUCTURED="$DONE" BRANCH=b ISSUE=7 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}
