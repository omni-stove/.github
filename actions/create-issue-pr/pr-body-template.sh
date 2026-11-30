#!/usr/bin/env bash
# PR body を「目的 / 実装方針 / 確認方法 / 見て欲しいポイント」の見出し構成で組み立てて stdout に出す。
# gh pr create --body は Web UI と違い PULL_REQUEST_TEMPLATE.md を通らないため、sh 経由で PR を
# 作る経路はここで骨格・順序・見出しを固定する。節の中身は呼び出し側 (エージェント) が決める。
#
# 入力 (stdin): Issue Worker の構造化出力と同じ形の JSON。.purpose / .approach / .verification /
#   .review_points を使い、ほかのキーは無視する。Closes #<issue> の行は .purpose に含めて渡す。
# 目的以外の空の節は見出しごと出さない。
set -euo pipefail

jq -r '
  [ "## 目的\n\n" + (if (.purpose // "") == "" then "(記載なし)" else .purpose end),
    ( ["実装方針", .approach], ["確認方法", .verification], ["見て欲しいポイント", .review_points]
      | select((.[1] // "") != "")
      | "## \(.[0])\n\n\(.[1])" )
  ] | join("\n\n")'
