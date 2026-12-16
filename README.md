# .github

omni-stove の共通 GitHub Actions (reusable workflow と composite action)。

各 workflow / action の挙動・入力・出力・secrets は、その yml とヘッダーコメントが正。

## 全体の流れ

破線の六角形は、有効にしたリポジトリだけで動く。

```mermaid
flowchart TD
    A[Issue を書く] -->|planning ラベル| P{{Planner が計画を立てる}}
    P -->|未決の点あり| Q[Issue に質問をコメント<br/>人が答える]
    Q --> P
    P -->|未決の点なし| S[sub-issue を起票]
    A -->|Issue Worker のラベル| W
    S --> W{{Issue Worker が実装して PR を作る}}

    subgraph CI
        T[lint / test]
        R{{Code Review}}
    end

    H[人が PR を作る] --> CI
    W --> CI
    CI --> G{CI Gate}
    G -->|通過| AP[approve]
    G -->|失敗・指摘あり| F{{エージェントが自動修正して push}}
    F --> CI

    C[コンフリクトした PR] -->|fix-request を依頼<br/>人 or agent| F

    AP --> M[人がマージ]
    AP --> AM{{自動マージ}}
    M --> CL[Issue がクローズされる]
    AM --> CL
    CL --> U{{Unblock: その Issue を待っていた<br/>sub-issue に着手ラベルを付ける}}
    U --> W

    E[hotfix / revert ラベル] -.->|CI を素通しして approve| AP

    classDef optional stroke-dasharray: 5 5
    class P,W,R,F,AM,U optional
```

## 導入

利用側リポジトリのルートで 1 行。呼び出し workflow を書き、ラベルを作り、secrets の有無を確認して、残りの手作業を
`todo` として並べる。依存は bash と git だけで、ラベル / secrets 確認 / ruleset には gh のログインが要る
(無ければそれも `todo` に出る)。オプションは `--help` に出る。

```sh
curl -fsSL https://raw.githubusercontent.com/omni-stove/.github/main/install.sh | bash -s -- --review --ruleset
# private のときは gh 経由
gh api repos/omni-stove/.github/contents/install.sh -H 'Accept: application/vnd.github.raw' | bash -s -- --review --ruleset
```

lint / test / build は利用側の `ci.yml` に自分のジョブとして書く (共通側が持つのは CI Gate の仕組みだけ)。
`package.json` の script があれば install.sh がそのジョブを作る。2 回目以降は同じコマンドで最新の形に更新され、
手で直した `with:` の値と自分のジョブは残る。

### LLM に入れさせる

LLM (Claude Code 等) に導入させるときは install.sh ではなく skill.sh を実行させる。出力に判断材料と次にすることが全て出る。

```sh
gh api repos/omni-stove/.github/contents/skill.sh -H 'Accept: application/vnd.github.raw' | bash
```

## GitHub App と secrets

**reviewer App** (レビューを提出する) と **agent App** (PR を作る) の 2 つを作る。GitHub は自分が作った PR への
approve を拒否するので、PR を作る側とレビューする側は別の App にする。

### reviewer App

Organization の Settings → Developer settings → GitHub Apps → New GitHub App

| 項目 | 値 |
| --- | --- |
| GitHub App name | `omni-stove-reviewer` (任意。bot login は `omni-stove-reviewer[bot]` になる) |
| Homepage URL | `https://github.com/omni-stove/.github` |
| Webhook | Active のチェックを外す |
| Repository permissions | **Pull requests: Read and write** (review の提出・dismiss、インラインコメント) <br> **Issues: Read and write** (インライン化できなかった指摘のフォールバックコメント) <br> **Contents: Read-only** <br> **Metadata: Read-only** (自動) |
| Where can this App be installed? | Only on this account |

作成後、App の設定画面 (`https://github.com/organizations/<org>/settings/apps/<app-name>`) で次を取る。

- **App ID**: General に表示される。
- **PEM**: Credentials → Key pairs → **New key** でダウンロードされる (Key pairs の URL は `.../settings/apps/<app-name>/key_pairs`)。

App の Install App → omni-stove → All repositories (または使うリポジトリだけ) でインストールする。

### agent App

agent が PR を作る・push する・マージする・ラベルを付けるときに `github.token` の代わりに使う。
`github.token` で作った PR や push では CI が起動しないため。

