# .github

omni-stove の共通 GitHub Actions (reusable workflow と composite action)。

各 workflow / action の挙動・入力・出力・secrets は、その yml とヘッダーコメントが正。

## 全体の流れ

```mermaid
flowchart TD
    A[Issue を書く] -->|planning ラベル| P[Planner が計画を立てる]
    P -->|未決の点あり| Q[Issue に質問をコメント<br/>人が答える]
    Q --> P
    P -->|未決の点なし| S[sub-issue を起票]
    A -->|Issue Worker のラベル| W
    S --> W[Issue Worker が実装して PR を作る]

    H[人が PR を作る] --> CI
    W --> CI[CI: lint / test と Code Review]
    CI --> G{CI Gate}
    G -->|通過| AP[approve → マージ]
    G -->|失敗・指摘あり| F[エージェントが自動修正して push]
    F --> CI

    C[コンフリクトした PR] -->|fix-request を依頼<br/>人 or agent| F

    AP --> CL[Issue がクローズされる]
    CL --> U[Unblock: その Issue を待っていた<br/>sub-issue に着手ラベルを付ける]
    U --> W

    E[hotfix / revert ラベル] -.->|CI を素通しして approve| AP
```

- コンフリクトしている PR では GitHub が CI を起動しないので、CI Gate からは自動修正が始まらない。fix-request が入口になる。
- approve の後に自動でマージするのは `run-merge` を有効にしたリポジトリだけ。

## 導入

利用側リポジトリのルートで 1 行。CI Gate の呼び出し workflow (`ci.yml` / `hotfix-revert-approve.yml`) を書き、
ラベルを作り、secrets の有無を確認して、残りの手作業を `todo` として並べる。オプションは `--help` に出る。

```sh
curl -fsSL https://raw.githubusercontent.com/omni-stove/.github/main/install.sh | bash -s -- --review --ruleset
# private のときは gh 経由
gh api repos/omni-stove/.github/contents/install.sh -H 'Accept: application/vnd.github.raw' | bash -s -- --review --ruleset
```

共通側が持つのは CI Gate の仕組み (前処理・Code Review・集約・approve・自動修正) だけで、lint / test / build は
利用側の `ci.yml` に自分のジョブとして書く。reusable workflow はジョブを入力として受け取れないため。
install.sh が書く `ci.yml` は `precheck` (共通 `precheck.yml`) → `checks` (共通 `ci.yml` の Code Review) と
`lint` / `test` (利用側のジョブ) → `ci` (共通 `ci-gate.yml`、必須チェック `ci / CI Gate`) の形になる。

検出するもの: `mise.toml` (`node = "..."`) → Node.js バージョン、`package.json` の `lint` / `typecheck` / `test` script →
`lint` / `test` ジョブのコマンド (無ければ `echo "skip: ..."` にして `todo` を出す)、`origin/HEAD` または gh → 既定ブランチ、
リポジトリの公開/非公開 → 公開なら `review-allowed-bots: ""` / `allowed-bots: ""`。

2 回目以降は同じコマンドで更新になる。install.sh が作った workflow は最新のテンプレート (permissions や新しい input) に
書き直され、`with:` の値 (手で直した値や追加した input も、その上のコメントごと) と `uses:` の参照は既存のものを引き継ぐ。
`ci.yml` で書き直すのは共通側を呼ぶ `precheck` / `checks` / CI Gate のジョブだけで、`on:` などの冒頭と利用側のジョブには
触らない (足したジョブは CI Gate の `needs` に入る)。以前の形 (共通 `ci.yml` を呼ぶジョブ 1 つ) は、その `with:` のコマンドで
`lint` / `test` ジョブを作って今の形に移す。`precheck` が無い形 (`checks` が前処理を持っていた頃) には `precheck` を足し、
利用側のジョブの `needs: checks` と `needs.checks.outputs.proceed` を `precheck` に向け直す。オプションで指定したものだけが上書きされ、`echo "skip: ..."` は検出し直す
(script を追加して再実行すれば本物のコマンドになる)。中身が同じなら `unchanged`、install.sh 以外が作ったファイルは `kept` で触らない。

依存は bash と git だけ。gh でログインしていればラベル / secrets 確認 / ruleset まで行い、無ければ `todo` に落とす。

### LLM に入れさせる

LLM (Claude Code 等) に導入させるときは install.sh ではなく skill.sh を実行させる。出力に判断材料と次にすることが全て出る。

```sh
gh api repos/omni-stove/.github/contents/skill.sh -H 'Accept: application/vnd.github.raw' | bash
```

## GitHub App と secrets

Code Review の approve / request-changes は、PR 作成者とは別の identity で提出する必要がある
(GitHub は自分の PR への approve を拒否する)。`github.token` (`github-actions[bot]`) で出すと、
`github-actions[bot]` が作った PR に approve できず、`labeled` 等のイベントも他の workflow を起動しない。
そのため **reviewer App** (レビューを提出する) と **agent App** (PR を作る) の 2 つを作る。
同じ App にすると自分の PR に approve できない。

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

