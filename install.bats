#!/usr/bin/env bats
SCRIPT="${BATS_TEST_DIRNAME}/install.sh"

setup() {
  DIR="$(mktemp -d)"
  mkdir -p "$DIR/bin" "$DIR/repo"
  export PATH="$DIR/bin:$PATH"
  export GH_LOG="$DIR/gh.log"
  : > "$GH_LOG"
  cat > "$DIR/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  "auth status"*) exit "${GH_AUTH:-0}" ;;
  *"repo view --json nameWithOwner"*) [ -n "${GH_NO_REMOTE:-}" ] && exit 1; echo "omni-stove/demo" ;;
  *"repo view --json visibility"*) echo "${GH_VISIBILITY:-PRIVATE}" ;;
  *"repo view --json defaultBranchRef"*) echo "${GH_DEFAULT_BRANCH:-main}" ;;
  *"secret list --org"*) printf '%s\n' ${GH_ORG_SECRETS:-} ;;
  *"secret list"*) printf '%s\n' ${GH_REPO_SECRETS:-} ;;
  *"variable list --org"*) ;;
  *"variable list"*) printf '%s\n' ${GH_VARIABLES:-} ;;
  *"label create"*) exit "${GH_LABEL_STATUS:-0}" ;;
  *"--method POST"*|*"--method PUT"*) cat > "$GH_LOG.body"; exit "${GH_API_STATUS:-0}" ;;
  *"rulesets --jq"*) printf '%s\n' "${GH_RULESET_ID:-}" ;;
  *) exit 0 ;;
esac
STUB
  chmod +x "$DIR/bin/gh"
  cd "$DIR/repo"
  git init -q .
  printf '{"name":"demo","scripts":{"lint":"biome check .","test":"vitest run"}}\n' > package.json
  : > pnpm-lock.yaml
}

teardown() {
  rm -rf "$DIR"
}

@test "fails outside a git repository" {
  cd "$DIR"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"git リポジトリの中で実行"* ]]
}

@test "unknown option prints usage and exits 2" {
  run bash "$SCRIPT" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown option: --bogus"* ]]
  [[ "$output" == *"usage:"* ]]
}

@test "detects lint and test from package.json and skips the missing typecheck with a todo" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"created	.github/workflows/ci.yml"* ]]
  [[ "$output" == *"created	.github/workflows/hotfix-revert-approve.yml"* ]]
  [ ! -e .github/workflows/auto-merge.yml ]
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci.yml@main" .github/workflows/ci.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/precheck.yml@main" .github/workflows/ci.yml
  grep -A3 -x "    uses: omni-stove/.github/.github/workflows/precheck.yml@main" .github/workflows/ci.yml | grep -qx "      checks: read"
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci-gate.yml@main" .github/workflows/ci.yml
  grep -qx "        uses: omni-stove/.github/actions/setup-pnpm-node@main" .github/workflows/ci.yml
  grep -qx "          node-version: \"24\"" .github/workflows/ci.yml
  grep -qx "        run: 'pnpm lint'" .github/workflows/ci.yml
  grep -qx "        run: 'echo \"skip: no typecheck script\"'" .github/workflows/ci.yml
  grep -qx "        run: 'pnpm test'" .github/workflows/ci.yml
  [ "$(grep -c "^    if: needs.precheck.outputs.proceed == 'true'" .github/workflows/ci.yml)" -eq 2 ]
  [ "$(sed -n '/^  checks:/{n;n;p;}' .github/workflows/ci.yml)" = "    if: needs.precheck.outputs.review == 'true'" ]
  grep -qxF "    needs: [precheck, checks, lint, test]" .github/workflows/ci.yml
  grep -qxF '      results: ${{ toJSON(needs) }}' .github/workflows/ci.yml
  grep -qxF '      conflicted: ${{ needs.precheck.outputs.conflicted }}' .github/workflows/ci.yml
  grep -qxF '      review-result: ${{ needs.checks.outputs.review-result }}' .github/workflows/ci.yml
  grep -qx "      run-review: false" .github/workflows/ci.yml
  grep -qx "      finalize: false" .github/workflows/ci.yml
  ! grep -q "run-fix\|run-merge" .github/workflows/ci.yml
  grep -qxF "    branches: [main]" .github/workflows/ci.yml
  ! grep -q "review-allowed-bots" .github/workflows/ci.yml
  [[ "$output" == *"todo	package.json に typecheck script が無い"* ]]
  [[ "$output" != *"lint script が無い"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/hotfix-revert-approve.yml@main" .github/workflows/hotfix-revert-approve.yml
}

@test "reads the node version from mise.toml" {
  printf '[tools]\npnpm = "10"\nnode = "22.11.0"\n' > mise.toml
  echo "v20" > .node-version
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx "          node-version: \"22\"" .github/workflows/ci.yml
}

@test "reads the node version from a mise table value" {
  printf '[tools]\nnode = { version = "23", postinstall = "corepack enable" }\n' > mise.toml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx "          node-version: \"23\"" .github/workflows/ci.yml
}

@test "falls back to .node-version when mise.toml pins no node, and to 24 when nothing does" {
  printf '[tools]\npnpm = "10"\n' > mise.toml
  echo "v20.1.0" > .node-version
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx "          node-version: \"20\"" .github/workflows/ci.yml
  rm .node-version
  run bash "$SCRIPT" --force
  grep -qx "          node-version: \"24\"" .github/workflows/ci.yml
}

@test "writes the skip placeholder without a test script and takes the default branch from gh" {
  printf '{"scripts":{"lint":"x","typecheck":"y"}}\n' > package.json
  GH_DEFAULT_BRANCH=develop run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx "        run: 'echo \"skip: no test script\"'" .github/workflows/ci.yml
  grep -qx "        run: 'pnpm typecheck'" .github/workflows/ci.yml
  grep -qxF "    branches: [develop]" .github/workflows/ci.yml
  [[ "$output" == *"todo	package.json に test script が無い"* ]]
}

@test "reports missing package.json and pnpm-lock.yaml as todos" {
  rm package.json pnpm-lock.yaml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"todo	package.json が無い"* ]]
  [[ "$output" == *"todo	pnpm-lock.yaml が無い"* ]]
}

