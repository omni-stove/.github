#!/usr/bin/env bash
# release-demo の各スクリプトが source する共通の関数。
#
#   fail <message>       ::error を出し、job の最後の step が webhook の error に入れられるよう
#                        $RUNNER_TEMP/release-demo-error に追記して 1 で終了する
#   output <name> <value> GITHUB_OUTPUT に複数行の値を書く

fail() {
  echo "::error::$1" >&2
  printf '%s\n' "$1" >> "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/release-demo-error"
  exit 1
}

output() {
  local name="$1" value="$2" delimiter
  delimiter="RELEASE_DEMO_$(openssl rand -hex 16)"
  printf '%s<<%s\n%s\n%s\n' "$name" "$delimiter" "$value" "$delimiter" >> "$GITHUB_OUTPUT"
}
