#!/usr/bin/env bash
set -euo pipefail

ORG_REPO="${OMNI_STOVE_GITHUB_REPO:-omni-stove/.github}"
REF=""
REVIEW=""
FIX=""
PROVIDER=""
AUTO_MERGE=""
ISSUE_WORKER=false
UNBLOCK=false
PROPOSER=false
INVESTIGATOR=false
RELEASE_DEMO=""
DEMO_ENVIRONMENT=""
RELEASE_WORKFLOW=""
TAG_PATTERN=""
FORCE=false
RULESET=false
LABELS=true

usage() {
	cat <<'USAGE'
usage: install.sh [options]

  初回は workflow を作り、2 回目以降は install.sh が作った workflow を最新の形に更新する。
  更新では with: の値と uses: の参照を既存から引き継ぎ、オプションで指定したものだけ変える。
  ci.yml で書き直すのは omni-stove/.github を呼ぶジョブ (precheck / checks / CI Gate) だけで、lint / test など
  リポジトリのジョブと on: などの冒頭には触らない。

  --review             Code Review (run-review: true) を有効にする
  --fix                lint / test の失敗とレビュー指摘の自動修正 (run-fix: true) を有効にし、skip-autofix / force-autofix ラベルを作る。
                       依頼で PR を直す fix-request.yml (workflow_dispatch) も入れる
  --provider <name>    レビューの provider (claude | codex)。既定: claude
  --auto-merge         CI Gate が通り approve した PR の自動マージ (run-merge: true) を有効にし、skip-automerge ラベルを作る。
                       以前の auto-merge.yml (approve を契機にマージ) があれば消してこれに移す
  --issue-worker       issue-worker.yml (Issue にラベルを付けるとエージェントが PR を作る) も入れ、prototype / implementation / security ラベルを作る (既にあれば指定しなくても更新する)
  --unblock            unblock.yml (Issue が閉じたら、それを待っていた sub-issue に Issue Worker のラベルを付ける) も入れる (既にあれば指定しなくても更新する)
  --proposer           proposer.yml (agent が dispatch すると、エージェントが改善提案を作って agent の webhook に返す) も入れ、proposal ラベルを作る (既にあれば指定しなくても更新する)
  --investigator       investigator.yml (agent が質問を dispatch すると、エージェントがコードを読んで答えを agent の webhook に返す) も入れる (既にあれば指定しなくても更新する)
  --release-demo=<型>  release-demo.yml (リリースごとに利用者向けの変更をまとめた動画の下書きを作り、agent の webhook に返す) と
                       設定の雛形 .github/release-demo.yml を入れ、no-demo ラベルを作る (既にあれば指定しなくても更新する)。
                       型はリリースのやり方: release (Release の公開) | deploy (本番の deployment の成功) |
                       workflow (release workflow の成功) | tag (タグの push)
  --environment <name> --release-demo=deploy で見る environment (既定: production)
  --release-workflow <name>  --release-demo=workflow で見る release workflow の名前 (必須)
  --tag-pattern <glob> --release-demo=tag で見るタグ (既定: *)
  --ruleset            既定ブランチに "ci / CI Gate" を必須チェックにする ruleset "CI Gate" を作る (同名があれば更新。gh と admin 権限が必要)
  --ref <ref>          omni-stove/.github の参照 (既定: 既存 workflow の参照、無ければ main)
  --force              既存の設定を引き継がず検出結果から書き直す (install.sh 以外が作ったファイルも上書きする)
  --no-labels          ラベルを作らない
  -h, --help           このヘルプ
USAGE
}

while [ $# -gt 0 ]; do
	case "$1" in
		--review) REVIEW=true; shift ;;
		--fix) FIX=true; shift ;;
		--provider) PROVIDER="${2:?--provider には claude か codex を指定する}"; shift 2 ;;
		--auto-merge) AUTO_MERGE=true; shift ;;
		--issue-worker) ISSUE_WORKER=true; shift ;;
		--unblock) UNBLOCK=true; shift ;;
		--proposer) PROPOSER=true; shift ;;
		--investigator) INVESTIGATOR=true; shift ;;
		--release-demo=*) RELEASE_DEMO="${1#*=}"; shift ;;
		--release-demo) RELEASE_DEMO="${2:?--release-demo には release / deploy / workflow / tag を指定する}"; shift 2 ;;
		--environment) DEMO_ENVIRONMENT="${2:?--environment には environment の名前を指定する}"; shift 2 ;;
		--release-workflow) RELEASE_WORKFLOW="${2:?--release-workflow には workflow の名前を指定する}"; shift 2 ;;
		--tag-pattern) TAG_PATTERN="${2:?--tag-pattern にはタグの glob を指定する}"; shift 2 ;;
		--ruleset) RULESET=true; shift ;;
		--ref) REF="${2:?--ref には参照を指定する}"; shift 2 ;;
		--force) FORCE=true; shift ;;
		--no-labels) LABELS=false; shift ;;
		-h | --help) usage; exit 0 ;;
		*) echo "install: unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
done

check_provider() {
	case "$1" in
		claude | codex) ;;
		*) echo "install: --provider は claude か codex (got: $1)" >&2; exit 2 ;;
	esac
}
[ -z "$PROVIDER" ] || check_provider "$PROVIDER"

say() { printf '%s\t%s\n' "$1" "$2"; }
todos=()
todo() { todos+=("$1"); }

root="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "install: git リポジトリの中で実行してください" >&2; exit 1; }
cd "$root"

GH_OK=false
REPO=""
VISIBILITY=""
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
	if REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)" && [ -n "$REPO" ]; then
		GH_OK=true
		VISIBILITY="$(gh repo view --json visibility -q .visibility 2>/dev/null || true)"
	fi
fi
[ "$GH_OK" = true ] && say gh "$REPO ($VISIBILITY)" || say gh "not available (ラベル / secrets 確認 / ruleset はスキップ)"

DEFAULT_BRANCH="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
if [ -z "$DEFAULT_BRANCH" ] && [ "$GH_OK" = true ]; then
	DEFAULT_BRANCH="$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name 2>/dev/null || true)"
fi
DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}"

is_ours() { grep -q "^    uses: ${ORG_REPO}/.github/workflows/" "$1" 2>/dev/null; }

# The path when the file exists and install.sh generated it, so its settings carry over; nothing otherwise.
existing_ours() {
	if [ "$FORCE" != true ] && [ -e "$1" ] && is_ours "$1"; then echo "$1"; fi
}

# The first match only: ci.yml calls two workflows, and head closing the pipe early would fail the run under pipefail.
existing_ref() { awk -v prefix="    uses: ${ORG_REPO}/.github/workflows/" 'index($0, prefix) == 1 && /@/ { sub(/^[^@]*@/, ""); print; exit }' "$1"; }

