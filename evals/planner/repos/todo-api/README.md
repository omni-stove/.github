# todo-api

チームで共有するタスク管理の API と、それを使う簡単な画面 (`src/routes/pages.ts` がサーバー側で HTML を返す)。

## 動かす

```sh
pnpm install
pnpm dev    # http://localhost:3000
pnpm test
```

設定は環境変数で渡す (`src/config.ts`)。

| 変数 | 既定値 | 用途 |
| --- | --- | --- |
| `PORT` | `3000` | 待ち受けるポート |
| `DATABASE_PATH` | `./data/todo.db` | SQLite のファイル |
| `SESSION_SECRET` | (必須) | セッション cookie の署名鍵 |

## 本番

Fly.io の 1 台のマシンで動かしている (`fly.toml`)。SQLite は Fly の volume に置く。
環境変数のうち秘密のものは `fly secrets set NAME=value` で設定する (リポジトリの管理者だけができる)。
`main` に入ると GitHub Actions が `fly deploy` する。

## マイグレーション

`src/migrations/` の SQL を番号順に、起動時に `src/db.ts` が流す。適用済みの番号は `schema_migrations` に残る。
