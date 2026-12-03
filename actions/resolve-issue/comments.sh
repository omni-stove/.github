#!/usr/bin/env bash
# Issue のコメントを、エージェントのタスク文に足す形にして標準出力に出す。resolve-issue.sh から呼ばれる。
#
# 出すのは、リポジトリへの書き込み権限を持つ人と APP_LOGIN のコメントだけ。合計が MAX_BYTES を超えたら古いものから
# 外し、外したものの URL を出す。出すコメントが無ければ何も出さない。コメントか権限を読めなければ非ゼロで終える。
#
# 引数: $1 = Issue 番号
# 環境変数:
#   APP_LOGIN - 自前の agent App の bot login (<slug>[bot])。空なら bot のコメントは出さない
#   MAX_BYTES - 出すコメントの合計の上限 (既定: 60000。タスク文は環境変数で渡り、Linux では 1 つ 128 KiB まで)
#   GH_TOKEN / GH_REPO / GH_CMD (テスト用の差し替え)
set -euo pipefail

: "${1:?issue number is required}"
gh() { command "${GH_CMD:-gh}" "$@"; }

comments="$(gh api --paginate "repos/{owner}/{repo}/issues/$1/comments" --jq '.[] | select(.user != null)
  | {login: .user.login, type: .user.type, url: .html_url, body: (.body // "")} | @json')"

trusted=$'\n'
untrusted=$'\n'
kept=""
while IFS= read -r comment; do
  [ -n "$comment" ] || continue
  login="$(jq -r .login <<<"$comment")"
  if [ "$(jq -r .type <<<"$comment")" = Bot ]; then
    [ -n "${APP_LOGIN:-}" ] && [ "$login" = "$APP_LOGIN" ] || continue
  elif [[ "$untrusted" == *$'\n'"$login"$'\n'* ]]; then
    continue
  elif [[ "$trusted" != *$'\n'"$login"$'\n'* ]]; then
    # author_association は使わない。org の所属が非公開だと、書き込める人でも App のトークンからは MEMBER に見えない。
    permission="$(gh api "repos/{owner}/{repo}/collaborators/${login}/permission" --jq .permission)"
    case "$permission" in
      admin | write) trusted+="$login"$'\n' ;;
      *) untrusted+="$login"$'\n'; continue ;;
    esac
  fi
  kept+="$comment"$'\n'
done <<<"$comments"
[ -n "$kept" ] || exit 0

jq -rs --argjson max "${MAX_BYTES:-60000}" '
  reduce reverse[] as $c ({total: 0, kept: [], omitted: []};
    (.total + ($c.body | utf8bytelength)) as $total
    | if $total > $max or .omitted != [] then .omitted = [$c.url] + .omitted
      else .total = $total | .kept = [$c] + .kept end)
  | "Comments on the issue, oldest first:",
    (if .omitted == [] then empty else "Omitted for length: \(.omitted | join(" "))" end),
    (.kept[] | "<issue_comment author=\"\(.login)\" url=\"\(.url)\">\n\(.body)\n</issue_comment>")' <<<"$kept"