@test "keeps files it did not generate unless --force" {
  mkdir -p .github/workflows
  echo mine > .github/workflows/ci.yml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept	.github/workflows/ci.yml (install.sh が作ったものではない"* ]]
  [ "$(cat .github/workflows/ci.yml)" = "mine" ]
  run bash "$SCRIPT" --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"overwritten	.github/workflows/ci.yml"* ]]
  grep -q "uses: omni-stove" .github/workflows/ci.yml
}

@test "a second run reports generated workflows as unchanged" {
  bash "$SCRIPT" --ref v1 >/dev/null
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"update	.github/workflows/ci.yml の precheck / checks / CI Gate の with: と参照 (@v1) を引き継ぎ"* ]]
  [[ "$output" == *"unchanged	.github/workflows/ci.yml"* ]]
  [[ "$output" == *"unchanged	.github/workflows/hotfix-revert-approve.yml"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci.yml@v1" .github/workflows/ci.yml
}

@test "updates only the checks and CI Gate jobs, keeping edited with: values, extra keys and the repo's jobs" {
  bash "$SCRIPT" --fix --ref v1 >/dev/null
  sed -i.bak \
    -e "s|run: 'pnpm lint'|run: 'pnpm lint:ci'|" \
    -e 's|          node-version: "24"|          node-version: "22"|' \
    -e 's|^      run-fix: true$|      run-fix: true\n      node-version: "22"  # 以前の install.sh が CI Gate に書いていた|' \
    -e '/id-token: write/d' \
    -e 's|^      run-review: false$|      run-review: false\n      # 生成物は見ない\n      review-exclude-patterns: \|\n        "**/*.gen.ts"|' \
    -e 's|^  pull_request:$|  pull_request:\n  workflow_dispatch:|' \
    .github/workflows/ci.yml
  rm .github/workflows/ci.yml.bak
  echo "x" > .node-version
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"updated	.github/workflows/ci.yml"* ]]
  [ "$(grep -c "^      id-token: write" .github/workflows/ci.yml)" -eq 2 ]
  grep -qx "        run: 'pnpm lint:ci'" .github/workflows/ci.yml
  [ "$(grep -c '^          node-version: "22"$' .github/workflows/ci.yml)" -eq 2 ]
  ! grep -q '^      node-version:' .github/workflows/ci.yml
  grep -qx '      # 生成物は見ない' .github/workflows/ci.yml
  grep -qxF '      review-exclude-patterns: |' .github/workflows/ci.yml
  grep -qxF '        "**/*.gen.ts"' .github/workflows/ci.yml
  grep -qx "  workflow_dispatch:" .github/workflows/ci.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci.yml@v1" .github/workflows/ci.yml
  [[ "$output" == *"detect	default-branch=main node=22"* ]]
  ! grep -q '^$' <(sed -n '/^    with:/,/secrets: inherit/p' .github/workflows/ci.yml)
  run bash "$SCRIPT"
  [[ "$output" == *"unchanged	.github/workflows/ci.yml"* ]]
}

@test "an added repo job is kept and joins the CI Gate's needs" {
  bash "$SCRIPT" >/dev/null
  awk '/^  ci:$/ { print "  build:\n    needs: checks\n    runs-on: ubuntu-latest\n    steps:\n      - run: pnpm build\n" } { print }' \
    .github/workflows/ci.yml > ci.tmp && mv ci.tmp .github/workflows/ci.yml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF "    needs: [precheck, checks, lint, test, build]" .github/workflows/ci.yml
  grep -qxF "      - run: pnpm build" .github/workflows/ci.yml
}

@test "moves a ci.yml of the previous form to checks, lint, test and CI Gate, keeping the job name and on:" {
  mkdir -p .github/workflows
  cat > .github/workflows/ci.yml <<'YAML'
name: CI

on:
  pull_request:
    paths:
      - "**/*.ts"

jobs:
  # 必須チェック
  build:
    uses: omni-stove/.github/.github/workflows/ci.yml@v1
    permissions:
      contents: read
    with:
      node-version: "22"
      lint-command: 'pnpm lint:all'
      test-command: 'pnpm test:all'
      run-test: true
      test-jobs: '[{"name":"e2e","command":"pnpm e2e"}]'
      run-review: true
      review-instructions: "型を見る"
      run-fix: true
      fix-tier: "high"
    secrets: inherit
YAML
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"update	.github/workflows/ci.yml を precheck / checks / lint / test / CI Gate の形に移す"* ]]
  grep -qxF '      - "**/*.ts"' .github/workflows/ci.yml
  grep -qx "  # 必須チェック" .github/workflows/ci.yml
  grep -qx "  checks:" .github/workflows/ci.yml
  grep -qx "  build:" .github/workflows/ci.yml
  grep -qxF "    needs: [precheck, checks, lint, test]" .github/workflows/ci.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/precheck.yml@v1" .github/workflows/ci.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci-gate.yml@v1" .github/workflows/ci.yml
  [ "$(sed -n '/# 必須チェック/{n;p;}' .github/workflows/ci.yml)" = "  precheck:" ]
  grep -qx "        run: 'pnpm lint:all'" .github/workflows/ci.yml
  grep -qx "        run: 'pnpm test:all'" .github/workflows/ci.yml
  grep -qx "          node-version: \"22\"" .github/workflows/ci.yml
  grep -qx "      run-review: true" .github/workflows/ci.yml
  grep -qx '      review-instructions: "型を見る"' .github/workflows/ci.yml
  grep -qx "      run-fix: true" .github/workflows/ci.yml
  grep -qx '      fix-tier: "high"' .github/workflows/ci.yml
  ! grep -q '^      node-version:' .github/workflows/ci.yml
  ! grep -q "finalize:" .github/workflows/ci.yml
  ! grep -q "lint-command\|test-command\|run-test\|test-jobs" .github/workflows/ci.yml
  [ "$(sed -n '/^  checks:/,/^  lint:/p' .github/workflows/ci.yml | grep -c 'fix-tier\|run-fix')" -eq 0 ]
  [ "$(sed -n '/^  build:/,$p' .github/workflows/ci.yml | grep -c 'review-instructions')" -eq 0 ]
  [[ "$output" == *"todo	以前の ci.yml の test-jobs は新しい形に無い"* ]]
  run bash "$SCRIPT"
  [[ "$output" == *"unchanged	.github/workflows/ci.yml"* ]]
}

