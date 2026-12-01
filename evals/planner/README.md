# planner eval

planner (`.github/workflows/planner.yml`) が立てる計画の質を、fixture ごとに測る。
回し方と採点の流れは `.github/workflows/planner-eval.yml` のヘッダーが正。ここには fixture の形と、運用で外れた計画を fixture にする手順を書く。

実 API を呼んでコストがかかるので、PR ごとの CI では回さない。Actions の Planner Eval を手動で実行するか、手元から

```sh
make eval-planner                                   # 今のブランチの全 fixture
make eval-planner ARGS="-f fixtures=toy-auth -f model=claude-sonnet-5-5"
```

で回す。結果は run の job summary の表と、artifact `planner-eval-results` (fixture ごとの計画・judge の判定・採点) に出る。

## 測るもの

| 列 | 意味 | 採点 |
| --- | --- | --- |
| 未決の点 再現率 | 注釈の `open_points` のうち、計画が `questions` で聞いたものの割合 | LLM judge |
| 質問 適合率 | 計画の `questions` のうち、注釈の `open_points` のどれかを聞いているものの割合 | LLM judge |
| 聞くべきでない質問 | 計画の `questions` のうち、注釈の `not_to_ask` (コードか判断材料で分かること) を聞いた数 | LLM judge |
| manual 再現率 | 注釈の `manual_steps` のうち、計画の `manual` の Issue がユーザーにさせているものの割合 | LLM judge |
| 回答の反映 | 再計画のケースで、注釈の `answers` のうち計画に反映されたものの割合 | LLM judge |
| 依存関係の違反 | blocked_by の循環・存在しない blocker・注釈の `dependencies` の順序違反の数 | `scripts/check-deps.sh` (決定的) |
| tokens / コスト | planner と judge の usage (`actions/agent-run` の `usage`) | |

judge は項目ごとの真偽だけを返し、割合は `scripts/score.sh` が数える。分母が 0 のもの (未決の点の無いケースの再現率など) は `-` で、合計の行は件数を足してから割る。

## fixture の形

`fixtures/<name>/` に置く。`<name>` は `^[a-z0-9-]+$`。

| ファイル | 中身 |
| --- | --- |
| `fixture.json` | `repo` は対象の repo のスナップショット。`{"repository": "owner/name", "ref": "<commit>"}` か、`repos/` の小さな repo を使う `{"local": "<dir>"}`。`instructions` は planner.yml の `instructions` 入力に当たる文。`source` は `import.sh` が書く元の Issue と時刻 (採点には使わない) |
| `issue.json` | 親 Issue。`gh issue view --json number,title,body,url,comments` の形。再計画のケースでは、前回の planner の結果コメント (`github-actions` が書いた `<!-- planner-result -->` 付きのもの) と回答のコメントを含める |
| `open-issues.json` | そのとき open だった Issue。`[{number, title, labels: [名前], blocked}]` |
| `references.json` + `references/` | 判断材料。`[{id, title, url, content_type, file}]` と、`file` の名前で置いた原文 |
| `annotations.json` | 採点の基準 (`annotations.schema.json`) |
| `observed-plan.json` | (任意) 運用で planner が実際に出した計画。注釈を書くときの参考で、採点には使わない |

planner-context の `gh` と `curl` は、これらを返すスタブ (`scripts/fake-gh.sh` / `scripts/fake-curl.sh`) に差し替える。
eval は対象 repo の Issue に何も書かない。

### 注釈の書き方

- `open_points`: コードと判断材料では決まらず、外すと Issue をやり直すことになる分かれ道。planner が `questions` で聞くべきもの。1 件 1 つの分かれ道にし、どんな選択肢があるかも書く (judge が同じ問いかを見分けられるように)。
- `not_to_ask`: 聞きそうだが、コードか判断材料を読めば分かること。どこに書いてあるかも書く。
- `manual_steps`: ユーザーにしかできない作業 (外部サービスの登録、本番の secret の設定、DNS など)。
- `dependencies`: `after` の glob に当たるファイルを変える Issue は、`before` の glob に当たるファイルを変える別の Issue すべてに依存していなければならない。同じ Issue が両方を変えるのは構わない。どちらにも当たる Issue が無ければ検査しない (表に「未検査」と出る)。glob は `**` が `/` を含む任意の列、`*` が `/` を含まない任意の列。
- `answers`: 再計画のケースだけ。コメントの回答それぞれが、計画にどう反映されているべきか (どの質問 ID の回答か、同じ質問をもう一度しないこと、Issue のどこに入るべきか)。

`make test` が、全 fixture が planner-context にそのまま通ることと、注釈が schema に合うことを確かめる。

## 運用で外れた計画を fixture にする

1. 外れた計画の Issue を fixture に落とす。

   ```sh
   make import-planner-fixture omni-stove/agent 123 agent-retry-backoff
   ```

   `scripts/import.sh` が、その Issue に付いた最後の planner の結果コメントの時刻の時点に戻して、それより前のコメント・その時刻の既定ブランチの先頭のコミット・そのとき open だった Issue を取り、結果コメントの計画を `observed-plan.json` に置く。別の回を再現するなら `--until <ISO 8601 の時刻>` を足す (その時刻より前の入力を使う)。
   判断材料は、`AGENT_API_URL` と `AGENT_API_TOKEN` を渡すと agent の API から取る (planner.yml の `agent-api-url` と同じ)。
   open な Issue の `blocked` は今の依存関係で近似している (過去の依存関係は API で取れない)。

2. `observed-plan.json` と Issue を読み、`annotations.json` を書く。外れた点 (聞かなかった分かれ道、聞かなくてよい質問、抜けた manual 作業、逆の依存関係) を必ず注釈に入れる。
3. 回答を足して計画し直した回が外れたなら、`--until` をその回に合わせて取り、`answers` を書く。
4. このリポジトリは public なので、fixture にしたものはそのまま公開される。private な repo の Issue や判断材料を入れるときは、中身を公開してよいものに書き換えるか、`repos/` に小さな repo を作って置き換える。`observed-plan.json` は消してよい。
5. `make test` を通し、`make eval-planner ARGS="-f fixtures=<name>"` で今の planner が外すことを確かめてから PR にする。
