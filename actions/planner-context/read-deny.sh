#!/usr/bin/env bash
# planner のエージェントに渡す Claude Code の settings (permissions.deny) を GITHUB_OUTPUT の settings に 1 行の JSON で書く。
# actions/planner-context から呼ばれる。
#
# checkout (GITHUB_WORKSPACE) だけを読ませ、その外にある runner の一時ディレクトリ・runner 本体・dotfiles などの読み取りを塞ぐ。
# ワークスペースから / までの各祖先について、ワークスペースへ続くもの以外の子を 1 件ずつ deny し、
# あとから作られる dotfiles (agent-run が置く ~/.claude など) は "<祖先>/.*" で塞ぐ。
# 祖先をまとめて "Read(//home/**)" のように塞がないのは、Claude Code では deny が allow より強く、
# GitHub-hosted runner のワークスペース (/home/runner/work/<repo>/<repo>) まで読めなくなるため。
# / の直下は列挙せず、秘密を置く場所だけを固定で塞ぐ (/usr などは読めても困らない)。
#
# 入力 (環境変数):
#   GITHUB_WORKSPACE / GITHUB_OUTPUT
set -euo pipefail

: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
: "${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is required}"

workspace="$(cd "$GITHUB_WORKSPACE" && pwd -P)"
paths=(/proc /sys /dev /root /tmp /etc)

dir="$workspace"
parent="$(dirname "$dir")"
while [ "$parent" != / ]; do
  paths+=("${parent}/.*")
  for entry in "$parent"/* "$parent"/.[!.]* "$parent"/..?*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    [ "$entry" = "$dir" ] || paths+=("$entry")
  done
  dir="$parent"
  parent="$(dirname "$dir")"
done

settings="$(printf '%s\n' "${paths[@]}" | jq -Rnc '{permissions: {deny: [inputs | "Read(/\(.))"]}}')"
printf 'settings=%s\n' "$settings" >> "$GITHUB_OUTPUT"