@test "drops the inputs ci.yml no longer has from a checks job that ran its own lint and test" {
  mkdir -p .github/workflows
  cat > .github/workflows/ci.yml <<'YAML'
name: CI

on:
  pull_request:

jobs:
  checks:
    uses: omni-stove/.github/.github/workflows/ci.yml@main
    with:
      run-lint: false
      run-test: false
      gate: false
      run-review: true
      # 自前の bot だけを許す
      review-allowed-bots: "omni-stove-agent"
    secrets: inherit

  lint:
    runs-on: ubuntu-latest
    steps:
      - run: biome ci .

  ci:
    needs: [checks, lint]
    if: always()
    uses: omni-stove/.github/.github/workflows/ci-gate.yml@main
    with:
      results: ${{ toJSON(needs) }}
    secrets: inherit
YAML
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -q "run-lint\|run-test\|gate: false" .github/workflows/ci.yml
  grep -qx "      # 自前の bot だけを許す" .github/workflows/ci.yml
  grep -qx '      review-allowed-bots: "omni-stove-agent"' .github/workflows/ci.yml
  grep -qxF "      - run: biome ci ." .github/workflows/ci.yml
  grep -qxF "    needs: [precheck, checks, lint]" .github/workflows/ci.yml
  ! grep -q "^  test:" .github/workflows/ci.yml
}

@test "adds the precheck job to a ci.yml whose checks job still ran it, moving the repo jobs' needs on checks" {
  mkdir -p .github/workflows
  cat > .github/workflows/ci.yml <<'YAML'
on:
  pull_request:

jobs:
  checks:
    uses: omni-stove/.github/.github/workflows/ci.yml@main
    with:
      run-review: true
    secrets: inherit

  # 差分を見る
  changes:
    needs: checks
    if: needs.checks.outputs.proceed == 'true'
    runs-on: ubuntu-latest
    steps:
      - run: echo

  lint:
    needs: [checks, changes]
    runs-on: ubuntu-latest
    steps:
      - run: biome ci .

  ci:
    needs: [checks, changes, lint]
    if: always()
    uses: omni-stove/.github/.github/workflows/ci-gate.yml@main
    with:
      results: ${{ toJSON(needs) }}
      conflicted: ${{ needs.checks.outputs.conflicted }}
    secrets: inherit
YAML
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(sed -n '/^jobs:/{n;p;}' .github/workflows/ci.yml)" = "  precheck:" ]
  [ "$(sed -n '/^  checks:/{n;p;}' .github/workflows/ci.yml)" = "    needs: precheck" ]
  [ "$(sed -n '/# 差分を見る/{n;n;p;}' .github/workflows/ci.yml)" = "    needs: precheck" ]
  [ "$(sed -n '/# 差分を見る/{n;n;n;p;}' .github/workflows/ci.yml)" = "    if: needs.precheck.outputs.proceed == 'true'" ]
  grep -qxF "    needs: [checks, changes]" .github/workflows/ci.yml
  grep -qxF "    needs: [precheck, checks, changes, lint]" .github/workflows/ci.yml
  grep -qxF '      conflicted: ${{ needs.precheck.outputs.conflicted }}' .github/workflows/ci.yml
  run bash "$SCRIPT"
  [[ "$output" == *"unchanged	.github/workflows/ci.yml"* ]]
}

@test "options given on an update override the carried-over values" {
  bash "$SCRIPT" --ref v1 >/dev/null
  run bash "$SCRIPT" --review --provider codex --ref v2
  [ "$status" -eq 0 ]
  [[ "$output" == *"updated	.github/workflows/ci.yml"* ]]
  [[ "$output" == *"updated	.github/workflows/hotfix-revert-approve.yml"* ]]
  grep -qx "      run-review: true" .github/workflows/ci.yml
  grep -qx "      review-provider: \"codex\"" .github/workflows/ci.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci.yml@v2" .github/workflows/ci.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/hotfix-revert-approve.yml@v2" .github/workflows/hotfix-revert-approve.yml
  [[ "$output" == *"todo	gh secret set OPENAI_API_KEY"* ]]
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"unchanged	.github/workflows/ci.yml"* ]]
  grep -qx "      run-review: true" .github/workflows/ci.yml
  grep -qx "      review-provider: \"codex\"" .github/workflows/ci.yml
  [[ "$output" == *"todo	gh secret set OPENAI_API_KEY"* ]]
}

@test "--auto-merge turns on run-merge with its label and the agent App, and it carries over" {
  run bash "$SCRIPT" --auto-merge
  [ "$status" -eq 0 ]
  grep -qx "      run-merge: true" .github/workflows/ci.yml
  [ ! -e .github/workflows/auto-merge.yml ]
  grep -q "label create skip-automerge" "$GH_LOG"
  [[ "$output" == *"AGENT_GH_APP_ID"* ]]
  sed -i.bak 's|^      run-merge: true$|      run-merge: true\n      merge-method: "rebase"|' .github/workflows/ci.yml
  rm .github/workflows/ci.yml.bak
  run bash "$SCRIPT"
  [[ "$output" == *"unchanged	.github/workflows/ci.yml"* ]]
  grep -qx '      merge-method: "rebase"' .github/workflows/ci.yml
}