# What a generated workflow writes after "key:" in its with: block, as written; fails when the key is absent.
with_value() {
	awk -v key="$2" '
		/^    with:[[:space:]]*$/ { inw = 1; next }
		inw && /^    [^[:space:]]/ { inw = 0 }
		inw && index($0, "      " key ":") == 1 { sub("^      " key ":[[:space:]]*", ""); print; found = 1; exit }
		END { exit found ? 0 : 1 }' "$1"
}

# with: entries of a generated workflow whose keys are not in the space-separated list (and match the regex when one
# is given), e.g. a review-instructions the repo added, with the comment lines above them and multi-line values.
with_extra() {
	awk -v known=" $2 " -v include="${3:-}" '
		/^    with:[[:space:]]*$/ { inw = 1; next }
		inw && /^    [^[:space:]]/ { inw = 0 }
		!inw { next }
		/^      #/ { pending = pending $0 "\n"; next }
		match($0, /^      [A-Za-z0-9_-]+:/) {
			key = substr($0, 7, RLENGTH - 7)
			keep = index(known, " " key " ") == 0 && (include == "" || key ~ include)
			if (keep) printf "%s%s\n", pending, $0
			pending = ""
			next
		}
		/^       / { if (keep) print; next }
		{ pending = "" }' "$1"
}

# The comment lines a generated workflow writes just above "key:" in its with: block.
with_comment() {
	[ -n "$1" ] || return 0
	awk -v key="$2" '
		/^    with:[[:space:]]*$/ { inw = 1; next }
		inw && /^    [^[:space:]]/ { inw = 0 }
		!inw { next }
		/^      #/ { pending = pending $0 "\n"; next }
		index($0, "      " key ":") == 1 { printf "%s", pending; exit }
		{ pending = "" }' "$1"
}

# The value to write for a with: key: the existing file's, else the default.
pick() {
	local v=""
	[ -z "$1" ] || v="$(with_value "$1" "$2" || true)"
	printf '%s' "${v:-$3}"
}

# The bare value of a with: entry, without quotes or a trailing comment.
scalar() {
	local s="${1%%#*}"
	s="${s%"${s##*[![:space:]]}"}"
	s="${s#[\"\']}"
	s="${s%[\"\']}"
	printf '%s' "$s"
}

# The with: block from key=value arguments (an empty value drops the key), then the existing file's other keys as
# written (only those matching the regex when one is given), each with the comment lines above it.
with_block() {
	local file="$1" include="$2" keys="" arg
	shift 2
	for arg in "$@"; do
		keys="$keys ${arg%%=*}"
		[ -n "${arg#*=}" ] || continue
		with_comment "$file" "${arg%%=*}"
		printf '      %s: %s\n' "${arg%%=*}" "${arg#*=}"
	done
	[ -z "$file" ] || with_extra "$file" "$keys" "$include"
}

# Splits a workflow into dir/header (up to "jobs:"), dir/order (the job names in order), dir/jobs/<name> (the job's
# lines) and dir/lead/<name> (the comment and blank lines just above the job).
split_jobs() {
	mkdir -p "$2/jobs" "$2/lead"
	: > "$2/header"
	: > "$2/order"
	awk -v dir="$2" '
		!injobs { print > (dir "/header"); if ($0 ~ /^jobs:[[:space:]]*$/) injobs = 1; next }
		/^  [A-Za-z0-9_-]+:[[:space:]]*$/ {
			name = $0
			sub(/^  /, "", name)
			sub(/:.*/, "", name)
			print name >> (dir "/order")
			printf "%s", pending > (dir "/lead/" name)
			pending = ""
			cur = dir "/jobs/" name
			print > cur
			next
		}
		/^[[:space:]]*$/ || /^#/ || /^ #/ || /^  #/ { pending = pending $0 "\n"; next }
		cur != "" { printf "%s%s\n", pending, $0 > cur; pending = "" }
		END { if (cur != "" && pending != "") printf "%s", pending > cur }' "$1"
}

EXISTING_CI="$(existing_ours .github/workflows/ci.yml)"
# ci.yml splits its with: values between the job calling ci.yml (checks) and the one calling ci-gate.yml (CI Gate), so
# they are read per job. A ci.yml of the oldest form, one job calling ci.yml that ran lint / test / gate itself, is
# read as LEGACY_CI and moved to the current form. A ci.yml whose checks job still ran the precheck (no job calls
# precheck.yml) gets a precheck job, and its jobs' needs on checks move to it.
CI_SPLIT="$(mktemp -d)"
trap 'rm -rf "$CI_SPLIT"' EXIT
PRECHECK_JOB=precheck
CHECKS_JOB=checks
GATE_JOB=ci
PRECHECK_SRC=""
CHECKS_SRC=""
GATE_SRC=""
LEGACY_CI=""
if [ -n "$EXISTING_CI" ]; then
	split_jobs "$EXISTING_CI" "$CI_SPLIT"
	while IFS= read -r job; do
		if grep -q "^    uses: ${ORG_REPO}/.github/workflows/precheck.yml@" "$CI_SPLIT/jobs/$job"; then
			PRECHECK_JOB="$job"
			PRECHECK_SRC="$CI_SPLIT/jobs/$job"
		elif grep -q "^    uses: ${ORG_REPO}/.github/workflows/ci.yml@" "$CI_SPLIT/jobs/$job"; then
			CHECKS_JOB="$job"
			CHECKS_SRC="$CI_SPLIT/jobs/$job"
		elif grep -q "^    uses: ${ORG_REPO}/.github/workflows/ci-gate.yml@" "$CI_SPLIT/jobs/$job"; then
			GATE_JOB="$job"
			GATE_SRC="$CI_SPLIT/jobs/$job"
		fi
	done < "$CI_SPLIT/order"
	if [ -n "$CHECKS_SRC" ] && [ -z "$GATE_SRC" ]; then
		# The CI Gate job takes over the job name, which the required check "<job> / CI Gate" is named after.
		LEGACY_CI="$CHECKS_SRC"
		GATE_SRC="$CHECKS_SRC"
		GATE_JOB="$CHECKS_JOB"
		CHECKS_JOB=checks
	fi
fi
EXISTING_HOTFIX="$(existing_ours .github/workflows/hotfix-revert-approve.yml)"
EXISTING_AUTO_MERGE="$(existing_ours .github/workflows/auto-merge.yml)"
EXISTING_ISSUE_WORKER="$(existing_ours .github/workflows/issue-worker.yml)"
[ -z "$EXISTING_AUTO_MERGE" ] || AUTO_MERGE=true
EXISTING_UNBLOCK="$(existing_ours .github/workflows/unblock.yml)"
EXISTING_FIX_REQUEST="$(existing_ours .github/workflows/fix-request.yml)"
EXISTING_PROPOSER="$(existing_ours .github/workflows/proposer.yml)"
EXISTING_INVESTIGATOR="$(existing_ours .github/workflows/investigator.yml)"
EXISTING_RELEASE_DEMO="$(existing_ours .github/workflows/release-demo.yml)"
[ ! -e .github/workflows/issue-worker.yml ] || ISSUE_WORKER=true
[ ! -e .github/workflows/unblock.yml ] || UNBLOCK=true
[ ! -e .github/workflows/proposer.yml ] || PROPOSER=true
[ ! -e .github/workflows/investigator.yml ] || INVESTIGATOR=true
[ -n "$RELEASE_DEMO" ] || RELEASE_DEMO="$(scalar "$(pick "$EXISTING_RELEASE_DEMO" trigger "")")"
case "$RELEASE_DEMO" in
	"" | release | deploy | workflow | tag) ;;
	*) echo "install: --release-demo は release / deploy / workflow / tag (got: $RELEASE_DEMO)" >&2; exit 2 ;;
