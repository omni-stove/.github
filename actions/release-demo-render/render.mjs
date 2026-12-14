/**
 * release-demo の台本から動画を作る。actions/release-demo-render から呼ばれる。
 *
 * ui のシーンは Playwright で surface を操作して録画し、字幕・強調の枠・カーソルを画面に重ねる。
 * card のシーンと、撮影に失敗した ui のシーンは templates/card.html を静止画に書き出す。
 * 最初と最後にカードを足し、ffmpeg で同じ形式にそろえてつなぐ。
 *
 * 出力 (OUT_DIR): demo.mp4 / poster.jpg / demo.gif / fallbacks.json ([{scene, error}]、カードに差し替えた ui のシーン)
 *
 * 入力 (環境変数):
 *   CONFIG   actions/release-demo-config の config
 *   RESULT   actions/release-demo-check の result (script・version を使う)
 *   OUT_DIR / GITHUB_WORKSPACE (look.logo が repo のパスのとき)
 *   RELEASE_DEMO_STORAGE_STATE   Playwright の storageState の JSON。あれば全ての surface でこれを使う
 *   RELEASE_DEMO_LOGIN_USERNAME / RELEASE_DEMO_LOGIN_PASSWORD   surface の login で入力する値
 */
import { chromium } from "playwright";
import { spawnSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync, existsSync, realpathSync } from "node:fs";
import { join, resolve, extname, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import {
  cardTexts, resolveSurfaceUrl, findSurface, cardSeconds, waitMillis, safeColor, frameSize, segmentArgs, concatList,
} from "./lib.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const config = JSON.parse(process.env.CONFIG);
const result = JSON.parse(process.env.RESULT);
const script = result.script;
const outDir = resolve(process.env.OUT_DIR);
const work = join(outDir, "work");
mkdirSync(work, { recursive: true });

const size = frameSize(config.capture.viewport);
const viewport = size;
const color = safeColor(config.look.color);
const texts = cardTexts(config);
const logo = logoSource(config.look.logo);
const cardHtml = readFileSync(join(here, "templates/card.html"), "utf8");
const STEP_TIMEOUT = 8000;

function ffmpeg(args) {
  const run = spawnSync("ffmpeg", ["-hide_banner", "-loglevel", "error", ...args], { encoding: "utf8" });
  if (run.status !== 0) throw new Error(`ffmpeg が失敗した: ${run.stderr.trim()}`);
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

/** 設定の look.logo を img の src にする。URL はそのまま、repo のパスは checkout の中のものだけ data URI にする。 */
function logoSource(logo) {
  if (!logo) return "";
  if (/^https?:\/\//.test(logo)) return logo;
  const workspace = realpathSync(process.env.GITHUB_WORKSPACE || process.cwd());
  const file = resolve(workspace, logo);
  if (!existsSync(file) || !realpathSync(file).startsWith(workspace + "/")) {
    console.log(`::warning::look.logo が checkout の中に無いので出さない: ${logo}`);
    return "";
  }
  const types = { ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".svg": "image/svg+xml", ".webp": "image/webp" };
  const type = types[extname(file).toLowerCase()] ?? "image/png";
  return `data:${type};base64,${readFileSync(file).toString("base64")}`;
}

/**
 * surface にログインした storageState を返す。ログインが要らなければ undefined。
 * ログインの値は secrets からこの関数でだけ読み、台本からは参照させない。
 */
async function signIn(browser, surface) {
  if (process.env.RELEASE_DEMO_STORAGE_STATE) return JSON.parse(process.env.RELEASE_DEMO_STORAGE_STATE);
  if (!surface.login) return undefined;
  const { RELEASE_DEMO_LOGIN_USERNAME: username, RELEASE_DEMO_LOGIN_PASSWORD: password } = process.env;
  if (!username || !password) {
    throw new Error("surface に login があるが、secrets の RELEASE_DEMO_LOGIN_USERNAME / RELEASE_DEMO_LOGIN_PASSWORD が無い");
  }
  const context = await browser.newContext({ viewport });
  try {
    const page = await context.newPage();
    await page.goto(surface.login.url, { waitUntil: "load", timeout: 30000 });
    await page.locator(surface.login.username).first().fill(username, { timeout: 15000 });
    await page.locator(surface.login.password).first().fill(password, { timeout: 15000 });
    await page.locator(surface.login.submit).first().click({ timeout: 15000 });
    await page.waitForLoadState("networkidle", { timeout: 15000 }).catch(() => {});
    await sleep(1500);
    if (await page.locator(surface.login.password).first().isVisible().catch(() => false)) {
      throw new Error("ログインできなかった (送信のあともパスワードの入力欄が出ている)");
    }
    return await context.storageState();
  } finally {
    await context.close();
  }
}

/** 字幕・強調の枠・カーソルを画面に重ねる。遷移で消えるので、操作のたびに呼び直す。 */
async function overlay(page, state) {
  await page.evaluate((s) => {
    let host = document.getElementById("__release_demo");
    if (!host) {
      host = document.createElement("div");
      host.id = "__release_demo";
      host.style.cssText = "position:fixed;inset:0;pointer-events:none;z-index:2147483647;";
      const root = host.attachShadow({ mode: "open" });
      root.innerHTML = `<style>
        .cap{position:absolute;left:50%;bottom:4%;transform:translateX(-50%);max-width:84%;display:flex;flex-direction:column;
          align-items:center;gap:8px;font-family:"Noto Sans CJK JP","Noto Sans JP","Hiragino Sans",Arial,sans-serif}
        .title{background:var(--brand);color:#fff;font-size:15px;font-weight:700;padding:4px 12px;border-radius:999px}
        .text{background:rgba(15,23,42,.86);color:#fff;font-size:24px;line-height:1.45;padding:10px 20px;border-radius:12px;text-align:center}
        .hl{position:absolute;border:4px solid var(--brand);border-radius:10px;box-shadow:0 0 0 9999px rgba(15,23,42,.25);
          transition:all .35s ease;opacity:0}
        .cursor{position:absolute;width:22px;height:22px;margin:-11px 0 0 -11px;border-radius:50%;background:rgba(255,255,255,.9);
          border:3px solid var(--brand);box-shadow:0 2px 8px rgba(0,0,0,.35);transition:left .6s ease,top .6s ease;opacity:0}
      </style><div class="hl"></div><div class="cursor"></div><div class="cap"><div class="title"></div><div class="text"></div></div>`;
      document.documentElement.appendChild(host);
    }
    const root = host.shadowRoot;
    host.style.setProperty("--brand", s.color);
    root.querySelector(".title").textContent = s.title;
    root.querySelector(".text").textContent = s.caption;
    root.querySelector(".text").style.display = s.caption ? "" : "none";
    const hl = root.querySelector(".hl");
    if (s.highlight) {
      const pad = 6;
      Object.assign(hl.style, {
        left: `${s.highlight.x - pad}px`, top: `${s.highlight.y - pad}px`,
        width: `${s.highlight.width + pad * 2}px`, height: `${s.highlight.height + pad * 2}px`, opacity: "1",
      });
    } else {
      hl.style.opacity = "0";
    }
    const cursor = root.querySelector(".cursor");
    if (s.cursor) {
      Object.assign(cursor.style, { left: `${s.cursor.x}px`, top: `${s.cursor.y}px`, opacity: "1" });
    }
  }, { color, ...state });
}

async function settle(page) {
  await page.waitForLoadState("networkidle", { timeout: 5000 }).catch(() => {});
}

/** 台本の 1 つの操作を行う。要素を使う操作では、先にカーソルを要素へ動かす。 */
async function act(page, step, surface, show) {
  const locator = step.selector ? page.locator(step.selector).first() : null;
  const needs = ["click", "fill", "hover", "select", "scroll"].includes(step.action);
  if (needs && !locator) throw new Error(`${step.action} に selector が無い`);
  if (locator && step.action !== "goto" && step.action !== "wait") {
    await locator.scrollIntoViewIfNeeded({ timeout: STEP_TIMEOUT });
    const box = await locator.boundingBox();
    if (box) {
      await show({ cursor: { x: box.x + box.width / 2, y: box.y + box.height / 2 }, highlight: null });
      await sleep(700);
    }
  }
  switch (step.action) {
    case "click":
      await locator.click({ timeout: STEP_TIMEOUT });
      await settle(page);
      break;
    case "fill":
      await locator.fill("", { timeout: STEP_TIMEOUT });
      await locator.pressSequentially(step.value, { delay: 60, timeout: STEP_TIMEOUT * 2 });
      break;
    case "press":
      if (locator) await locator.press(step.value, { timeout: STEP_TIMEOUT });
      else await page.keyboard.press(step.value);
      await settle(page);
      break;
    case "hover":
      await locator.hover({ timeout: STEP_TIMEOUT });
      break;
    case "select":
      await locator.selectOption(step.value, { timeout: STEP_TIMEOUT });
      break;
    case "scroll":
      break;
    case "wait":
      await sleep(waitMillis(step.value));
      break;
    case "goto":
      await page.goto(resolveSurfaceUrl(surface.url, step.value), { waitUntil: "load", timeout: 30000 });
      await settle(page);
      break;
    default:
      throw new Error(`知らない操作 ${step.action}`);
  }
}

/** ui のシーンを録画し、録画のファイルと、読み込みを除いて使い始める秒を返す。 */
async function capture(browser, scene, index, states) {
  const surface = findSurface(config, scene.surface);
  const state = states.get(surface.repo);
  if (state instanceof Error) throw state;
  const url = resolveSurfaceUrl(surface.url, scene.path);
  const dir = join(work, `scene-${index}`);
  const context = await browser.newContext({ viewport, storageState: state, recordVideo: { dir, size } });
  let page;
  try {
    page = await context.newPage();
    const opened = Date.now();
    await page.goto(url, { waitUntil: "load", timeout: 30000 });
    await settle(page);
    let current = { title: scene.title, caption: scene.caption, highlight: null, cursor: null };
    const show = async (change) => {
      current = { ...current, ...change };
      await overlay(page, current);
    };
    await show({});
    const start = (Date.now() - opened) / 1000;
    await sleep(1500);
    for (const step of scene.steps) {
      await show({ caption: step.caption || scene.caption });
      await act(page, step, surface, show);
      await show({});
      await sleep(1200);
    }
    if (scene.highlight) {
      const box = await page.locator(scene.highlight).first().boundingBox({ timeout: STEP_TIMEOUT });
      if (box) await show({ highlight: box, caption: scene.caption });
      await sleep(2200);
    } else {
      await show({ caption: scene.caption });
      await sleep(1000);
    }
    const video = page.video();
    await context.close();
    return { file: await video.path(), start };
  } catch (error) {
    await context.close().catch(() => {});
    throw error;
  }
}

/** templates/card.html に中身を入れて静止画に書き出す。 */
async function card(browser, data, file) {
  const page = await browser.newPage({ viewport });
  try {
    await page.setContent(cardHtml, { waitUntil: "load" });
    await page.evaluate((d) => {
      document.documentElement.style.setProperty("--brand", d.color);
      const show = (id, value) => {
        const el = document.getElementById(id);
        el.hidden = !value;
        return el;
      };
      if (d.type === "scene") {
        show("scene", true);
        if (d.logo) show("scene-logo", true).src = d.logo;
        document.getElementById("title").textContent = d.title;
        const list = document.getElementById("points");
        for (const p of d.points) list.appendChild(document.createElement("li")).textContent = p;
        const flow = show("flow", d.diagram.length > 0);
        d.diagram.forEach((label, i) => {
          if (i > 0) flow.appendChild(Object.assign(document.createElement("div"), { className: "arrow", textContent: "→" }));
          flow.appendChild(Object.assign(document.createElement("div"), { className: "box", textContent: label }));
        });
      } else {
        show("full", true);
        if (d.logo) show("full-logo", true).src = d.logo;
        document.getElementById("lead").textContent = d.lead;
        show("version", d.version).textContent = d.version;
        show("headline", d.headline).textContent = d.headline;
      }
    }, { color, logo, ...data });
    await page.evaluate(() => document.fonts.ready);
    await page.waitForLoadState("networkidle", { timeout: 5000 }).catch(() => {});
    await page.screenshot({ path: file });
  } finally {
    await page.close();
  }
}

async function main() {
  const browser = await chromium.launch();
  const segments = [];
  const fallbacks = [];
  try {
    const states = new Map();
    for (const surface of config.surface) {
      if (!script.scenes.some((s) => s.kind === "ui" && s.surface === surface.repo)) continue;
      states.set(surface.repo, await signIn(browser, surface).catch((e) => e));
    }

    const intro = join(work, "intro.png");
    await card(browser, { type: "full", lead: texts.intro, version: result.version, headline: script.headline }, intro);
    segments.push({ kind: "image", input: intro, seconds: 3.5 });

    for (const [i, scene] of script.scenes.entries()) {
      if (scene.kind === "ui") {
        try {
          const { file, start } = await capture(browser, scene, i, states);
          segments.push({ kind: "video", input: file, start, scene: i });
          continue;
        } catch (error) {
          const message = String(error?.message ?? error).split("\n")[0];
          console.log(`::warning::シーン ${i} (${scene.title}) を撮れなかったのでカードにする: ${message}`);
          fallbacks.push({ scene: i, error: message });
        }
      }
      const file = join(work, `card-${i}.png`);
      await card(browser, { type: "scene", title: scene.title, points: scene.points, diagram: scene.diagram }, file);
      segments.push({ kind: "image", input: file, seconds: cardSeconds(scene), scene: i });
    }

    const outro = join(work, "outro.png");
    await card(browser, { type: "full", lead: texts.outro, version: "", headline: "" }, outro);
    segments.push({ kind: "image", input: outro, seconds: 3 });
  } finally {
    await browser.close();
  }

  const files = segments.map((segment, i) => {
    const file = join(work, `segment-${String(i).padStart(2, "0")}.mp4`);
    ffmpeg(segmentArgs(segment, size, file));
    return file;
  });
  writeFileSync(join(work, "list.txt"), concatList(files));
  ffmpeg(["-y", "-f", "concat", "-safe", "0", "-i", join(work, "list.txt"), "-c", "copy", "-movflags", "+faststart", join(outDir, "demo.mp4")]);

  // The poster and the GIF come from the first scene, which shows the release better than the intro card.
  const first = segments.findIndex((s) => s.scene !== undefined);
  const posterFrom = segments.findIndex((s) => s.kind === "video");
  const posterIndex = posterFrom >= 0 ? posterFrom : first;
  ffmpeg(["-y", "-ss", segments[posterIndex].kind === "video" ? "2.5" : "1", "-i", files[posterIndex],
    "-frames:v", "1", "-q:v", "2", join(outDir, "poster.jpg")]);
  ffmpeg(["-y", "-t", "6", "-i", files[first], "-vf",
    "fps=10,scale=640:-2:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer",
    "-loop", "0", join(outDir, "demo.gif")]);
  writeFileSync(join(outDir, "fallbacks.json"), JSON.stringify(fallbacks));
  console.log(`動画: ${segments.length} 区間 (カードに差し替え ${fallbacks.length})`);
}

main().catch((error) => {
  const message = `動画を作れなかった: ${error?.message ?? error}`;
  console.log(`::error::${message.split("\n")[0]}`);
  try {
    writeFileSync(join(process.env.RUNNER_TEMP || "/tmp", "release-demo-error"), `${message}\n`, { flag: "a" });
  } catch {}
  process.exit(1);
});
