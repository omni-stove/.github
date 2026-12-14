#!/usr/bin/env bats
# collect.sh の単体テスト。git は本物の repo を作り、gh と curl は fixtures を返すスタブに差し替える。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/collect.sh"
  FIX="$BATS_TEST_TMPDIR/fixtures"
  CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$FIX"
  : > "$CALLS"
  cat > "$BATS_TEST_TMPDIR/gh" <<STUB
#!/usr/bin/env bash
echo "gh \$*" >> "$CALLS"
case "\$1 \$2" in
  "pr list") cat "$FIX/list-\${4/\//__}" ;;
  "pr diff") cat "$FIX/diff" ;;
esac
STUB
  cat > "$BATS_TEST_TMPDIR/curl" <<STUB
#!/usr/bin/env bash
echo "curl \$*" >> "$CALLS"
cat "$FIX/manifest"
STUB
  chmod +x "$BATS_TEST_TMPDIR/gh" "$BATS_TEST_TMPDIR/curl"
  export GH_CMD="$BATS_TEST_TMPDIR/gh" CURL_CMD="$BATS_TEST_TMPDIR/curl" GH_REPO=o/app GH_TOKEN=t
  export GITHUB_WORKSPACE="$BATS_TEST_TMPDIR/ws" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out" RUNNER_TEMP="$BATS_TEST_TMPDIR"
  unset DRAFT_ID INSTRUCTIONS MAX_SCENES
  : > "$GITHUB_OUTPUT"

  git init -q "$GITHUB_WORKSPACE" && cd "$GITHUB_WORKSPACE"
  git config user.email t@example.com && git config user.name t
  for i in 1 2 3; do
    GIT_COMMITTER_DATE="2026-12-0${i}T10:00:00Z" git commit -q --allow-empty -m "c$i"
    eval "C$i=\$(git rev-parse HEAD)"
  done
  export BASE="$C1" HEAD="$C3" VERSION=v1.1

  git init -q "$BATS_TEST_TMPDIR/remote/o/web" && git -C "$BATS_TEST_TMPDIR/remote/o/web" -c user.email=t@e -c user.name=t commit -q --allow-empty -m web
  echo route > "$BATS_TEST_TMPDIR/remote/o/web/routes.ts"
  git -C "$BATS_TEST_TMPDIR/remote/o/web" add . && git -C "$BATS_TEST_TMPDIR/remote/o/web" -c user.email=t@e -c user.name=t commit -q -m routes
  git clone -q --bare "$BATS_TEST_TMPDIR/remote/o/web" "$BATS_TEST_TMPDIR/remote/o/web.git"
  export GIT_URL_BASE="$BATS_TEST_TMPDIR/remote"

  export CONFIG='{"product":"app","surface":[{"repo":"o/app","url":"https://app.example.com","login":null},{"repo":"o/web","url":"https://web.example.com","login":null}],
    "sources":["o/api"],"audience":{"who":"店舗のスタッフ","language":"ja"},"exclude":{"labels":["no-demo"],"paths":["docs/**","**/*.test.ts"]},
    "storage":{"public_url":"https://demos.example.com"}}'
  pr() { printf '{"number":%s,"title":"%s","body":"%s","labels":[%s],"mergedAt":"%s","mergeCommit":{"oid":"%s"},"url":"https://github.com/%s/pull/%s","files":[%s]}' "$@"; }
  file() { printf '{"path":"%s"}' "$1"; }
  printf '[%s,%s,%s,%s]' \
    "$(pr 3 CSV 本文 '' 2026-12-02T10:00:00Z "$C2" o/app 3 "$(file web/a.tsx),$(file web/a.test.ts)")" \
    "$(pr 4 内部 '' '{"name":"no-demo"}' 2026-12-03T10:00:00Z "$C3" o/app 4 "$(file web/b.tsx)")" \
    "$(pr 5 範囲外 '' '' 2026-12-03T10:00:00Z ffff o/app 5 "$(file web/c.tsx)")" \
    "$(pr 6 文書 '' '' 2026-12-03T10:00:00Z "$C3" o/app 6 "$(file docs/x/y.md)")" > "$FIX/list-o__app"
  printf '[%s]' "$(pr 9 速く '' '' 2026-12-02T12:00:00Z x o/api 9 "$(file api/x.go)")" > "$FIX/list-o__api"
  echo '[]' > "$FIX/list-o__web"
  cat > "$FIX/diff" <<'DIFF'
