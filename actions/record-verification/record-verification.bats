#!/usr/bin/env bats
# record-verification.sh の単体テスト。一時リポジトリで本物の git を使い、regen-diff.sh が出す patch と tree を使う。

setup() {
  ROOT="$(mktemp -d)"
  export GITHUB_OUTPUT="${ROOT}/output"
  : > "$GITHUB_OUTPUT"
  export PATCH_DIR="${ROOT}/patches" OUT_DIR="${ROOT}/out" RUN_ID=42
  export RESULTS='{"precheck":{"result":"success","outputs":{"proceed":"true"}},"checks":{"result":"success","outputs":{"review-result":"ok"}},"lint":{"result":"success","outputs":{}},"test":{"result":"failure","outputs":{}}}'
  SCRIPT="${BATS_TEST_DIRNAME}/record-verification.sh"
  REGEN="${BATS_TEST_DIRNAME}/../regen-diff/regen-diff.sh"
  mkdir -p "${ROOT}/repo"
  cd "${ROOT}/repo"
  git init -q .
  git config user.name test
  git config user.email test@example.com
  printf 'lock: 1\n' > pnpm-lock.yaml
  printf 'a  =1\n' > a.ts
  git add -A
  git commit -qm init
}

teardown() {
  rm -rf "$ROOT"
}

# ジョブ $1 が作業ツリーを仕上げ、pathspec $2 で regen-diff したときの artifact を作る。作業ツリーは元に戻す。
regen() {
  printf 'lock: 2\n' > pnpm-lock.yaml
  printf 'a = 1\n' > a.ts
  OUT="$PATCH_DIR/regen-$1/regen.patch" TREE_OUT="$PATCH_DIR/regen-$1/tree" PATHSPEC="$2" \
    GITHUB_OUTPUT=/dev/null bash "$REGEN" >/dev/null
  git checkout -q -- .
}

@test "records the tree and the lint / test results, and keeps one patch, when every job verified the same tree" {
  regen lint $'pnpm-lock.yaml\na.ts'
  regen test-node22 $'pnpm-lock.yaml\na.ts'
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'inherit=true' "$GITHUB_OUTPUT"
  grep -qx "patch-dir=${OUT_DIR}/patch" "$GITHUB_OUTPUT"
  [ "$(find "$OUT_DIR/patch" -name '*.patch' | wc -l | tr -d ' ')" = 1 ]
  git apply --binary "$OUT_DIR/patch/regen/regen.patch"
  git add -A
  [ "$(jq -r .tree "$OUT_DIR/record/record.json")" = "$(git write-tree)" ]
  [ "$(jq -c .results "$OUT_DIR/record/record.json")" = '{"lint":"success","test":"failure"}' ]
  [ "$(jq -r .run_id "$OUT_DIR/record/record.json")" = 42 ]
}

@test "does not inherit when a lint / test job left no artifact" {
  regen lint $'pnpm-lock.yaml\na.ts'
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx 'inherit=false' "$GITHUB_OUTPUT"
  grep -qx "patch-dir=${PATCH_DIR}" "$GITHUB_OUTPUT"
  [[ "$output" == *"test が検証した tree を残していない"* ]]
  [ ! -e "$OUT_DIR/record/record.json" ]
}

@test "does not inherit when a job changed files outside its pathspec" {
  regen lint $'pnpm-lock.yaml\na.ts'
  regen test 'pnpm-lock.yaml'
  run bash "$SCRIPT"
  grep -qx 'inherit=false' "$GITHUB_OUTPUT"
  [[ "$output" == *"regen-test"* ]]
}

@test "does not inherit when the jobs verified different trees" {
  regen lint $'pnpm-lock.yaml\na.ts'
  regen test $'pnpm-lock.yaml\na.ts'
  echo 0000000000000000000000000000000000000000 > "$PATCH_DIR/regen-test/tree"
  run bash "$SCRIPT"
  grep -qx 'inherit=false' "$GITHUB_OUTPUT"
  [[ "$output" == *"ジョブごとに検証した tree が違う"* ]]
}

@test "does not trust a tree that the patch does not produce" {
  regen lint $'pnpm-lock.yaml\na.ts'
  regen test $'pnpm-lock.yaml\na.ts'
  tree="$(git rev-parse 'HEAD^{tree}')"
  echo "$tree" > "$PATCH_DIR/regen-lint/tree"
  echo "$tree" > "$PATCH_DIR/regen-test/tree"
  run bash "$SCRIPT"
  grep -qx 'inherit=false' "$GITHUB_OUTPUT"
  [[ "$output" == *"ジョブの報告"* ]]
}

@test "does not inherit when a job pushed its patch itself" {
  regen lint $'pnpm-lock.yaml\na.ts'
  regen test $'pnpm-lock.yaml\na.ts'
  : > "$PATCH_DIR/regen-lint/pushed"
  run bash "$SCRIPT"
  grep -qx 'inherit=false' "$GITHUB_OUTPUT"
}
