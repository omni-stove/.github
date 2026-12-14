#!/usr/bin/env bats
# range.sh の単体テスト。git は本物の repo を作り、gh は fixtures を返すスタブに差し替える。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/range.sh"
  FIX="$BATS_TEST_TMPDIR/fixtures"
  mkdir -p "$FIX"
  cat > "$BATS_TEST_TMPDIR/gh" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *releases*) cat "$FIX/releases" ;;
  *"deployments?"*) cat "$FIX/deployments" ;;
  *"/statuses"*) id="\${2#*deployments/}"; cat "$FIX/status-\${id%%/*}" ;;
  *"actions/workflows?"*) cat "$FIX/workflows" ;;
  *"/runs?"*) cat "$FIX/runs" ;;
esac
STUB
  chmod +x "$BATS_TEST_TMPDIR/gh"
  export GH_CMD="$BATS_TEST_TMPDIR/gh" GH_REPO=omni-stove/app
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out" RUNNER_TEMP="$BATS_TEST_TMPDIR"
  unset BASE HEAD TAG_PATTERN ENVIRONMENT RELEASE_WORKFLOW GITHUB_EVENT_NAME GITHUB_EVENT_PATH
  : > "$GITHUB_OUTPUT"
  cd "$BATS_TEST_TMPDIR" && git init -q repo && cd repo
  git config user.email t@example.com && git config user.name t
  for i in 1 2 3 4; do
    GIT_COMMITTER_DATE="2026-12-0${i}T10:00:00Z" GIT_AUTHOR_DATE="2026-12-0${i}T10:00:00Z" git commit -q --allow-empty -m "c$i"
    eval "C$i=\$(git rev-parse HEAD)"
  done
  git checkout -q -b side "$C2" && GIT_COMMITTER_DATE="2026-12-05T10:00:00Z" git commit -q --allow-empty -m side
  SIDE="$(git rev-parse HEAD)"
  git checkout -q -
}

out() {
  awk -v name="$1" '
    index($0, name "<<") == 1 { delim = substr($0, length(name) + 3); inside = 1; next }
    inside && $0 == delim { exit }
    inside { print }' "$GITHUB_OUTPUT"
}

event() { printf '%s' "$1" > "$BATS_TEST_TMPDIR/event.json"; export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/event.json"; }

@test "tag: push したタグを head、1 つ前のタグを base にし、checkout を head に切り替える" {
  GIT_COMMITTER_DATE="2026-12-01T11:00:00Z" git tag v1.0 "$C1"
  GIT_COMMITTER_DATE="2026-12-03T11:00:00Z" git tag v1.1 "$C3"
  TRIGGER=tag GITHUB_EVENT_NAME=push event '{"ref":"refs/tags/v1.1"}'
  TRIGGER=tag GITHUB_EVENT_NAME=push run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out base)" = "$C1" ]
  [ "$(out head)" = "$C3" ]
  [ "$(out version)" = v1.1 ]
  [ "$(git rev-parse HEAD)" = "$C3" ]
}

@test "release: dispatch で何も渡さなければ最新の Release を head にし、prerelease と draft は位置にしない" {
  git tag v1.0 "$C1" && git tag v1.1 "$C2" && git tag v2.0-rc "$C4" && git tag v1.2 "$C3"
  cat > "$FIX/releases" <<'TXT'
v1.2
v1.1
v1.0
TXT
  TRIGGER=release GITHUB_EVENT_NAME=workflow_dispatch run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out base)" = "$C2" ]
  [ "$(out head)" = "$C3" ]
  [ "$(out version)" = v1.2 ]
}

@test "deploy: イベントの SHA を head にし、success の無い deployment と祖先でない SHA を飛ばして base にする。タグが無ければ日付と SHA" {
  printf '4\t%s\n3\t%s\n2\t%s\n1\t%s\n' "$C4" "$SIDE" "$C2" "$C1" > "$FIX/deployments"
  echo 1 > "$FIX/status-4"; echo 1 > "$FIX/status-3"; echo 0 > "$FIX/status-2"; echo 1 > "$FIX/status-1"
  event "{\"deployment\":{\"sha\":\"$C4\"}}"
  TRIGGER=deploy GITHUB_EVENT_NAME=deployment_status run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out base)" = "$C1" ]
  [ "$(out head)" = "$C4" ]
  [ "$(out version)" = "2026-12-04-${C4:0:7}" ]
}

@test "workflow: release workflow の成功した run の head_sha を位置にする" {
  printf '11\n' > "$FIX/workflows"
  printf '%s\n%s\n%s\n' "$C4" "$C3" "$C1" > "$FIX/runs"
  TRIGGER=workflow RELEASE_WORKFLOW=Release GITHUB_EVENT_NAME=workflow_run event "{\"workflow_run\":{\"head_sha\":\"$C3\"}}"
  TRIGGER=workflow RELEASE_WORKFLOW=Release GITHUB_EVENT_NAME=workflow_run run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out base)" = "$C1" ]
  [ "$(out head)" = "$C3" ]
}

@test "dispatch の base / head をそのまま使い、head のタグを version にする" {
  git tag release/7 "$C4"
  TRIGGER=deploy BASE="$C2" HEAD=release/7 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out base)" = "$C2" ]
  [ "$(out head)" = "$C4" ]
  [ "$(out version)" = release-7 ]
}

@test "前回が無い、祖先でない base、release-workflow が無いときは理由を残して落ちる" {
  : > "$FIX/releases"
  TRIGGER=release HEAD="$C2" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"base を指定して dispatch する"* ]]
  TRIGGER=tag BASE="$SIDE" HEAD="$C4" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"祖先ではない"* ]]
  TRIGGER=workflow HEAD="$C4" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  grep -q "release-workflow が要る" "$RUNNER_TEMP/release-demo-error"
}