esac
if [ -n "$RELEASE_DEMO" ]; then
	[ -n "$DEMO_ENVIRONMENT" ] || DEMO_ENVIRONMENT="$(scalar "$(pick "$EXISTING_RELEASE_DEMO" environment production)")"
	[ -n "$RELEASE_WORKFLOW" ] || RELEASE_WORKFLOW="$(scalar "$(pick "$EXISTING_RELEASE_DEMO" release-workflow "")")"
	[ -n "$TAG_PATTERN" ] || TAG_PATTERN="$(scalar "$(pick "$EXISTING_RELEASE_DEMO" tag-pattern "*")")"
	if [ "$RELEASE_DEMO" = workflow ] && [ -z "$RELEASE_WORKFLOW" ]; then
		echo "install: --release-demo=workflow には --release-workflow <name> (組織の release workflow の名前) が要る" >&2
		exit 2
	fi
fi

if [ -z "$REF" ]; then
	for f in "$EXISTING_CI" "$EXISTING_HOTFIX" "$EXISTING_AUTO_MERGE" "$EXISTING_ISSUE_WORKER" "$EXISTING_UNBLOCK" "$EXISTING_FIX_REQUEST" "$EXISTING_PROPOSER" "$EXISTING_INVESTIGATOR" "$EXISTING_RELEASE_DEMO"; do
		[ -n "$f" ] || continue
		REF="$(existing_ref "$f")"
		[ -z "$REF" ] || break
	done
fi
REF="${REF:-main}"
if [ -n "$LEGACY_CI" ]; then
	say update "$EXISTING_CI を precheck / checks / lint / test / CI Gate の形に移す。with: と参照 (@$REF) は引き継ぐ (--force で検出し直す)"
elif [ -n "$EXISTING_CI" ]; then
	say update "$EXISTING_CI の precheck / checks / CI Gate の with: と参照 (@$REF) を引き継ぎ、他のジョブは触らない (--force で検出し直す)"
fi

[ -n "$REVIEW" ] || REVIEW="$(scalar "$(pick "$CHECKS_SRC" run-review false)")"
[ -n "$FIX" ] || FIX="$(scalar "$(pick "$GATE_SRC" run-fix false)")"
[ -n "$AUTO_MERGE" ] || AUTO_MERGE="$(scalar "$(pick "$GATE_SRC" run-merge false)")"
[ -n "$PROVIDER" ] || PROVIDER="$(scalar "$(pick "$CHECKS_SRC" review-provider "")")"
[ -n "$PROVIDER" ] || PROVIDER="$(scalar "$(pick "$EXISTING_ISSUE_WORKER" provider claude)")"
check_provider "$PROVIDER"

node_version() {
	local v=""
	for f in mise.toml .mise.toml .mise/config.toml; do
		[ -f "$f" ] || continue
		v="$(sed -n -E 's/^[[:space:]]*node[[:space:]]*=[[:space:]]*(\{[^}]*version[[:space:]]*=[[:space:]]*)?"v?([0-9]+)[^"]*".*/\2/p' "$f" | head -n1)"
		[ -n "$v" ] && { echo "$v"; return; }
	done
	for f in .node-version .nvmrc; do
		[ -f "$f" ] || continue
		v="$(head -n1 "$f" | tr -d '[:space:]' | sed 's/^v//' | cut -d. -f1)"
		[[ "$v" =~ ^[0-9]+$ ]] && { echo "$v"; return; }
	done
	echo 24
}
NODE_VERSION_VALUE="$(pick "$GATE_SRC" node-version "")"
[ -n "$NODE_VERSION_VALUE" ] || NODE_VERSION_VALUE="\"$(node_version)\""
NODE_VERSION="$(scalar "$NODE_VERSION_VALUE")"

has_script() {
	[ -f package.json ] || return 1
	if command -v jq >/dev/null 2>&1; then
		jq -e --arg n "$1" '.scripts[$n] != null' package.json >/dev/null 2>&1
	else
		grep -Eq "^[[:space:]]*\"$1\"[[:space:]]*:" package.json
	fi
}

[ -f package.json ] || todo "package.json が無い。ci.yml の lint / test ジョブのコマンドを手で直す"
[ -f pnpm-lock.yaml ] || todo "pnpm-lock.yaml が無い。ci.yml は pnpm 前提 (setup-pnpm-node) なので pnpm に揃えるか workflow を書き換える"

skip_command() { printf "'echo \"skip: no %s script\"'" "$1"; }

# The command a job generated from the previous ci.yml form runs: its <name>-command unless that is the skip
# placeholder, which is detected again so that adding the script and re-running install.sh turns it into the real
# command. A test-command switched off by run-test: false is detected again too.
command_value() {
	local v=""
	if [ "$1" != test ] || [ "$(scalar "$(pick "$LEGACY_CI" run-test true)")" = true ]; then
		v="$(pick "$LEGACY_CI" "$1-command" "")"
	fi
	if [ -n "$v" ] && [ "$v" != "$(skip_command "$1")" ]; then
		printf '%s' "$v"
	elif has_script "$1"; then
		printf "'pnpm %s'" "$1"
	else
		skip_command "$1"
	fi
}
LINT_COMMAND="$(command_value lint)"
TYPECHECK_COMMAND="$(command_value typecheck)"
TEST_COMMAND="$(command_value test)"

say detect "default-branch=$DEFAULT_BRANCH node=$NODE_VERSION lint=$LINT_COMMAND typecheck=$TYPECHECK_COMMAND test=$TEST_COMMAND"

if [ -n "$LEGACY_CI" ]; then
	for key in test-jobs install-filter run-lint; do
		! with_value "$LEGACY_CI" "$key" >/dev/null || todo "以前の ci.yml の $key は新しい形に無い。lint / test ジョブに手で移す"
	done
fi

ALLOWED_BOTS="$(pick "$CHECKS_SRC" review-allowed-bots "")"
if [ -z "$ALLOWED_BOTS" ] && [ "$VISIBILITY" = "PUBLIC" ]; then
	ALLOWED_BOTS='""  # 公開リポジトリでは外部 App の PR でもレビューが起動してしまうため'
fi

WORKER_ALLOWED_BOTS="$(pick "$EXISTING_ISSUE_WORKER" allowed-bots "")"
if [ -z "$WORKER_ALLOWED_BOTS" ] && [ "$VISIBILITY" = "PUBLIC" ]; then
	WORKER_ALLOWED_BOTS='""  # 公開リポジトリでは外部 App が付けたラベルでも起動してしまうため'
fi
FIX_PROVIDER=""
[ "$FIX" != true ] || FIX_PROVIDER="$(pick "$GATE_SRC" fix-provider "\"${PROVIDER}\"")"

