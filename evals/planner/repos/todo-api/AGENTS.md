# Code rules

- テストは vitest。ルートごとに `*.test.ts` を同じディレクトリに置き、`createApp()` にメモリ上の SQLite (`:memory:`) を渡して叩く。
- DB のスキーマを変えるときは `src/migrations/` に次の番号の SQL を足す。既存のマイグレーションは書き換えない。
- 環境変数は `src/config.ts` でだけ読む。
