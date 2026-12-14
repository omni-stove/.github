import { test } from "node:test";
import assert from "node:assert/strict";
import {
  cardTexts, resolveSurfaceUrl, findSurface, cardSeconds, waitMillis, safeColor, frameSize, segmentArgs, concatList,
} from "./lib.mjs";

test("cardTexts は設定の文言を優先し、無ければ言語の既定、知らない言語は英語にする", () => {
  assert.deepEqual(cardTexts({ look: { intro: "新機能", outro: "" }, audience: { language: "ja" } }),
    { intro: "新機能", outro: "詳しくはリリースノートをご覧ください" });
  assert.equal(cardTexts({ look: {}, audience: { language: "en-US" } }).intro, "What's new in this release");
  assert.equal(cardTexts({ look: {}, audience: { language: "fr" } }).outro, "See the release notes for details");
});

test("resolveSurfaceUrl は同じ origin のパスだけを通す", () => {
  assert.equal(resolveSurfaceUrl("https://app.example.com/base", "/settings?tab=1"), "https://app.example.com/settings?tab=1");
  assert.throws(() => resolveSurfaceUrl("https://app.example.com", "https://evil.example/"), /\/ で始める/);
  assert.throws(() => resolveSurfaceUrl("https://app.example.com", "//evil.example/x"), /\/ で始める/);
  assert.throws(() => resolveSurfaceUrl("https://app.example.com", "settings"), /\/ で始める/);
});

test("findSurface は設定に無い surface を断る", () => {
  const config = { surface: [{ repo: "o/web", url: "https://a" }] };
  assert.equal(findSurface(config, "o/web").url, "https://a");
  assert.throws(() => findSurface(config, "o/api"), /o\/api が設定に無い/);
});

test("cardSeconds と waitMillis", () => {
  assert.equal(cardSeconds({ points: ["a", "b"], diagram: [] }), 4.6);
  assert.equal(waitMillis("800"), 800);
  assert.equal(waitMillis("99999"), 5000);
  assert.equal(waitMillis("x"), 1000);
});

test("safeColor は色の書き方だけを通す", () => {
  assert.equal(safeColor("#ff6a00"), "#ff6a00");
  assert.equal(safeColor("rgb(1, 2, 3)"), "rgb(1, 2, 3)");
  assert.equal(safeColor("red;background:url(x)"), "#2563eb");
});

test("frameSize は偶数に丸める", () => {
  assert.deepEqual(frameSize({ width: 1281, height: 721 }), { width: 1280, height: 720 });
});

test("segmentArgs は静止画を秒数ぶん、録画を start 秒目から同じ形式にする", () => {
  const image = segmentArgs({ kind: "image", input: "c.png", seconds: 3 }, { width: 1280, height: 720 }, "o.mp4");
  assert.deepEqual(image.slice(0, 8), ["-y", "-loop", "1", "-framerate", "30", "-t", "3.00", "-i"]);
  assert.match(image.join(" "), /fade=t=out:st=2\.70:d=0\.3/);
  const video = segmentArgs({ kind: "video", input: "v.webm", start: 1.234 }, { width: 1280, height: 720 }, "o.mp4");
  assert.deepEqual(video.slice(0, 5), ["-y", "-ss", "1.23", "-i", "v.webm"]);
  assert.equal(video.at(-1), "o.mp4");
});

test("concatList は ' をエスケープする", () => {
  assert.equal(concatList(["/a/b.mp4", "/a/it's.mp4"]), "file '/a/b.mp4'\nfile '/a/it'\\''s.mp4'\n");
});