# regen-command (the agent's regeneration) gave way to regen-diff in the CI jobs, which have the tools to regenerate.
# Its value is dropped on rewrite, so a command that did more than the lockfile is asked to move into a CI job.
for src in "$EXISTING_ISSUE_WORKER" "$GATE_SRC"; do
	v="$(pick "$src" regen-command "")"
	case "$v" in
		"" | *"pnpm install --lockfile-only --no-frozen-lockfile"[\'\"]) ;;
		*) todo "regen-command ($v) は使われなくなった。生成のコマンドを、生成に要るツールのある CI のジョブ (lint など) に移し、その直後に ${ORG_REPO}/actions/regen-diff を足す: https://github.com/${ORG_REPO}#lockfile--生成物の作り直し" ;;
	esac
done
# The fix job reads the failed jobs' logs.
CI_ACTIONS_PERMISSION=""
[ "$FIX" != true ] || CI_ACTIONS_PERMISSION=$'\n      actions: read'

write_file() {
	local path="$1" content verb=created
	content="$(cat)"
	if [ -e "$path" ]; then
		if [ "$FORCE" = true ]; then
			verb=overwritten
		elif is_ours "$path"; then
			[ "$content" != "$(cat "$path")" ] || { say unchanged "$path"; return 0; }
			verb=updated
		else
			say kept "$path (install.sh が作ったものではない。--force で上書き)"
			return 0
		fi
	fi
	mkdir -p "$(dirname "$path")"
	printf '%s\n' "$content" > "$path"
	say "$verb" "$path"
}

# The note on mise sits inside the precheck job, which every run rewrites, so that it also reaches a ci.yml whose
# lint / test jobs were written before the note and are kept as written. A comment above a job would be read back
# as that job's lead and written twice.
precheck_job() {
	cat <<EOF
  ${PRECHECK_JOB}:
    # このファイルのジョブ (lint / test など) では mise を呼ばない。runner に mise は入れないので、コマンドは
    # mise run <task> ではなく、その task の run の中身 (pnpm lint など) を書く。
    uses: ${ORG_REPO}/.github/workflows/precheck.yml@${REF}
    permissions:
      contents: read
      checks: read
      pull-requests: read
EOF
}

checks_job() {
	cat <<EOF
  ${CHECKS_JOB}:
    needs: ${PRECHECK_JOB}
    if: needs.${PRECHECK_JOB}.outputs.review == 'true'
    uses: ${ORG_REPO}/.github/workflows/ci.yml@${REF}
    permissions:
      contents: read
      pull-requests: write
      issues: write
      id-token: write
    with:
$(with_block "$CHECKS_SRC" '^review-' \
	"run-review=${REVIEW}" \
	"review-provider=\"${PROVIDER}\"" \
	"review-allowed-bots=${ALLOWED_BOTS}")
    secrets: inherit
EOF
}