@test "an approval-triggered auto-merge.yml is removed and moves to run-merge" {
  mkdir -p .github/workflows
  printf 'on:\n  pull_request_review:\n\njobs:\n  auto-merge:\n    uses: omni-stove/.github/.github/workflows/auto-merge.yml@v2\n    secrets: inherit\n' > .github/workflows/auto-merge.yml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed	.github/workflows/auto-merge.yml"* ]]
  [ ! -e .github/workflows/auto-merge.yml ]
  grep -qx "      run-merge: true" .github/workflows/ci.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci-gate.yml@v2" .github/workflows/ci.yml
}

@test "an auto-merge.yml install.sh did not write is kept" {
  mkdir -p .github/workflows
  echo mine > .github/workflows/auto-merge.yml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat .github/workflows/auto-merge.yml)" = "mine" ]
  ! grep -q "run-merge" .github/workflows/ci.yml
}

@test "re-detects the skip placeholders so an added script replaces them on update" {
  printf '{"scripts":{"lint":"x"}}\n' > package.json
  bash "$SCRIPT" >/dev/null
  grep -qx "        run: 'echo \"skip: no typecheck script\"'" .github/workflows/ci.yml
  grep -qx "        run: 'echo \"skip: no test script\"'" .github/workflows/ci.yml
  printf '{"scripts":{"lint":"x","typecheck":"y","test":"z"}}\n' > package.json
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"updated	.github/workflows/ci.yml"* ]]
  grep -qx "        run: 'pnpm typecheck'" .github/workflows/ci.yml
  grep -qx "        run: 'pnpm test'" .github/workflows/ci.yml
  [[ "$output" != *"script が無い"* ]]
}

@test "a test-command switched off by run-test false in the previous form is detected again" {
  mkdir -p .github/workflows
  printf 'on:\n  pull_request:\n\njobs:\n  ci:\n    uses: omni-stove/.github/.github/workflows/ci.yml@main\n    with:\n      run-test: false\n    secrets: inherit\n' > .github/workflows/ci.yml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx "        run: 'pnpm test'" .github/workflows/ci.yml
}

@test "--force drops the carried-over values and rewrites from detection" {
  bash "$SCRIPT" --review --ref v1 >/dev/null
  sed -i.bak "s|run: 'pnpm lint'|run: 'pnpm lint:ci'|" .github/workflows/ci.yml
  run bash "$SCRIPT" --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"overwritten	.github/workflows/ci.yml"* ]]
  [[ "$output" != *"update	"* ]]
  grep -qx "        run: 'pnpm lint'" .github/workflows/ci.yml
  grep -qx "      run-review: false" .github/workflows/ci.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci.yml@main" .github/workflows/ci.yml
}

@test "applies --review --provider --ref --auto-merge and disallows bots on a public repo" {
  GH_VISIBILITY=PUBLIC run bash "$SCRIPT" --review --provider codex --ref v1 --auto-merge
  [ "$status" -eq 0 ]
  grep -qx "    uses: omni-stove/.github/.github/workflows/ci.yml@v1" .github/workflows/ci.yml
  grep -qx "      run-review: true" .github/workflows/ci.yml
  grep -qx "      review-provider: \"codex\"" .github/workflows/ci.yml
  grep -q '^      review-allowed-bots: ""' .github/workflows/ci.yml
  grep -qx "    secrets: inherit" .github/workflows/ci.yml
  ! grep -q '^$' <(sed -n '/review-provider/,/secrets: inherit/p' .github/workflows/ci.yml)
  grep -qx "      run-merge: true" .github/workflows/ci.yml
  [[ "$output" == *"todo	gh secret set OPENAI_API_KEY"* ]]
  [[ "$output" == *"REVIEWER_GH_APP_ID / REVIEWER_GH_APP_PRIVATE_KEY を secrets に置く"* ]]
}

@test "rejects a provider other than claude or codex" {
  run bash "$SCRIPT" --provider gemini
  [ "$status" -eq 2 ]
  [[ "$output" == *"--provider は claude か codex"* ]]
}

@test "reports present secrets including organization secrets and emits no secret todo" {
  GH_REPO_SECRETS="REVIEWER_GH_APP_ID REVIEWER_GH_APP_PRIVATE_KEY" GH_ORG_SECRETS="CLAUDE_CODE_OAUTH_TOKEN" run bash "$SCRIPT" --review
  [ "$status" -eq 0 ]
  [[ "$output" == *"secret	CLAUDE_CODE_OAUTH_TOKEN / ANTHROPIC_API_KEY"* ]]
  [[ "$output" == *"secret	REVIEWER_GH_APP_ID / REVIEWER_GH_APP_PRIVATE_KEY"* ]]
  [[ "$output" != *"todo	gh secret set"* ]]
  grep -q "secret list --org omni-stove" "$GH_LOG"
}

@test "creates labels with gh and skips them with --no-labels" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"label	hotfix"* ]]
  [[ "$output" == *"label	revert"* ]]
  grep -q "label create hotfix --color b60205" "$GH_LOG"
  grep -q "label create revert --color 5319e7" "$GH_LOG"
  : > "$GH_LOG"
  run bash "$SCRIPT" --no-labels
  [ "$status" -eq 0 ]
  ! grep -q "label create" "$GH_LOG"
}

