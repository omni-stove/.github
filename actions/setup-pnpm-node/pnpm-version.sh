#!/usr/bin/env bash
# pnpm/action-setup に渡す pnpm のバージョンを決める。actions/setup-pnpm-node から呼ばれる。
#
#   - package.json に packageManager があれば空 (action-setup がそれを読む。version と両方あると食い違いで落ちる)
#   - 無ければ mise の設定 (mise.toml / .mise.toml / .mise/config.toml) の pnpm のバージョン
#   - どちらも無ければ失敗する
#
# 入力: カレントディレクトリ (リポジトリのルート)、GITHUB_OUTPUT (出力先。version)
set -euo pipefail

: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

if [ -f package.json ] && grep -Eq '"packageManager"[[:space:]]*:' package.json; then
	echo "version=" >> "$GITHUB_OUTPUT"
	exit 0
fi

for f in mise.toml .mise.toml .mise/config.toml; do
	[ -f "$f" ] || continue
	v="$(sed -n -E 's/^[[:space:]]*pnpm[[:space:]]*=[[:space:]]*(\{[^}]*version[[:space:]]*=[[:space:]]*)?"v?([^"]+)".*/\2/p' "$f" | head -n1)"
	if [ -n "$v" ]; then
		echo "version=$v" >> "$GITHUB_OUTPUT"
		exit 0
	fi
done

echo "pnpm のバージョンが決まらない。package.json の packageManager か mise.toml の pnpm に書く" >&2
exit 1