# The CI Gate job, waiting for the space-separated jobs in $1.
gate_job() {
	# node-version and regen-command are listed empty so that the values an earlier install.sh wrote are dropped:
	# ci-gate.yml no longer uses them.
	cat <<EOF
  ${GATE_JOB}:
    needs: [${1// /, }]
    if: always()
    uses: ${ORG_REPO}/.github/workflows/ci-gate.yml@${REF}
    permissions:
      contents: read
      pull-requests: write
      issues: write
      id-token: write${CI_ACTIONS_PERMISSION}
    with:
$(with_block "$GATE_SRC" '^(fix|merge)-' \
	"results=\${{ toJSON(needs) }}" \
	"conflicted=\${{ needs.${PRECHECK_JOB}.outputs.conflicted }}" \
	"review-comments=\${{ needs.${CHECKS_JOB}.outputs.review-comments }}" \
	"review-result=\${{ needs.${CHECKS_JOB}.outputs.review-result }}" \
	"finalize=$([ "$REVIEW" = true ] || echo false)" \
	"run-fix=$([ "$FIX" = true ] && echo true)" \
	"run-merge=$([ "$AUTO_MERGE" = true ] && echo true)" \
	"fix-provider=${FIX_PROVIDER}" \
	"regen-command=" \
	"node-version=")
    secrets: inherit
EOF
}

# A pnpm job of the repo named $1 with a timeout of $2 minutes, then a step per name and command pair in the rest.
# The lint job of a pnpm repo installs without the frozen lockfile and hands the regenerated lockfile to CI Gate.
# lint_job / test_job write the repo's lint / test jobs only when ci.yml is created or moved from the oldest form.
repo_step_job() {
	cat <<EOF
  ${1}:
    needs: ${PRECHECK_JOB}
    if: needs.${PRECHECK_JOB}.outputs.proceed == 'true'
    runs-on: ubuntu-latest
    timeout-minutes: ${2}
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v6

      - name: Setup pnpm & Node.js
        uses: ${ORG_REPO}/actions/setup-pnpm-node@${REF}
        with:
          node-version: ${NODE_VERSION_VALUE}
EOF
	if [ "$1" = lint ] && [ -f pnpm-lock.yaml ]; then
		cat <<EOF
          frozen-lockfile: false

      - name: Hand the regenerated lockfile to CI Gate
        uses: ${ORG_REPO}/actions/regen-diff@${REF}
        with:
          pathspec: pnpm-lock.yaml
EOF
	fi
	shift 2
	while [ $# -gt 0 ]; do
		printf '\n      - name: %s\n        run: %s\n' "$1" "$2"
		shift 2
	done
}
lint_job() { repo_step_job lint 15 Lint "$LINT_COMMAND" "Type check" "$TYPECHECK_COMMAND"; }
test_job() { repo_step_job test 30 Test "$TEST_COMMAND"; }

# A job of the repo as written, except that a skip placeholder whose script now exists becomes the real command,
# and that a dependency on the checks job for its proceed output moves to the precheck job.
repo_job() {
	local script content placeholder command
	content="$(cat "$1")"
	for script in lint typecheck test; do
		has_script "$script" || continue
		placeholder="run: $(skip_command "$script")"
		command="run: 'pnpm ${script}'"
		content="${content//"$placeholder"/$command}"
	done
	if [ -z "$PRECHECK_SRC" ] && [ -n "$CHECKS_SRC" ]; then
		placeholder="needs.${CHECKS_JOB}.outputs.proceed"
		command="needs.${PRECHECK_JOB}.outputs.proceed"
		content="${content//"$placeholder"/$command}"
		content="$(printf '%s\n' "$content" | sed "s/^    needs: ${CHECKS_JOB}\$/    needs: ${PRECHECK_JOB}/")"
	fi
	printf '%s\n' "$content"
}

ci_workflow() {
	local job lead i needs=""
	local -a kinds=() names=() leads=()
	ci_job() { kinds+=("$1"); names+=("$2"); leads+=("${3:-}"); }
	if [ -z "$EXISTING_CI" ]; then
		ci_job precheck "$PRECHECK_JOB"
		ci_job checks "$CHECKS_JOB"
		ci_job lint lint
		ci_job test test
		ci_job gate "$GATE_JOB"
	else
		while IFS= read -r job; do
			lead="$(sed '/^[[:space:]]*$/d' "$CI_SPLIT/lead/$job")"
			if [ "$job" = "$GATE_JOB" ] && [ -n "$LEGACY_CI" ]; then
				ci_job precheck "$PRECHECK_JOB" "$lead"
				ci_job checks "$CHECKS_JOB"
				ci_job lint lint
				ci_job test test
				ci_job gate "$GATE_JOB"
			elif [ "$job" = "$GATE_JOB" ]; then
				ci_job gate "$job" "$lead"
			elif [ "$job" = "$CHECKS_JOB" ] && [ -z "$PRECHECK_SRC" ]; then
				ci_job precheck "$PRECHECK_JOB" "$lead"
				ci_job checks "$job"
			elif [ "$job" = "$CHECKS_JOB" ]; then
				ci_job checks "$job" "$lead"
			elif [ "$job" = "$PRECHECK_JOB" ] && [ -n "$PRECHECK_SRC" ]; then
				ci_job precheck "$job" "$lead"
			else
				ci_job repo "$job" "$lead"
			fi
		done < "$CI_SPLIT/order"
	fi
	for i in "${!names[@]}"; do
		[ "${kinds[$i]}" = gate ] || needs="$needs ${names[$i]}"
	done

	if [ -z "$EXISTING_CI" ]; then
		cat <<EOF
name: CI

on:
  push:
    branches: [${DEFAULT_BRANCH}]
  pull_request:

concurrency:
  group: ci-\${{ github.event.pull_request.number || github.ref }}
  cancel-in-progress: true

jobs:
EOF
	else
		cat "$CI_SPLIT/header"
	fi
	for i in "${!names[@]}"; do
		[ "$i" -eq 0 ] || echo
		[ -z "${leads[$i]}" ] || printf '%s\n' "${leads[$i]}"
		case "${kinds[$i]}" in
			precheck) precheck_job ;;
			checks) checks_job ;;
			lint) lint_job ;;
			test) test_job ;;
			gate) gate_job "${needs# }" ;;
			repo) repo_job "$CI_SPLIT/jobs/${names[$i]}" ;;
		esac
	done
}

CI_CONTENT="$(ci_workflow)"
printf '%s\n' "$CI_CONTENT" | write_file .github/workflows/ci.yml
for script in lint typecheck test; do
	[[ "$CI_CONTENT" != *"run: $(skip_command "$script")"* ]] \
		|| todo "package.json に $script script が無い。追加して install.sh を再実行する (ci.yml の run: $(skip_command "$script") が pnpm $script になる)"
done
# A lint job written before regen-diff is the repo's own and is not rewritten, so it keeps installing frozen.
if [ -f pnpm-lock.yaml ] && [[ "$CI_CONTENT" != *"/actions/regen-diff@"* ]]; then
	todo "ci.yml の lint ジョブの Setup pnpm & Node.js に frozen-lockfile: false を足し、その直後に ${ORG_REPO}/actions/regen-diff@${REF} (pathspec: pnpm-lock.yaml) を足す (無いと lockfile の不一致が作り直されず lint で落ちる)"
fi

write_file .github/workflows/hotfix-revert-approve.yml <<EOF
name: Hotfix/Revert Approve

on:
  pull_request:
    types: [labeled, opened, reopened]

jobs:
  approve:
    uses: ${ORG_REPO}/.github/workflows/hotfix-revert-approve.yml@${REF}
    permissions:
      contents: read
      actions: write
      pull-requests: write
    with:
$(with_block "$EXISTING_HOTFIX" "" 'ci-workflow="ci.yml"')
    secrets: inherit
EOF

# The CI Gate's run-merge took over, and leaving the old workflow would merge on any approval, CI Gate or not.
if [ -n "$EXISTING_AUTO_MERGE" ]; then
	rm "$EXISTING_AUTO_MERGE"
	say removed "$EXISTING_AUTO_MERGE (ci.yml の CI Gate の run-merge に移した)"
fi

if [ "$ISSUE_WORKER" = true ]; then
	write_file .github/workflows/issue-worker.yml <<EOF
name: Issue Worker

on:
  issues:
    types: [labeled]

jobs:
  work:
    uses: ${ORG_REPO}/.github/workflows/issue-worker.yml@${REF}
    permissions:
      contents: write
      pull-requests: write
      issues: write
      id-token: write
    with:
$(with_block "$EXISTING_ISSUE_WORKER" "" \
	"provider=\"${PROVIDER}\"" \
	"regen-command=" \
	"allowed-bots=${WORKER_ALLOWED_BOTS}")
    secrets: inherit
EOF
fi

if [ "$UNBLOCK" = true ]; then
	write_file .github/workflows/unblock.yml <<EOF
name: Unblock

on:
  issues:
    types: [closed]
  workflow_dispatch:
    inputs:
      parents:
        description: 見る親 Issue の番号 (空白かカンマ区切り)。空なら open な sub-issue を持つすべての親
        type: string
        default: ""

