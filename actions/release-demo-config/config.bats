#!/usr/bin/env bats
# config.sh の単体テスト。yq は mise の yq を使う。

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/config.sh"
  export GITHUB_WORKSPACE="$BATS_TEST_TMPDIR/ws" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out" RUNNER_TEMP="$BATS_TEST_TMPDIR"
  export GH_REPO=omni-stove/app
  unset CONFIG_FILE
  mkdir -p "$GITHUB_WORKSPACE/.github"
  : > "$GITHUB_OUTPUT"
  cat > "$GITHUB_WORKSPACE/.github/release-demo.yml" <<'YAML'
surface:
  - repo: ""
    url: https://staging.example.com
    login:
      url: https://staging.example.com/login
      username: "input[name=email]"
      password: "input[name=password]"
      submit: "button[type=submit]"
  - repo: omni-stove/admin
    url: https://admin.example.com
sources: [omni-stove/api]
storage:
  bucket: demos
  endpoint: https://acc.r2.cloudflarestorage.com
  public_url: https://demos.example.com/
YAML
}

out() {
  awk -v name="$1" '
    index($0, name "<<") == 1 { delim = substr($0, length(name) + 3); inside = 1; next }
    inside && $0 == delim { exit }
    inside { print }' "$GITHUB_OUTPUT"
}

@test "既定値を埋め、空の repo を caller の repo にする" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  config="$(out config)"
  [ "$(jq -c '[.product, .surface[0].repo, .surface[1].login, .sources, .audience.language, .look.color, .exclude.labels]' <<<"$config")" = \
    '["app","omni-stove/app",null,["omni-stove/api"],"ja","#2563eb",["no-demo"]]' ]
  [ "$(jq -c '[.surface[0].login.submit, .capture.viewport.width, .render.engine, .storage.kind, .storage.region, .storage.public_url]' <<<"$config")" = \
    '["button[type=submit]",1280,"html","r2","auto","https://demos.example.com"]' ]
}

@test "未対応の remotion と stream、置き場の不足は理由を残して落ちる" {
  cat >> "$GITHUB_WORKSPACE/.github/release-demo.yml" <<'YAML'
render:
  engine: remotion
YAML
  sed -i.bak 's/^  bucket: demos$/  kind: stream/' "$GITHUB_WORKSPACE/.github/release-demo.yml"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"render.engine: remotion は未対応"* ]]
  [[ "$output" == *"storage.kind: stream は未対応"* ]]
  [[ "$output" == *"storage.bucket が無い"* ]]
  grep -q "remotion は未対応" "$RUNNER_TEMP/release-demo-error"
}

@test "login の欠けと product の不正な文字を断る" {
  printf 'product: "my app"\nsurface:\n  - url: https://a.example\n    login: {url: https://a.example/login}\nstorage: {kind: s3, bucket: b, public_url: https://b}\n' \
    > "$GITHUB_WORKSPACE/.github/release-demo.yml"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"product は英数字"* ]]
  [[ "$output" == *"login は url / username / password / submit を全て書く"* ]]
}

@test "設定ファイルが無ければ落ちる" {
  CONFIG_FILE=.github/none.yml run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"設定ファイル .github/none.yml が無い"* ]]
}
