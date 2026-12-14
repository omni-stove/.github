#!/usr/bin/env bash
# 組織の repo の .github/release-demo.yml を読み、既定値を埋めた 1 行の JSON を GITHUB_OUTPUT の config に書く。
# actions/release-demo-config から呼ばれる。キーの意味は install.sh が書く雛形を参照。
#
# 入力 (環境変数):
#   CONFIG_FILE  - 設定ファイルの repo からの相対パス
#   GH_REPO / GITHUB_WORKSPACE / GITHUB_OUTPUT
#   YQ_CMD       - テスト用の差し替え
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SELF_DIR/lib.sh"
YQ_CMD="${YQ_CMD:-yq}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
: "${GH_REPO:?GH_REPO is required}"
name="${CONFIG_FILE:-.github/release-demo.yml}"
file="${GITHUB_WORKSPACE:-$PWD}/${name}"

[ -f "$file" ] || fail "設定ファイル ${name} が無い (install.sh --release-demo が雛形を書く)"
raw="$("$YQ_CMD" -o=json '. // {}' "$file")" || fail "設定ファイルを YAML として読めない: ${name}"

config="$(jq -c --arg repo "$GH_REPO" '
  def str: if . == null then "" else tostring end;
  {
    product: ((.product | str) as $p | if $p == "" then ($repo | split("/")[1]) else $p end),
    surface: [(.surface // [])[] | {
      repo: ((.repo | str) as $r | if $r == "" then $repo else $r end),
      url: (.url | str),
      login: (if .login == null then null else {
        url: (.login.url | str),
        username: (.login.username | str),
        password: (.login.password | str),
        submit: (.login.submit | str)
      } end)
    }],
    sources: [(.sources // [])[] | str | select(. != "")],
    audience: {who: (.audience.who | str), language: ((.audience.language | str) as $l | if $l == "" then "ja" else $l end)},
    look: {
      logo: (.look.logo | str),
      color: ((.look.color | str) as $c | if $c == "" then "#2563eb" else $c end),
      intro: (.look.intro | str),
      outro: (.look.outro | str)
    },
    exclude: {
      labels: (if .exclude.labels == null then ["no-demo"] else [.exclude.labels[] | str] end),
      paths: [(.exclude.paths // [])[] | str]
    },
    capture: {viewport: {width: (.capture.viewport.width // 1280), height: (.capture.viewport.height // 720)}},
    render: {engine: ((.render.engine | str) as $e | if $e == "" then "html" else $e end)},
    storage: {
      kind: ((.storage.kind | str) as $k | if $k == "" then "r2" else $k end),
      bucket: (.storage.bucket | str),
      endpoint: (.storage.endpoint | str),
      region: ((.storage.region | str) as $r | if $r == "" then "auto" else $r end),
      public_url: (.storage.public_url | str | sub("/+$"; ""))
    }
  }' <<<"$raw")" || fail "設定ファイルの形が違う: ${name}"

errors="$(jq -r '
  (if (.product | test("^[A-Za-z0-9._-]+$")) then empty else "product は英数字と . _ - だけで書く (got: \(.product))" end),
  (.surface[] | select(.url | test("^https?://") | not) | "surface \(.repo) の url が http(s):// で始まらない"),
  (.surface[] | select(.login != null) | select(.login.url == "" or .login.username == "" or .login.password == "" or .login.submit == "")
    | "surface \(.repo) の login は url / username / password / submit を全て書く"),
  (if .render.engine == "html" then empty
   elif .render.engine == "remotion" then "render.engine: remotion は未対応"
   else "render.engine は html か remotion (got: \(.render.engine))" end),
  (if .storage.kind == "r2" or .storage.kind == "s3" then empty
   elif .storage.kind == "stream" then "storage.kind: stream は未対応"
   else "storage.kind は r2 / s3 / stream (got: \(.storage.kind))" end),
  (if .storage.bucket == "" then "storage.bucket が無い" else empty end),
  (if .storage.public_url | test("^https://") then empty else "storage.public_url が https:// で始まらない" end),
  (if .storage.kind == "r2" and .storage.endpoint == "" then "storage.kind: r2 では storage.endpoint (https://<account>.r2.cloudflarestorage.com) が要る" else empty end),
  (if (.capture.viewport.width | type) == "number" and (.capture.viewport.height | type) == "number" then empty else "capture.viewport の width / height は数" end)
' <<<"$config")"
[ -z "$errors" ] || fail "$(printf '設定ファイル %s の誤り:\n%s' "$name" "$errors")"

output config "$config"
