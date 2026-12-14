#!/usr/bin/env bats
# lib.mjs の単体テスト (lib.test.mjs) を node --test で走らせる。ブラウザと ffmpeg を使う render.mjs は試さない。

@test "lib.test.mjs" {
  run node --test "${BATS_TEST_DIRNAME}/lib.test.mjs"
  echo "$output"
  [ "$status" -eq 0 ]
}