| 項目 | 値 |
| --- | --- |
| GitHub App name | `omni-stove-agent` (任意。コミットと PR の author が `<name>[bot]` になる) |
| Webhook | Active のチェックを外す |
| Repository permissions | **Contents: Read and write** (ブランチへの push) <br> **Pull requests: Read and write** (PR 作成・ラベル) <br> **Issues: Read and write** (Issue の読み取り・コメント) <br> **Metadata: Read-only** (自動) |

App ID と PEM の取り方とインストールは reviewer App と同じ。

### secrets

Organization の Settings → Secrets and variables → Actions → New organization secret (リポジトリ単位でもよい)。
呼び出し側は `secrets: inherit` で渡す。

| secret | 値 |
| --- | --- |
| `CLAUDE_CODE_OAUTH_TOKEN` または `ANTHROPIC_API_KEY` | Claude Code の認証 (provider `claude`)。両方あれば `ANTHROPIC_API_KEY` を使う |
| `OPENAI_API_KEY` | Codex の認証 (provider `codex`) |
| `REVIEWER_GH_APP_ID` / `REVIEWER_GH_APP_PRIVATE_KEY` | reviewer App の App ID / PEM。無ければ `github.token` でレビューを投稿する |
| `AGENT_GH_APP_ID` / `AGENT_GH_APP_PRIVATE_KEY` | agent App の App ID / PEM。無いと自動修正・自動マージ・Unblock・Planner の起票は動かない |
| `CLOUDFLARE_API_TOKEN` | Cloudflare Worker のデプロイ |
| `AGENT_API_TOKEN` | Planner が agent の API を読むときの Bearer token (`agent-api-url` を渡すとき) |
| `AGENT_WEBHOOK_SECRET` | Planner・Proposer・Investigator・Release Demo が webhook に送る本文の HMAC-SHA256 の鍵 (Planner は `webhook-url` を渡すとき) |
| `RELEASE_DEMO_S3_ACCESS_KEY_ID` / `RELEASE_DEMO_S3_SECRET_ACCESS_KEY` | Release Demo の動画の置き場 (R2 / S3) に書き込む認証情報 |
| `RELEASE_DEMO_LOGIN_USERNAME` / `RELEASE_DEMO_LOGIN_PASSWORD` | Release Demo が撮影する画面へのログイン (`.github/release-demo.yml` の surface の `login` と使う)。要らなければ置かない |
| `RELEASE_DEMO_STORAGE_STATE` | ログインの代わりに使う Playwright の storageState の JSON (任意) |

Proposer・Investigator・Release Demo は variable `AGENT_ORIGIN` (agent のオリジン) も使う。caller が
`${{ vars.AGENT_ORIGIN }}/webhooks/` の `proposals` / `investigations` / `release-demos` に結果を返す。

### ラベルと必須チェック

`bug` は GitHub の既定のラベル。`planning` と `App:<name>` は手で作る。それ以外は install.sh がオプションに応じて作る。

| ラベル | 付ける先 | 意味 |
| --- | --- | --- |
| `bug` | Issue | Issue Worker がバグを直す PR を作る |
| `implementation` | Issue | Issue Worker が本実装の PR を作る |
| `prototype` | Issue | Issue Worker がモックで良い試作を draft PR にする |
| `security` | Issue | Issue Worker が指摘箇所だけ直す修正 PR を作る |
| `App:<name>` | Issue | Issue Worker の編集範囲を `apps/<name>` に絞る (`scope-label-prefix` / `scope-dir` で変えられる) |
| `planning` | Issue | Planner が計画を立てる |
| `hotfix` / `revert` | PR | CI を素通しして approve する |
| `skip-autofix` | PR | その PR のレビュー指摘を自動修正しない (lint / test の修正は続ける) |
| `force-autofix` | PR | opt-out していてもその PR のレビュー指摘を自動修正する |
| `skip-automerge` | PR | CI Gate が通ってもその PR を自動マージしない |
| `no-demo` | PR | Release Demo の動画に載せない (`.github/release-demo.yml` の `exclude.labels` で変えられる) |

ruleset / branch protection の必須チェックには `ci / CI Gate` (`ci` は呼び出し側の job 名) だけを登録する。
Lint / Test / Review の個別ジョブは登録しない (スキップ時に pending のまま残るため)。