jobs:
  unblock:
    uses: ${ORG_REPO}/.github/workflows/unblock.yml@${REF}
    permissions:
      issues: read
    secrets: inherit
EOF
	# Unblock labels as the agent App, and the worker skips a label from a bot or user it does not list.
	if grep -q '^      allowed-bots: ""\|^      allowed-users:' .github/workflows/issue-worker.yml 2>/dev/null; then
		todo "issue-worker.yml の allowed-bots と allowed-users (指定していれば) に agent App の bot login (<app-slug>[bot]) を足す (無いと Unblock が付けたラベルで Issue Worker が起動しない)"
	fi
fi

if [ "$FIX" = true ]; then
	write_file .github/workflows/fix-request.yml <<EOF
name: Fix Request
run-name: fix-request #\${{ inputs.pr-number }}

on:
  workflow_dispatch:
    inputs:
      pr-number:
        description: 直す PR の番号
        type: string
        required: true
      request:
        description: 何を直すか
        type: string
        required: true

jobs:
  fix:
    uses: ${ORG_REPO}/.github/workflows/fix-request.yml@${REF}
    permissions:
      contents: read
      actions: read
      pull-requests: write
      issues: write
      id-token: write
    with:
$(with_block "$EXISTING_FIX_REQUEST" "" \
	'pr-number=${{ inputs.pr-number }}' \
	'request=${{ inputs.request }}' \
	"provider=\"${PROVIDER}\"")
    secrets: inherit
EOF
fi

if [ "$PROPOSER" = true ]; then
	# Unlike the label-triggered callers, a public repo keeps bots allowed: only a writer can dispatch, and the agent
	# dispatches as its App.
	write_file .github/workflows/proposer.yml <<EOF
name: Proposer

on:
  workflow_dispatch:

jobs:
  propose:
    uses: ${ORG_REPO}/.github/workflows/proposer.yml@${REF}
    permissions:
      contents: read
      issues: read
    with:
$(with_block "$EXISTING_PROPOSER" "" \
	'webhook-url=${{ vars.AGENT_ORIGIN }}/webhooks/proposals' \
	"provider=\"${PROVIDER}\"" \
	"allowed-bots=$(pick "$EXISTING_PROPOSER" allowed-bots "")")
    secrets: inherit
EOF
fi

if [ "$INVESTIGATOR" = true ]; then
	write_file .github/workflows/investigator.yml <<EOF
name: Investigator

on:
  workflow_dispatch:
    inputs:
      question:
        description: 質問 (Actions のログに残るので、顧客の名前や連絡先を入れない)
        type: string
        required: true
      investigation-id:
        description: 質問の id。agent の webhook にそのまま返す
        type: string
        required: true

jobs:
  investigate:
    uses: ${ORG_REPO}/.github/workflows/investigator.yml@${REF}
    permissions:
      contents: read
    with:
$(with_block "$EXISTING_INVESTIGATOR" "" \
	'question=${{ inputs.question }}' \
	'investigation-id=${{ inputs.investigation-id }}' \
	'webhook-url=${{ vars.AGENT_ORIGIN }}/webhooks/investigations' \
	"provider=\"${PROVIDER}\"")
    secrets: inherit
EOF
fi

if [ -n "$RELEASE_DEMO" ]; then
	case "$RELEASE_DEMO" in
		release)
			demo_on=$'  release:\n    types: [published]'
			demo_if="github.event_name == 'workflow_dispatch' || !github.event.release.prerelease" ;;
		deploy)
			demo_on='  deployment_status:'
			demo_if="github.event_name == 'workflow_dispatch' || (github.event.deployment_status.state == 'success' && github.event.deployment.environment == '${DEMO_ENVIRONMENT}')" ;;
		workflow)
			demo_on="$(printf '  workflow_run:\n    workflows: ["%s"]\n    types: [completed]' "$RELEASE_WORKFLOW")"
			demo_if="github.event_name == 'workflow_dispatch' || github.event.workflow_run.conclusion == 'success'" ;;
		tag)
			demo_on="$(printf '  push:\n    tags: ["%s"]' "$TAG_PATTERN")"
			demo_if="" ;;
	esac
	demo_if_line=""
	[ -z "$demo_if" ] || demo_if_line="    if: ${demo_if}"$'\n'
	[ "$RELEASE_DEMO" = deploy ] && demo_environment="\"${DEMO_ENVIRONMENT}\"" || demo_environment=""
	[ "$RELEASE_DEMO" = workflow ] && demo_workflow="\"${RELEASE_WORKFLOW}\"" || demo_workflow=""
	[ "$RELEASE_DEMO" = tag ] && demo_tags="\"${TAG_PATTERN}\"" || demo_tags=""
	write_file .github/workflows/release-demo.yml <<EOF
name: Release Demo

on:
${demo_on}
  workflow_dispatch:
    inputs:
      mode:
        description: draft (動画の下書きを作る) / publish (下書きを公開する) / discard (下書きを消す)
        type: choice
        options: [draft, publish, discard]
        default: draft
      base:
        description: draft で、前回の位置 (空なら前回のリリース)
        type: string
        default: ""
      head:
        description: draft で、今回の位置 (空なら最新のリリース)
        type: string
        default: ""
      draft_id:
        description: publish / discard する下書き、または作り直す前の下書きの id
        type: string
        default: ""
      instructions:
        description: draft で、作り直しの指示
        type: string
        default: ""

jobs:
  demo:
${demo_if_line}    uses: ${ORG_REPO}/.github/workflows/release-demo.yml@${REF}
    permissions:
      contents: read
      pull-requests: read
      deployments: read
      actions: read
    with:
$(with_block "$EXISTING_RELEASE_DEMO" "" \
	"trigger=${RELEASE_DEMO}" \
	"mode=\${{ inputs.mode || 'draft' }}" \
	"base=\${{ inputs.base }}" \
	"head=\${{ inputs.head }}" \
	"draft-id=\${{ inputs.draft_id }}" \
	"instructions=\${{ inputs.instructions }}" \
	'webhook-url=${{ vars.AGENT_ORIGIN }}/webhooks/release-demos' \
	"environment=${demo_environment}" \
	"release-workflow=${demo_workflow}" \
	"tag-pattern=${demo_tags}" \
	"provider=\"${PROVIDER}\"" \
	"allowed-bots=$(pick "$EXISTING_RELEASE_DEMO" allowed-bots "")")
    secrets: inherit
EOF
	if [ -e .github/release-demo.yml ]; then
		say kept ".github/release-demo.yml (設定は上書きしない)"
	else
		mkdir -p .github
		cat > .github/release-demo.yml <<'EOF'
# リリースのデモ動画の設定。omni-stove/.github の release-demo.yml (reusable workflow) が読む。

