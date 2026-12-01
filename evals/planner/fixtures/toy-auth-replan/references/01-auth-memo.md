# ログインの方針 (メモ)

- ログインは GitHub の OAuth (OAuth App)。自前のパスワードは持たない。
- 使えるのは GitHub の org `omni-example` のメンバーだけ。
- コールバック URL は https://todo.example.com/auth/callback 。
- ログアウトのリンクを画面の右上に置く。
