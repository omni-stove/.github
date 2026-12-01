#!/usr/bin/env bats
# inherit-verification.sh の単体テスト。gh はスタブにし、API の応答を固定のファイルで返す。

setup() {
  ROOT="$(mktemp -d)"
  export GITHUB_OUTPUT="${ROOT}/output"
  : > "$GITHUB_OUTPUT"
  export REPO=o/r RUN_ID=30 SHA=merge2 HEAD_REF='feature/x' API="${ROOT}/api"
  SCRIPT="${BATS_TEST_DIRNAME}/inherit-verification.sh"
  mkdir -p "$API" "${ROOT}/bin"
  echo '{"tree":{"sha":"T"}}' > "$API/commit"
  echo '{"workflow_id":7}' > "$API/run"
  echo '{"workflow_runs":[{"id":30},{"id":20},{"id":10}]}' > "$API/runs"
  echo '{"artifacts":[]}' > "$API/artifacts-20"
  echo '{"artifacts":[]}' > "$API/artifacts-10"
  cat > "${ROOT}/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = api ] || exit 1
echo "$2" >> "$API/calls"
case "$2" in
  repos/o/r/git/commits/merge2) f=commit ;;
  repos/o/r/actions/runs/30) f=run ;;
  repos/o/r/actions/workflows/7/runs\?branch=feature%2Fx\&event=pull_request*) f=runs ;;
  repos/o/r/actions/runs/*/artifacts\?name=ci-verified) r="${2#repos/o/r/actions/runs/}"; f="artifacts-${r%%/*}" ;;
  repos/o/r/actions/artifacts/*/zip) a="${2#repos/o/r/actions/artifacts/}"; cat "$API/zip-${a%/zip}"; exit 0 ;;
  *) echo "unexpected: $2" >&2; exit 1 ;;
esac
if [ "${3:-}" = --jq ]; then jq -r "$4" "$API/$f"; else cat "$API/$f"; fi
STUB
  chmod +x "${ROOT}/bin/gh"
  export GH_CMD="${ROOT}/bin/gh"
}

teardown() {
  rm -rf "$ROOT"
}

# run $1 に tree $2 の記録を artifact $3 として置く。
record() {
  echo "{\"artifacts\":[{\"id\":$3,\"expired\":false}]}" > "$API/artifacts-$1"
  mkdir -p "${ROOT}/zip-$3"
  echo "{\"tree\":\"$2\",\"run_id\":$1,\"results\":{\"lint\":\"success\",\"test\":\"failure\"}}" > "${ROOT}/zip-$3/record.json"
  (cd "${ROOT}/zip-$3" && zip -q - record.json) > "$API/zip-$3"
}

@test "inherits the results of the newest earlier run that verified the same tree" {
  record 20 T 200
  record 10 T 100
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'inherited=true' "$GITHUB_OUTPUT"
  grep -qx 'results={"lint":"success","test":"failure"}' "$GITHUB_OUTPUT"
  grep -qx 'run-id=20' "$GITHUB_OUTPUT"
  ! grep -q 'runs/30/artifacts' "$API/calls"
}

@test "skips a run whose record is for another tree" {
  record 20 OTHER 200
  record 10 T 100
  run bash "$SCRIPT"
  grep -qx 'run-id=10' "$GITHUB_OUTPUT"
}

@test "does not inherit when no run verified the tree" {
  record 20 OTHER 200
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'inherited=false' "$GITHUB_OUTPUT"
  ! grep -q '^results=' "$GITHUB_OUTPUT"
}

@test "ignores an expired record" {
  record 20 T 200
  echo '{"artifacts":[{"id":200,"expired":true}]}' > "$API/artifacts-20"
  run bash "$SCRIPT"
  grep -qx 'inherited=false' "$GITHUB_OUTPUT"
}