# 置き場のパス <product>/<version>/ の先頭。英数字と . _ - で書く。空ならこの repo の名前
product: ""

# 撮影する、利用者が触る画面を持つ repo と、撮影する環境 (本番か staging) の URL。repo を空にするとこの repo。
# login を書くと、secrets の RELEASE_DEMO_LOGIN_USERNAME / RELEASE_DEMO_LOGIN_PASSWORD でログインしてから撮る
# (Playwright の storageState の JSON を secrets の RELEASE_DEMO_STORAGE_STATE に置けば、ログインせずにそれを使う)。
surface:
  - repo: ""
    url: https://staging.example.com
    # login:
    #   url: https://staging.example.com/login
    #   username: "input[name=email]"
    #   password: "input[name=password]"
    #   submit: "button[type=submit]"

# 撮影しない repo (バックエンドなど)。同じ期間に merge した PR を台本の材料にだけ使う。例: [omni-stove/api]
sources: []

# 見る人と、字幕の言語
audience:
  who: ""
  language: ja

# 見た目。logo は URL か repo のパス。intro / outro は最初と最後のカードの文言 (空なら言語の既定)
look:
  logo: ""
  color: "#2563eb"
  intro: ""
  outro: ""

# 載せない PR。labels のどれかが付いた PR と、paths に合うファイルだけを変えた PR を外す (** は階層をまたぐ)
exclude:
  labels: [no-demo]
  paths: []

capture:
  viewport: { width: 1280, height: 720 }

# 組み立て。html だけに対応する (remotion は未対応。従業員 4 人以上の組織は Remotion の Company License が要る)
render:
  engine: html

# 置き場。kind は r2 か s3 (stream は未対応)。認証情報は secrets の
# RELEASE_DEMO_S3_ACCESS_KEY_ID / RELEASE_DEMO_S3_SECRET_ACCESS_KEY に置く。
# public_url はバケットを公開している URL (R2 なら custom domain か r2.dev)。下書きは推測できないパスに置くので、
# バケットの一覧は公開しない。
storage:
  kind: r2
  bucket: ""
  endpoint: ""  # r2: https://<account_id>.r2.cloudflarestorage.com。s3 では空
  region: auto  # s3 ではバケットのリージョン
  public_url: ""
EOF
		say created ".github/release-demo.yml"
		todo ".github/release-demo.yml に product / surface / sources / storage を書く"
	fi
fi

create_label() {
	gh label create "$1" --color "$2" --description "$3" --force >/dev/null 2>&1 && say label "$1" || say warning "ラベル $1 を作れなかった"
}

if [ "$LABELS" = true ]; then
	if [ "$GH_OK" = true ]; then
		create_label hotfix b60205 "緊急避難口: CI を止めて approve する"
		create_label revert 5319e7 "緊急避難口: CI を止めて approve する"
		if [ "$FIX" = true ]; then
			create_label skip-autofix c5def5 "この PR ではレビュー指摘を自動修正しない (lint / test の修正は続ける)"
			create_label force-autofix c5def5 "オプトアウトしていてもこの PR はレビュー指摘を自動修正する"
		fi
		[ "$AUTO_MERGE" != true ] || create_label skip-automerge c5def5 "CI Gate が通ってもこの PR は自動マージしない"
		if [ "$ISSUE_WORKER" = true ]; then
			create_label prototype fbca04 "Issue Worker: モックで良い試作を draft PR にする"
			create_label implementation 0e8a16 "Issue Worker: 本実装の PR を作る"
			create_label security e11d21 "Issue Worker: 指摘箇所だけ直す修正 PR を作る"
		fi
		[ "$PROPOSER" != true ] || create_label proposal d4c5f9 "Proposer: agent が立てた改善提案"
		[ -z "$RELEASE_DEMO" ] || create_label no-demo c5def5 "Release Demo: リリースの動画に載せない"
	else
		todo "gh auth login してから: gh label create hotfix --color b60205 && gh label create revert --color 5319e7"
		[ "$ISSUE_WORKER" != true ] || todo "gh auth login してから: gh label create prototype --color fbca04 && gh label create implementation --color 0e8a16 && gh label create security --color e11d21"
		[ "$PROPOSER" != true ] || todo "gh auth login してから: gh label create proposal --color d4c5f9"
		[ -z "$RELEASE_DEMO" ] || todo "gh auth login してから: gh label create no-demo --color c5def5"
	fi
fi