@test "without gh login writes workflows and turns labels, ruleset and secrets into todos" {
  GH_AUTH=1 run bash "$SCRIPT" --review --ruleset
  [ "$status" -eq 0 ]
  [[ "$output" == *"gh	not available"* ]]
  [[ "$output" == *"created	.github/workflows/ci.yml"* ]]
  [[ "$output" == *"todo	gh auth login してから: gh label create hotfix"* ]]
  [[ "$output" == *"warning	--ruleset は gh が必要"* ]]
  [[ "$output" == *"todo	ruleset / branch protection の必須チェックに \"ci / CI Gate\""* ]]
  [[ "$output" == *"todo	secrets を置く: CLAUDE_CODE_OAUTH_TOKEN"* ]]
  ! grep -q "label create" "$GH_LOG"
}

@test "--ruleset creates the ruleset with POST when none exists" {
  run bash "$SCRIPT" --ruleset
  [ "$status" -eq 0 ]
  [[ "$output" == *"ruleset	created \"CI Gate\""* ]]
  [[ "$output" != *"todo	ruleset"* ]]
  grep -q "api repos/omni-stove/demo/rulesets --method POST --input -" "$GH_LOG"
  grep -q '"context": "ci / CI Gate"' "$GH_LOG.body"
  grep -q '"include": \["~DEFAULT_BRANCH"\]' "$GH_LOG.body"
}

@test "--ruleset updates an existing ruleset with PUT" {
  GH_RULESET_ID=42 run bash "$SCRIPT" --ruleset
  [ "$status" -eq 0 ]
  [[ "$output" == *"ruleset	updated \"CI Gate\" (#42)"* ]]
  grep -q "api repos/omni-stove/demo/rulesets/42 --method PUT --input -" "$GH_LOG"
}

@test "--ruleset degrades to a warning and todo when the API call fails" {
  GH_API_STATUS=1 run bash "$SCRIPT" --ruleset
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning	ruleset を作れなかった"* ]]
  [[ "$output" == *"todo	ruleset / branch protection"* ]]
}

@test "always ends with the required-check todo and never dictates a commit" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"todo	ruleset / branch protection の必須チェックに \"ci / CI Gate\" だけを登録する"* ]]
  [[ "$output" != *"git commit"* ]]
}