diff --git a/web/a.tsx b/web/a.tsx
+export const kept = 1
diff --git a/web/a.test.ts b/web/a.test.ts
+excluded test
DIFF
}

out() {
  awk -v name="$1" '
    index($0, name "<<") == 1 { delim = substr($0, length(name) + 3); inside = 1; next }
    inside && $0 == delim { exit }
    inside { print }' "$GITHUB_OUTPUT"
}

@test "範囲の PR を集め、除外のラベルとパスを外し、他の repo は期間で読む" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out count)" = 2 ]
  [ "$(out prs | jq -c '[.[] | "\(.repo)#\(.number)"]')" = '["o/app#3","o/api#9"]' ]
  grep -qF 'merged:2026-12-01T10:00:00Z..2026-12-03T10:00:00Z' "$CALLS"
  grep -qF 'pr list -R o/app --state merged --search merged:2026-11-30T10:00:00Z..2026-12-04T10:00:00Z' "$CALLS"
  md="$GITHUB_WORKSPACE/.release-demo/prs.md"
  grep -qx '## o/app#3 CSV' "$md"
  grep -qx -- '- role: source (not filmed)' "$md"
  grep -qx -- '- files: web/a.tsx' "$md"
  grep -qF 'export const kept' "$GITHUB_WORKSPACE/.release-demo/diffs/o__app__3.diff"
  ! grep -qF 'excluded test' "$GITHUB_WORKSPACE/.release-demo/diffs/o__app__3.diff"
  ! grep -q '内部\|文書\|範囲外' "$md"
  [ -f "$GITHUB_WORKSPACE/.release-demo/surface/o/web/routes.ts" ]
  [ ! -e "$GITHUB_WORKSPACE/.release-demo/surface/o/web/.git" ]
  grep -qxF '/.release-demo/' "$GITHUB_WORKSPACE/.git/info/exclude"
}

@test "プロンプトに範囲・見る人・言語・surface を入れ、schema に上限を足す" {
  MAX_SCENES=4 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  prompt="$(out prompt)"
  [[ "$prompt" == *"\`o/app\` ${C1:0:7}..${C3:0:7}, version v1.1"* ]]
  [[ "$prompt" == *"The viewers are 店舗のスタッフ"* ]]
  [[ "$prompt" == *"in ja,"* ]]
  [[ "$prompt" == *'- `o/app` served at https://app.example.com: the repository root'* ]]
  [[ "$prompt" == *'- `o/web` served at https://web.example.com: `.release-demo/surface/o/web`'* ]]
  [[ "$prompt" == *"at most 4 scenes"* ]]
  [[ "$prompt" != *"Revision"* ]]
  [ "$(out schema | jq -c '[."$schema", .properties.scenes.maxItems]')" = '[null,4]' ]
}

@test "作り直しでは前の下書きの台本と指示を渡す" {
  echo '{"script":{"headline":"前","scenes":[]}}' > "$FIX/manifest"
  DRAFT_ID=0123456789abcdef0123456789abcdef INSTRUCTIONS='2 つ目のシーンを外す' run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'curl -fsS https://demos.example.com/drafts/0123456789abcdef0123456789abcdef/manifest.json' "$CALLS"
  [ "$(jq -r .headline "$GITHUB_WORKSPACE/.release-demo/previous-script.json")" = 前 ]
  prompt="$(out prompt)"
  [[ "$prompt" == *'## Revision'*'`.release-demo/previous-script.json`'*'2 つ目のシーンを外す'* ]]
}

@test "載せうる PR が無ければ surface を clone しない。draft_id の形が違えば落ちる" {
  echo '[]' > "$FIX/list-o__app"; echo '[]' > "$FIX/list-o__api"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(out count)" = 0 ]
  [ ! -e "$GITHUB_WORKSPACE/.release-demo/surface/o/web" ]
  DRAFT_ID=../x run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"draft_id は 32 桁の 16 進"* ]]
}