if [ "$GH_OK" = true ]; then
	owner="${REPO%%/*}"
	secrets="$( { gh secret list --json name -q '.[].name' 2>/dev/null; gh secret list --org "$owner" --json name -q '.[].name' 2>/dev/null; } | sort -u || true)"
	has_secret() { printf '%s\n' "$secrets" | grep -qx "$1"; }
	if [ "$REVIEW" = true ] || [ "$ISSUE_WORKER" = true ] || [ "$FIX" = true ] || [ "$PROPOSER" = true ] || [ "$INVESTIGATOR" = true ] || [ -n "$RELEASE_DEMO" ]; then
		if [ "$PROVIDER" = codex ]; then
			has_secret OPENAI_API_KEY && say secret "OPENAI_API_KEY" || todo "gh secret set OPENAI_API_KEY (organization secret でもよい)"
		else
			{ has_secret CLAUDE_CODE_OAUTH_TOKEN || has_secret ANTHROPIC_API_KEY; } && say secret "CLAUDE_CODE_OAUTH_TOKEN / ANTHROPIC_API_KEY" \
				|| todo "gh secret set CLAUDE_CODE_OAUTH_TOKEN (または ANTHROPIC_API_KEY。organization secret でもよい)"
		fi
	fi
	if [ "$REVIEW" = true ]; then
		{ has_secret REVIEWER_GH_APP_ID && has_secret REVIEWER_GH_APP_PRIVATE_KEY; } && say secret "REVIEWER_GH_APP_ID / REVIEWER_GH_APP_PRIVATE_KEY" \
			|| todo "reviewer 用 GitHub App の REVIEWER_GH_APP_ID / REVIEWER_GH_APP_PRIVATE_KEY を secrets に置く (無いと bot の PR に approve できない): https://github.com/${ORG_REPO}#reviewer-app"
	fi
	if [ "$ISSUE_WORKER" = true ] || [ "$FIX" = true ] || [ "$AUTO_MERGE" = true ] || [ "$UNBLOCK" = true ]; then
		{ has_secret AGENT_GH_APP_ID && has_secret AGENT_GH_APP_PRIVATE_KEY; } && say secret "AGENT_GH_APP_ID / AGENT_GH_APP_PRIVATE_KEY" \
			|| todo "PR を作り自動修正を push する agent 用 GitHub App (reviewer とは別) の AGENT_GH_APP_ID / AGENT_GH_APP_PRIVATE_KEY を secrets に置く (無いと Issue Worker の PR で CI が起動せず、自動修正も自動マージも Unblock も動かない): https://github.com/${ORG_REPO}#agent-app"
	fi
	if [ "$PROPOSER" = true ] || [ "$INVESTIGATOR" = true ] || [ -n "$RELEASE_DEMO" ]; then
		has_secret AGENT_WEBHOOK_SECRET && say secret "AGENT_WEBHOOK_SECRET" \
			|| todo "gh secret set AGENT_WEBHOOK_SECRET (agent の webhook の署名の鍵。organization secret でもよい)"
		variables="$( { gh variable list --json name -q '.[].name' 2>/dev/null; gh variable list --org "$owner" --json name -q '.[].name' 2>/dev/null; } | sort -u || true)"
		printf '%s\n' "$variables" | grep -qx AGENT_ORIGIN && say variable "AGENT_ORIGIN" \
			|| todo "gh variable set AGENT_ORIGIN (agent のオリジン。proposer.yml / investigator.yml / release-demo.yml が \${{ vars.AGENT_ORIGIN }}/webhooks/... に結果を返す。organization variable でもよい)"
	fi
	if [ -n "$RELEASE_DEMO" ]; then
		{ has_secret RELEASE_DEMO_S3_ACCESS_KEY_ID && has_secret RELEASE_DEMO_S3_SECRET_ACCESS_KEY; } && say secret "RELEASE_DEMO_S3_ACCESS_KEY_ID / RELEASE_DEMO_S3_SECRET_ACCESS_KEY" \
			|| todo "gh secret set RELEASE_DEMO_S3_ACCESS_KEY_ID と RELEASE_DEMO_S3_SECRET_ACCESS_KEY (動画の置き場の R2 / S3 の認証情報。そのバケットに書き込めるもの)"
		{ has_secret AGENT_GH_APP_ID && has_secret AGENT_GH_APP_PRIVATE_KEY; } || [ "$ISSUE_WORKER" = true ] || [ "$FIX" = true ] \
			|| todo "surface / sources に別の repo を書くなら、それらの repo に入れた agent App の AGENT_GH_APP_ID / AGENT_GH_APP_PRIVATE_KEY を secrets に置く: https://github.com/${ORG_REPO}#agent-app"
		has_secret RELEASE_DEMO_LOGIN_USERNAME || has_secret RELEASE_DEMO_STORAGE_STATE \
			|| todo "撮影する画面にログインが要るなら、RELEASE_DEMO_LOGIN_USERNAME / RELEASE_DEMO_LOGIN_PASSWORD (と .github/release-demo.yml の surface の login) か RELEASE_DEMO_STORAGE_STATE を secrets に置く"
	fi
else
	[ "$REVIEW" != true ] || todo "secrets を置く: CLAUDE_CODE_OAUTH_TOKEN (または ANTHROPIC_API_KEY / OPENAI_API_KEY), REVIEWER_GH_APP_ID, REVIEWER_GH_APP_PRIVATE_KEY"
	if [ "$ISSUE_WORKER" = true ] || [ "$FIX" = true ]; then
		todo "secrets を置く: CLAUDE_CODE_OAUTH_TOKEN (または ANTHROPIC_API_KEY / OPENAI_API_KEY), AGENT_GH_APP_ID, AGENT_GH_APP_PRIVATE_KEY"
	elif [ "$AUTO_MERGE" = true ] || [ "$UNBLOCK" = true ]; then
		todo "secrets を置く: AGENT_GH_APP_ID, AGENT_GH_APP_PRIVATE_KEY"
	fi
	{ [ "$PROPOSER" != true ] && [ "$INVESTIGATOR" != true ]; } || todo "secrets と variables を置く: CLAUDE_CODE_OAUTH_TOKEN (または ANTHROPIC_API_KEY / OPENAI_API_KEY), AGENT_WEBHOOK_SECRET, vars.AGENT_ORIGIN"
	[ -z "$RELEASE_DEMO" ] || todo "secrets と variables を置く: CLAUDE_CODE_OAUTH_TOKEN (または ANTHROPIC_API_KEY / OPENAI_API_KEY), AGENT_WEBHOOK_SECRET, RELEASE_DEMO_S3_ACCESS_KEY_ID, RELEASE_DEMO_S3_SECRET_ACCESS_KEY, vars.AGENT_ORIGIN (ログインが要る画面なら RELEASE_DEMO_LOGIN_USERNAME / RELEASE_DEMO_LOGIN_PASSWORD)"
fi

ruleset_done=false
if [ "$RULESET" = true ]; then
	if [ "$GH_OK" = true ]; then
		body="$(cat <<JSON
{
  "name": "CI Gate",
  "target": "branch",
  "enforcement": "active",
  "conditions": { "ref_name": { "include": ["~DEFAULT_BRANCH"], "exclude": [] } },
  "rules": [
    { "type": "pull_request", "parameters": {
        "required_approving_review_count": 0,
        "dismiss_stale_reviews_on_push": false,
        "require_code_owner_review": false,
        "require_last_push_approval": false,
        "required_review_thread_resolution": false } },
    { "type": "required_status_checks", "parameters": {
        "strict_required_status_checks_policy": false,
        "required_status_checks": [ { "context": "ci / CI Gate" } ] } }
  ]
}
JSON
)"
		existing="$(gh api "repos/$REPO/rulesets" --jq '.[] | select(.name == "CI Gate") | .id' 2>/dev/null | head -n1 || true)"
		if [ -n "$existing" ]; then
			if printf '%s' "$body" | gh api "repos/$REPO/rulesets/$existing" --method PUT --input - >/dev/null 2>&1; then
				say ruleset "updated \"CI Gate\" (#$existing): $DEFAULT_BRANCH に ci / CI Gate を必須"
				ruleset_done=true
			else
				say warning "ruleset #$existing を更新できなかった (admin 権限が要る)"
			fi
		else
			if printf '%s' "$body" | gh api "repos/$REPO/rulesets" --method POST --input - >/dev/null 2>&1; then
				say ruleset "created \"CI Gate\": $DEFAULT_BRANCH に ci / CI Gate を必須"
				ruleset_done=true
			else
				say warning "ruleset を作れなかった (admin 権限が要る)"
			fi
		fi
	else
		say warning "--ruleset は gh が必要"
	fi
fi
[ "$ruleset_done" = true ] || todo "ruleset / branch protection の必須チェックに \"ci / CI Gate\" だけを登録する (--ruleset で自動化できる)"

for t in "${todos[@]}"; do say todo "$t"; done