## 使い方

- **自動修正を自分の PR で止める**: 既定ブランチの `.github/autofix-opt-out.yml` に GitHub のユーザー名を書く
  (`users: [octocat, hubot]`)。止まるのはレビュー指摘の修正だけで、lint / test の失敗は直す。
- **PR を依頼で直させる** (`--fix` で入る):

  ```sh
  gh workflow run fix-request.yml -f pr-number=12 -f request='base とのコンフリクトを解消する'
  ```

  agent が API から起動するなら、そのトークンに **Actions: Read and write** が要る。
- **Unblock** (`--unblock` で入る): ラベルは agent App が付けるので、`issue-worker.yml` で `allowed-bots: ""` や
  `allowed-users` を指定しているなら agent App の bot login を足す。
- **仕上げ (lockfile / 生成物 / 整形)**: エージェントは依存を持たずに編集するので、ツールチェーンが要る仕上げは CI が
  行う。lint / test のどのジョブも、依存を入れた直後に同じ仕上げを掛けて `actions/regen-diff` を呼び、それから検査する。
  差分は CI Gate が PR にコミットするので、整形の違反では CI は落ちない。仕上げたコミットの CI は前の run の結果を
  引き継ぎ、依存を入れ直さない (`permissions` に `actions: read` が要る)。書き方は `ci.yml` のヘッダー。
- **Proposer** (`--proposer` で入る): agent が GitHub API で `proposer.yml` を dispatch すると、エージェントがコード・
  `docs/design-decisions.md` (non-goals)・過去の `proposal` Issue を読んで改善提案を 0〜3 件作り、agent の webhook に返す
  (本文は `schemas/proposer-webhook.schema.json`)。Issue は agent が立てる。repo ごとの提案の方針は `.github/proposer.md` に書く
  (workflow ファイルと違い、agent の worker が普通の PR で直せる)。agent のトークンに **Actions: Read and write** が要る。
- **Investigator** (`--investigator` で入る): agent が GitHub API で `investigator.yml` に `question` と `investigation-id` を
  渡して dispatch すると、エージェントがコードと `docs/design-decisions.md` を読んで答え、根拠のファイルと行を付けて agent の
  webhook に返す (本文は `schemas/investigator-webhook.schema.json`)。質問は Actions のログに残る。agent のトークンに
  **Actions: Read and write** が要る。
- **Release Demo** (`--release-demo=<型>` で入る): リリースごとに、利用者向けの変更をまとめた短い動画の下書きを作り、
  agent の webhook に返す (本文は `schemas/release-demo-webhook.schema.json`)。型はリリースのやり方で、caller の `on:` が変わる。

  | 型 | 起動 | 前回の位置 |
  | --- | --- | --- |
  | `release` | Release の公開 (prerelease は除く) | 1 つ前の Release のタグ |
  | `deploy` | `--environment` (既定 production) の deployment が success | 1 つ前の成功した deployment の SHA |
  | `workflow` | `--release-workflow <name>` の run が success | 1 つ前の成功した run の head_sha |
  | `tag` | `--tag-pattern` (既定 `*`) のタグの push | 1 つ前のタグ |

  台本はエージェントが範囲の PR (surface と sources の repo) と surface のコードを読んで書き、Playwright で surface を撮影して
  ffmpeg で `demo.mp4` / `poster.jpg` / `demo.gif` にまとめ、置き場の推測できないパス `drafts/<id>/` に上げる。
  公開は agent が承認を取ってから同じ caller を `mode=publish` で dispatch し、`<product>/<version>/` にコピーする。
  作り直しは `mode=draft` に `draft_id` と `instructions`、捨てるのは `mode=discard` に `draft_id`。
  撮影先・見た目・除外・置き場は install.sh が雛形を書く `.github/release-demo.yml` に書く。surface / sources に別の repo を
  書くなら、それらの repo に agent App を入れる。agent のトークンに **Actions: Read and write** が要る。
- **Planner**: install.sh はまだ入れないので、`planner.yml` のヘッダーの呼び出し workflow を書き、
  `gh label create planning` でラベルを作る。

## 開発

```sh
make setup   # mise のツールと skill-kit を入れる
make lint    # shellcheck + actionlint
make test    # bats (install.bats / skill.bats と actions/*/*.bats)
```