`issue-worker.yml` など agent が PR を作る workflow と、`ci-gate.yml` の `run-fix` (自動修正) と lockfile / 生成物の作り直しの push、`run-merge` (自動マージ)、`fix-request.yml` の push、`unblock.yml` のラベル付けで
`github.token` の代わりに使う。App token で作った PR や push では `pull_request` イベントで CI が起動する
(`github.token` では起動しない)。

| 項目 | 値 |
| --- | --- |
| GitHub App name | `omni-stove-agent` (任意。コミットと PR の author が `<name>[bot]` になる) |
| Webhook | Active のチェックを外す |
| Repository permissions | **Contents: Read and write** (ブランチへの push) <br> **Pull requests: Read and write** (PR 作成・ラベル) <br> **Issues: Read and write** (Issue の読み取り・コメント) <br> **Metadata: Read-only** (自動) |

App ID と PEM の取り方とインストールは reviewer App と同じ。自前の workflow では `actions/github-app-token` で token を作り、
`actions/checkout` の `token` や `gh` の `GH_TOKEN` に渡す。

### secrets

Organization の Settings → Secrets and variables → Actions → New organization secret (リポジトリ単位でもよい)。
呼び出し側は `secrets: inherit` で渡す。

| secret | 使う workflow | 値 |
| --- | --- | --- |
| `CLAUDE_CODE_OAUTH_TOKEN` または `ANTHROPIC_API_KEY` | `ci.yml` (`run-review`) / `ci-gate.yml` (`run-fix`) / `fix-request.yml` / `issue-worker.yml` / `agent-run.yml` の provider `claude` | Claude Code の認証。両方あれば `ANTHROPIC_API_KEY` を使う |
| `OPENAI_API_KEY` | 同上の provider `codex` | Codex の認証 |
| `REVIEWER_GH_APP_ID` / `REVIEWER_GH_APP_PRIVATE_KEY` | `ci.yml` / `ci-gate.yml` / `hotfix-revert-approve.yml` | reviewer App の App ID / PEM。無ければ `github.token` で投稿する |
| `AGENT_GH_APP_ID` / `AGENT_GH_APP_PRIVATE_KEY` | `issue-worker.yml` / `ci-gate.yml` (`run-fix` / `run-merge` / 作り直し) / `fix-request.yml` / `unblock.yml` / `planner.yml` (起票) | agent App の App ID / PEM。issue-worker は無ければ `github.token` で PR を作る。自動修正と自動マージと unblock は無ければ起動しない。作り直しは無ければ push せずに CI Gate を落とす |
| `CLOUDFLARE_API_TOKEN` | `deploy-cloudflare-worker.yml` | Cloudflare の API token |
| `AGENT_API_TOKEN` | `planner.yml` (`agent-api-url` を渡すとき) | agent の API の Bearer token |
| `AGENT_WEBHOOK_SECRET` | `planner.yml` (`webhook-url` を渡すとき) | webhook の本文の HMAC-SHA256 の鍵 |

### ラベルと必須チェック

install.sh が作る。手で作るときは次のとおり。

| ラベル | 使う workflow |
| --- | --- |
| `hotfix` / `revert` | `ci.yml` / `hotfix-revert-approve.yml` |
| `bug` / `security` / `prototype` / `implementation` | `issue-worker.yml` |
| `planning` | `planner.yml` |
| `skip-autofix` / `force-autofix` | `ci-gate.yml` (`run-fix`) |
| `skip-automerge` | `ci-gate.yml` (`run-merge`) |

レビュー指摘の自動修正を自分の PR で止めたい人は、既定ブランチの `.github/autofix-opt-out.yml` に GitHub の
ユーザー名を書く (`users: [octocat, hubot]`)。lint / test の失敗の修正は止まらない。PR 1 件だけ止めるなら
`skip-autofix`、載っている人がその PR だけ任せるなら `force-autofix` を付ける。

自動マージ (`run-merge`、install.sh の `--auto-merge`) は CI Gate が通り approve した PR を agent App のトークンでマージする。
人がコンフリクトを解消しただけの push ではレビューを飛ばすので、reviewer の最新の判定が approve ならマージする。
bot (エージェント) が解消したマージは、解消で base の変更を捨てていないかを見るためレビューし直す。
PR 1 件だけ止めるなら `skip-automerge` を付ける (`prototype` ラベルと draft の PR もマージしない)。

### lockfile / 生成物の作り直し

エージェントは依存を入れずに編集するので、lockfile や生成物 (Unity の `.meta`、Prisma の出力など) は CI が作り直す。
作り直しに要るツール (`node_modules`、Unity Editor、DB) を持つ利用側のジョブで、作り直しのコマンドの直後に
`actions/regen-diff` を呼ぶ。