@test "--issue-worker writes issue-worker.yml with the provider, creates its labels and asks for the agent App" {
  run bash "$SCRIPT" --issue-worker --provider codex --ref v1
  [ "$status" -eq 0 ]
  [[ "$output" == *"created	.github/workflows/issue-worker.yml"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/issue-worker.yml@v1" .github/workflows/issue-worker.yml
  grep -qxF "    types: [labeled]" .github/workflows/issue-worker.yml
  grep -qx "      provider: \"codex\"" .github/workflows/issue-worker.yml
  ! grep -q "regen-command" .github/workflows/issue-worker.yml
  ! grep -q "allowed-bots" .github/workflows/issue-worker.yml
  grep -qx "    secrets: inherit" .github/workflows/issue-worker.yml
  ! grep -q '^$' <(sed -n '/with:/,/secrets: inherit/p' .github/workflows/issue-worker.yml)
  [[ "$output" == *"label	prototype"* ]]
  [[ "$output" == *"label	implementation"* ]]
  [[ "$output" == *"label	security"* ]]
  grep -q "label create prototype --color fbca04" "$GH_LOG"
  grep -q "label create implementation --color 0e8a16" "$GH_LOG"
  grep -q "label create security --color e11d21" "$GH_LOG"
  [[ "$output" == *"todo	gh secret set OPENAI_API_KEY"* ]]
  [[ "$output" == *"todo	PR を作り自動修正を push する agent 用 GitHub App (reviewer とは別) の AGENT_GH_APP_ID / AGENT_GH_APP_PRIVATE_KEY"* ]]
  [[ "$output" != *"REVIEWER_GH_APP_ID"* ]]
}

@test "--issue-worker disallows bots on a public repo" {
  GH_VISIBILITY=PUBLIC run bash "$SCRIPT" --issue-worker
  [ "$status" -eq 0 ]
  grep -q '^      allowed-bots: ""' .github/workflows/issue-worker.yml
  grep -qx "      provider: \"claude\"" .github/workflows/issue-worker.yml
}

@test "--unblock writes unblock.yml and asks for the agent App" {
  run bash "$SCRIPT" --unblock --ref v1
  [ "$status" -eq 0 ]
  [[ "$output" == *"created	.github/workflows/unblock.yml"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/unblock.yml@v1" .github/workflows/unblock.yml
  grep -qxF "    types: [closed]" .github/workflows/unblock.yml
  grep -qx "  workflow_dispatch:" .github/workflows/unblock.yml
  grep -qx "    secrets: inherit" .github/workflows/unblock.yml
  [[ "$output" == *"todo	PR を作り自動修正を push する agent 用 GitHub App (reviewer とは別) の AGENT_GH_APP_ID / AGENT_GH_APP_PRIVATE_KEY"* ]]
  [[ "$output" != *"agent App の bot login"* ]]
}

@test "--unblock asks to let the agent App start the worker when issue-worker.yml disallows bots, and is kept on re-run" {
  GH_VISIBILITY=PUBLIC run bash "$SCRIPT" --issue-worker --unblock
  [ "$status" -eq 0 ]
  [[ "$output" == *"todo	issue-worker.yml の allowed-bots と allowed-users (指定していれば) に agent App の bot login"* ]]
  run bash "$SCRIPT" --ref v2
  [ "$status" -eq 0 ]
  [[ "$output" == *"updated	.github/workflows/unblock.yml"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/unblock.yml@v2" .github/workflows/unblock.yml
}

@test "without --issue-worker no worker labels or secrets are touched" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e .github/workflows/issue-worker.yml ]
  ! grep -q "label create prototype" "$GH_LOG"
  [[ "$output" != *"AGENT_GH_APP_ID"* ]]
}

@test "an existing issue-worker.yml is updated without --issue-worker, keeping edited with: values" {
  bash "$SCRIPT" --issue-worker >/dev/null
  sed -i.bak \
    -e 's|^    with:$|    with:\n      instructions: "apps/web の規約に従う"|' \
    .github/workflows/issue-worker.yml
  rm .github/workflows/issue-worker.yml.bak
  GH_REPO_SECRETS="AGENT_GH_APP_ID AGENT_GH_APP_PRIVATE_KEY CLAUDE_CODE_OAUTH_TOKEN" run bash "$SCRIPT" --ref v2
  [ "$status" -eq 0 ]
  [[ "$output" == *"updated	.github/workflows/issue-worker.yml"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/issue-worker.yml@v2" .github/workflows/issue-worker.yml
  grep -qx '      instructions: "apps/web の規約に従う"' .github/workflows/issue-worker.yml
  [[ "$output" == *"secret	AGENT_GH_APP_ID / AGENT_GH_APP_PRIVATE_KEY"* ]]
  [[ "$output" != *"todo	PR を作る agent 用"* ]]
  run bash "$SCRIPT"
  [[ "$output" == *"unchanged	.github/workflows/issue-worker.yml"* ]]
}

@test "the provider carries over from issue-worker.yml when ci.yml has none" {
  bash "$SCRIPT" --issue-worker --provider codex >/dev/null
  rm .github/workflows/ci.yml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx "      provider: \"codex\"" .github/workflows/issue-worker.yml
  grep -qx "      review-provider: \"codex\"" .github/workflows/ci.yml
}

@test "without gh login --issue-worker turns its labels and secrets into todos" {
  GH_AUTH=1 run bash "$SCRIPT" --issue-worker
  [ "$status" -eq 0 ]
  [[ "$output" == *"created	.github/workflows/issue-worker.yml"* ]]
  [[ "$output" == *"todo	gh auth login してから: gh label create prototype"* ]]
  [[ "$output" == *"todo	secrets を置く: CLAUDE_CODE_OAUTH_TOKEN (または ANTHROPIC_API_KEY / OPENAI_API_KEY), AGENT_GH_APP_ID"* ]]
}

@test "--fix turns on run-fix with actions read, its labels and the agent App" {
  run bash "$SCRIPT" --fix --provider codex
  [ "$status" -eq 0 ]
  grep -qx "      run-fix: true" .github/workflows/ci.yml
  grep -qx "      fix-provider: \"codex\"" .github/workflows/ci.yml
  ! grep -q "regen-command" .github/workflows/ci.yml
  grep -qx "      actions: read" .github/workflows/ci.yml
  grep -q "label create skip-autofix" "$GH_LOG"
  grep -q "label create force-autofix" "$GH_LOG"
  [[ "$output" == *"AGENT_GH_APP_ID"* ]]
  [[ "$output" == *"OPENAI_API_KEY"* ]]
}

@test "run-fix carries over on an update and stays off without --fix" {
  bash "$SCRIPT" >/dev/null
  ! grep -q "run-fix" .github/workflows/ci.yml
  ! grep -q "actions: read" .github/workflows/ci.yml
  ! grep -q "label create skip-autofix" "$GH_LOG"
  bash "$SCRIPT" --fix >/dev/null
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx "      run-fix: true" .github/workflows/ci.yml
  grep -qx "      actions: read" .github/workflows/ci.yml
}

@test "--fix writes fix-request.yml dispatched with a PR and a request, keeping edited with: values on re-run" {
  run bash "$SCRIPT" --fix --provider codex --ref v1
  [ "$status" -eq 0 ]
  [[ "$output" == *"created	.github/workflows/fix-request.yml"* ]]
  grep -qx "  workflow_dispatch:" .github/workflows/fix-request.yml
  grep -qxF 'run-name: fix-request #${{ inputs.pr-number }}' .github/workflows/fix-request.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/fix-request.yml@v1" .github/workflows/fix-request.yml
  grep -qxF '      pr-number: ${{ inputs.pr-number }}' .github/workflows/fix-request.yml
  grep -qxF '      request: ${{ inputs.request }}' .github/workflows/fix-request.yml
  grep -qx "      provider: \"codex\"" .github/workflows/fix-request.yml
  grep -qx "      actions: read" .github/workflows/fix-request.yml
  sed -i.bak 's|^      provider: "codex"$|      provider: "codex"\n      tier: high|' .github/workflows/fix-request.yml
  rm .github/workflows/fix-request.yml.bak
  run bash "$SCRIPT" --ref v2
  [ "$status" -eq 0 ]
  [[ "$output" == *"updated	.github/workflows/fix-request.yml"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/fix-request.yml@v2" .github/workflows/fix-request.yml
  grep -qx "      tier: high" .github/workflows/fix-request.yml
  [ "$(grep -cxF '      pr-number: ${{ inputs.pr-number }}' .github/workflows/fix-request.yml)" -eq 1 ]
}

@test "without --fix no fix-request.yml is written" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e .github/workflows/fix-request.yml ]
}

@test "the lint job of a pnpm repo installs unfrozen and hands the lockfile to regen-diff before linting" {
  run bash "$SCRIPT" --ref v1
  [ "$status" -eq 0 ]
  lint="$(sed -n '/^  lint:$/,/^  test:$/p' .github/workflows/ci.yml)"
  grep -qx "          frozen-lockfile: false" <<<"$lint"
  grep -qx "        uses: omni-stove/.github/actions/regen-diff@v1" <<<"$lint"
  grep -qx "          pathspec: pnpm-lock.yaml" <<<"$lint"
  [ "$(grep -n 'regen-diff' <<<"$lint" | cut -d: -f1)" -lt "$(grep -n "pnpm lint" <<<"$lint" | cut -d: -f1)" ]
  test="$(sed -n '/^  test:$/,/^  ci:$/p' .github/workflows/ci.yml)"
  ! grep -q "frozen-lockfile\|regen-diff" <<<"$test"
  [[ "$output" != *"regen-diff@v1 (pathspec"* ]]
}

@test "without pnpm-lock.yaml the lint job has no regen-diff" {
  rm pnpm-lock.yaml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -q "frozen-lockfile\|regen-diff" .github/workflows/ci.yml
}

@test "a lint job of the repo without regen-diff gets a todo, and is kept as it is" {
  bash "$SCRIPT" >/dev/null
  sed -i.bak -e '/frozen-lockfile: false/d' -e '/Hand the regenerated lockfile/,/pathspec: pnpm-lock.yaml/d' .github/workflows/ci.yml
  rm .github/workflows/ci.yml.bak
  ! grep -q "regen-diff" .github/workflows/ci.yml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -q "regen-diff" .github/workflows/ci.yml
  [[ "$output" == *"todo	ci.yml の lint ジョブの Setup pnpm & Node.js に frozen-lockfile: false を足し"* ]]
}

@test "regen-command is dropped on an update, with a todo only for one that did more than the lockfile" {
  bash "$SCRIPT" --fix --issue-worker >/dev/null
  sed -i.bak "s|^    with:$|    with:\n      regen-command: 'corepack enable \&\& pnpm install --lockfile-only --no-frozen-lockfile'|" .github/workflows/issue-worker.yml
  sed -i.bak "s|^      run-fix: true$|      run-fix: true\n      regen-command: 'pnpm install --lockfile-only --no-frozen-lockfile \&\& pnpm generate'|" .github/workflows/ci.yml
  rm .github/workflows/*.bak
  grep -q "regen-command" .github/workflows/issue-worker.yml
  grep -q "regen-command" .github/workflows/ci.yml
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -q "regen-command" .github/workflows/issue-worker.yml
  ! grep -q "regen-command" .github/workflows/ci.yml
  [[ "$output" == *"todo	regen-command ('pnpm install --lockfile-only --no-frozen-lockfile && pnpm generate') は使われなくなった"* ]]
  [ "$(grep -c "regen-command (" <<<"$output")" -eq 1 ]
}

@test "--proposer writes proposer.yml dispatched by the agent with its webhook, label and secrets, keeping edited with: values" {
  GH_VISIBILITY=PUBLIC run bash "$SCRIPT" --proposer --ref v1
  [ "$status" -eq 0 ]
  [[ "$output" == *"created	.github/workflows/proposer.yml"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/proposer.yml@v1" .github/workflows/proposer.yml
  grep -qx "  workflow_dispatch:" .github/workflows/proposer.yml
  grep -qxF '      webhook-url: ${{ vars.AGENT_ORIGIN }}/webhooks/proposals' .github/workflows/proposer.yml
  grep -qx '      provider: "claude"' .github/workflows/proposer.yml
  ! grep -q "allowed-bots" .github/workflows/proposer.yml
  ! grep -q "instructions-file" .github/workflows/proposer.yml
  grep -qx "    secrets: inherit" .github/workflows/proposer.yml
  grep -q "label create proposal --color d4c5f9" "$GH_LOG"
  [[ "$output" == *"todo	gh secret set CLAUDE_CODE_OAUTH_TOKEN"* ]]
  [[ "$output" == *"todo	gh secret set AGENT_WEBHOOK_SECRET"* ]]
  [[ "$output" == *"todo	gh variable set AGENT_ORIGIN"* ]]
  awk '$0 == "      provider: \"claude\"" { print; print "      max-proposals: 1"; print "      allowed-bots: \"agent[bot]\""; next } 1' \
    .github/workflows/proposer.yml > proposer.tmp && mv proposer.tmp .github/workflows/proposer.yml
  run bash "$SCRIPT" --ref v2 --provider codex
  [ "$status" -eq 0 ]
  [[ "$output" == *"updated	.github/workflows/proposer.yml"* ]]
  grep -qx "    uses: omni-stove/.github/.github/workflows/proposer.yml@v2" .github/workflows/proposer.yml
  grep -qx '      provider: "codex"' .github/workflows/proposer.yml
  grep -qx '      max-proposals: 1' .github/workflows/proposer.yml
  grep -qx '      allowed-bots: "agent\[bot\]"' .github/workflows/proposer.yml
}

@test "--proposer finds the webhook secret and AGENT_ORIGIN when set, and without --proposer writes nothing" {
  run bash "$SCRIPT"
  [ ! -e .github/workflows/proposer.yml ]
  ! grep -q "label create proposal" "$GH_LOG"
  GH_REPO_SECRETS="CLAUDE_CODE_OAUTH_TOKEN AGENT_WEBHOOK_SECRET" GH_VARIABLES=AGENT_ORIGIN run bash "$SCRIPT" --proposer
  [ "$status" -eq 0 ]
  [[ "$output" == *"secret	AGENT_WEBHOOK_SECRET"* ]]
  [[ "$output" == *"variable	AGENT_ORIGIN"* ]]
  [[ "$output" != *"todo	gh variable set AGENT_ORIGIN"* ]]
}

@test "--investigator writes investigator.yml taking the question and its id, and updates it without the option" {
  run bash "$SCRIPT"
  [ ! -e .github/workflows/investigator.yml ]
  run bash "$SCRIPT" --investigator --ref v1
  [ "$status" -eq 0 ]
  [[ "$output" == *"created	.github/workflows/investigator.yml"* ]]
  [[ "$output" == *"todo	gh secret set AGENT_WEBHOOK_SECRET"* ]]
  [[ "$output" == *"todo	gh variable set AGENT_ORIGIN"* ]]
  f=.github/workflows/investigator.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/investigator.yml@v1" "$f"
  for input in question investigation-id; do
    grep -qx "      ${input}:" "$f"
    grep -qxF "      ${input}: \${{ inputs.${input} }}" "$f"
  done
  grep -qxF '      webhook-url: ${{ vars.AGENT_ORIGIN }}/webhooks/investigations' "$f"
  grep -qx "    secrets: inherit" "$f"
  echo '      timeout-minutes: 10' > extra
  sed -i.bak '/^      provider: /r extra' "$f"
  run bash "$SCRIPT" --ref v2 --provider codex
  [ "$status" -eq 0 ]
  grep -qx "    uses: omni-stove/.github/.github/workflows/investigator.yml@v2" "$f"
  grep -qx '      provider: "codex"' "$f"
  grep -qx '      timeout-minutes: 10' "$f"
}

@test "--release-demo=release writes the caller dispatched by the agent, the config template, the label and the secrets todos" {
  run bash "$SCRIPT" --release-demo=release --ref v1
  [ "$status" -eq 0 ]
  [[ "$output" == *"created	.github/workflows/release-demo.yml"* ]]
  [[ "$output" == *"created	.github/release-demo.yml"* ]]
  f=.github/workflows/release-demo.yml
  grep -qx "    uses: omni-stove/.github/.github/workflows/release-demo.yml@v1" "$f"
  grep -qx "  release:" "$f"
  grep -qx "    types: \[published\]" "$f"
  grep -qx "  workflow_dispatch:" "$f"
  grep -qxF "    if: github.event_name == 'workflow_dispatch' || !github.event.release.prerelease" "$f"
  for input in mode base head draft_id instructions; do grep -qx "      ${input}:" "$f"; done
  grep -qx "      trigger: release" "$f"
  grep -qxF "      mode: \${{ inputs.mode || 'draft' }}" "$f"
  grep -qxF '      draft-id: ${{ inputs.draft_id }}' "$f"
  grep -qxF '      webhook-url: ${{ vars.AGENT_ORIGIN }}/webhooks/release-demos' "$f"
  ! grep -q "environment:\|release-workflow:\|tag-pattern:" "$f"
  grep -qx "    secrets: inherit" "$f"
  grep -qx "  bucket: \"\"" .github/release-demo.yml
  grep -q "label create no-demo --color c5def5" "$GH_LOG"
  [[ "$output" == *"todo	gh secret set RELEASE_DEMO_S3_ACCESS_KEY_ID"* ]]
  [[ "$output" == *"todo	gh secret set AGENT_WEBHOOK_SECRET"* ]]
  [[ "$output" == *"todo	gh variable set AGENT_ORIGIN"* ]]
  [[ "$output" == *"todo	.github/release-demo.yml に product"* ]]
}

@test "--release-demo keeps the type, edited with: values and the config on update, and switches the type's on: and keys" {
  run bash "$SCRIPT" --release-demo=deploy --environment prod
  [ "$status" -eq 0 ]
  f=.github/workflows/release-demo.yml
  grep -qx "  deployment_status:" "$f"
  grep -qF "github.event.deployment.environment == 'prod')" "$f"
  grep -qx '      environment: "prod"' "$f"
  echo "# edited" >> .github/release-demo.yml
  awk '$0 == "      provider: \"claude\"" { print; print "      max-scenes: 3"; next } 1' "$f" > tmp && mv tmp "$f"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept	.github/release-demo.yml"* ]]
  grep -qx "# edited" .github/release-demo.yml
  grep -qx '      environment: "prod"' "$f"
  grep -qx '      max-scenes: 3' "$f"
  run bash "$SCRIPT" --release-demo tag --tag-pattern 'v*'
  [ "$status" -eq 0 ]
  grep -qx '    tags: \["v\*"\]' "$f"
  grep -qx '      tag-pattern: "v\*"' "$f"
  ! grep -q "environment\|deployment_status\|    if:" "$f"
  grep -qx '      max-scenes: 3' "$f"
}

@test "--release-demo=workflow needs the release workflow's name and runs on its successful runs" {
  run bash "$SCRIPT" --release-demo=workflow
  [ "$status" -eq 2 ]
  [[ "$output" == *"--release-workflow"* ]]
  run bash "$SCRIPT" --release-demo=workflow --release-workflow Release
  [ "$status" -eq 0 ]
  f=.github/workflows/release-demo.yml
  grep -qx '    workflows: \["Release"\]' "$f"
  grep -qx '    types: \[completed\]' "$f"
  grep -qF "github.event.workflow_run.conclusion == 'success'" "$f"
  grep -qx '      release-workflow: "Release"' "$f"
  run bash "$SCRIPT" --release-demo=nightly
  [ "$status" -eq 2 ]
}

@test "without --release-demo writes nothing for it, and finds its secrets when set" {
  run bash "$SCRIPT"
  [ ! -e .github/workflows/release-demo.yml ]
  [ ! -e .github/release-demo.yml ]
  ! grep -q "label create no-demo" "$GH_LOG"
  GH_REPO_SECRETS="CLAUDE_CODE_OAUTH_TOKEN AGENT_WEBHOOK_SECRET RELEASE_DEMO_S3_ACCESS_KEY_ID RELEASE_DEMO_S3_SECRET_ACCESS_KEY RELEASE_DEMO_LOGIN_USERNAME AGENT_GH_APP_ID AGENT_GH_APP_PRIVATE_KEY" \
    GH_VARIABLES=AGENT_ORIGIN run bash "$SCRIPT" --release-demo=tag
  [ "$status" -eq 0 ]
  [[ "$output" == *"secret	RELEASE_DEMO_S3_ACCESS_KEY_ID / RELEASE_DEMO_S3_SECRET_ACCESS_KEY"* ]]
  [[ "$output" != *"todo	gh secret set RELEASE_DEMO_S3"* ]]
  [[ "$output" != *"agent App の AGENT_GH_APP_ID"* ]]
  [[ "$output" != *"RELEASE_DEMO_STORAGE_STATE を secrets"* ]]
}