- `app-id` / `app-private-key` に agent App を渡すと、差分が出たらその場で PR の head に `[regen] ...` のコミットを
  push する。push が起こした次の run が生成物を含めてレビュー・lint・test をやり直すので、呼び出し側の
  `concurrency` (`cancel-in-progress: true`) でその run は取り消される。他のジョブは止めずに並行で走らせてよい。
  取り消されずに残った CI Gate は、作り直す前のコミットを検証した run として落とす (積み直しはしない)。
- 渡さないときは、差分が patch として artifact に上がり、CI Gate が全ジョブの完了後に PR の head に 1 コミットで
  積んで push し、その run は落とす。push は agent App のトークンで行うので次の run がそのコミットを検証する。
- agent App が無いときや fork の PR、pull_request 以外のイベントでは push せずに落とすだけなので、手元で作り直して
  コミットする。

```yaml
  lint:
    steps:
      - uses: actions/checkout@v6
      - uses: omni-stove/.github/actions/setup-pnpm-node@main
        with:
          frozen-lockfile: false
      - run: pnpm prisma generate
      - uses: omni-stove/.github/actions/regen-diff@main
        with:
          pathspec: |
            pnpm-lock.yaml
            src/generated
          app-id: ${{ secrets.AGENT_GH_APP_ID }}
          app-private-key: ${{ secrets.AGENT_GH_APP_PRIVATE_KEY }}
      - run: pnpm lint
  unity-test:
    steps:
      - uses: game-ci/unity-test-runner@v4
      - uses: omni-stove/.github/actions/regen-diff@main
        if: ${{ !cancelled() }}
        with:
          pathspec: '*.meta'
```

- 落ちうるステップの後に置くなら `if: ${{ !cancelled() }}` を付ける (前のステップが落ちても差分を残す)。
- `pathspec` はジョブ間で重ねない。同じコミットから作った patch を順に当てるので、重なると衝突する。
- matrix のジョブでは `name` をジョブごとに変える。
- その場の push は、PR のコードを実行したジョブで agent App のトークンを使う。ジョブの作業ツリーとは別のディレクトリに
  patch を作ったコミットを取り直して当てるので、checkout は既定のままでよい。
- install.sh は pnpm のリポジトリの `lint` ジョブに `pnpm-lock.yaml` の分を書く (新しく作るときだけ。既存の `lint` ジョブには `todo` を出す)。
- `[regen]` が head なのにまた差分が出たら (生成が実行のたびに違う結果を出す) push しない。

`fix-request.yml` (install.sh の `--fix` が入れる) は、`workflow_dispatch` で渡した PR を依頼文のとおりにエージェントに
直させる。CI Gate の自動修正と同じく base をマージしてコンフリクトを解消してから直し、`[agent-request] ...` のコミットを
push する。コンフリクトしている PR は GitHub が CI を起動しないので、自動修正もコンフリクトの解消もこれで頼む。
依頼文に加え、PR の head で最後に落ちた run の失敗ログと未解決のレビュー指摘を文脈として渡す。自動修正の連続上限では止めない。

```sh
gh workflow run fix-request.yml -f pr-number=12 -f request='base とのコンフリクトを解消する'
```

agent など外から API (`POST /repos/{owner}/{repo}/actions/workflows/fix-request.yml/dispatches`) で起動するときは、
そのトークンに **Actions: Read and write** が要る。run の名前は `fix-request #<PR 番号>` で、agent はこれでどの PR の
修正が実行中かを見分ける。

`unblock.yml` (install.sh の `--unblock`) は Issue が閉じたら、それを待っていた sub-issue (blocked by で待ち合わせた
Worker のラベルの無いもの) に `bug` / `implementation` を付けて Issue Worker に着手させる。`workflow_dispatch` で
親 Issue を指定して (空ならすべての親を) 見直せる。ラベルは agent App が付けるので、`issue-worker.yml` で
`allowed-bots: ""` や `allowed-users` を指定しているなら agent App の bot login を足す。

`planner.yml` は Issue に `planning` ラベルが付いたら依頼を Issue Worker 向けの Issue に分割する計画を立て、Issue に
コメントする (`webhook-url` を渡せば agent にも POST する)。未決の点が無ければ agent App で起票する。install.sh はまだ呼び出し workflow とラベルを
作らないので、呼び出し側に `planner.yml` のヘッダーコメントの workflow を書き、`gh label create planning` で作る。
agent が型として取り込む JSON Schema は `schemas/` に置いている。

ruleset / branch protection の必須チェックには `ci / CI Gate` (`ci` は呼び出し側の job 名) だけを登録する。
Lint / Test / Review の個別ジョブは登録しない (スキップ時に pending のまま残るため)。

## 開発

```sh
make setup   # mise のツールと skill-kit を入れる
make lint    # shellcheck + actionlint
make test    # bats (install.bats / skill.bats と actions/*/*.bats)
```
