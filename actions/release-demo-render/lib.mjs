/**
 * release-demo の撮影と組み立てで使う、ブラウザにも ffmpeg にも触らない関数。
 * render.mjs から使い、lib.test.mjs で検証する。
 */

/** 言語ごとの、最初と最後のカードの既定の文言。 */
const DEFAULT_TEXTS = {
  ja: { intro: "このリリースの変更", outro: "詳しくはリリースノートをご覧ください" },
  en: { intro: "What's new in this release", outro: "See the release notes for details" },
};

/**
 * 最初と最後のカードの文言を返す。設定の look.intro / look.outro があればそれ、無ければ言語の既定 (知らない言語は英語)。
 * @param {{look: {intro: string, outro: string}, audience: {language: string}}} config
 * @returns {{intro: string, outro: string}}
 */
export function cardTexts(config) {
  const lang = (config.audience?.language || "ja").toLowerCase().split(/[-_]/)[0];
  const fallback = DEFAULT_TEXTS[lang] ?? DEFAULT_TEXTS.en;
  return {
    intro: config.look?.intro || fallback.intro,
    outro: config.look?.outro || fallback.outro,
  };
}

/**
 * surface の URL からの相対パスを、同じ origin の絶対 URL にする。
 * 台本はエージェントが PR の本文やコードを読んで書くので、設定の surface の外へは行かせない。
 * @param {string} surfaceUrl 設定の surface の url
 * @param {string} path / で始まるパス
 * @returns {string}
 * @throws {Error} / で始まらないか、origin が変わるとき
 */
export function resolveSurfaceUrl(surfaceUrl, path) {
  if (!path.startsWith("/") || path.startsWith("//")) {
    throw new Error(`パスは / で始める (got: ${path})`);
  }
  const base = new URL(surfaceUrl);
  const url = new URL(path, base);
  if (url.origin !== base.origin) {
    throw new Error(`surface の外の URL には行かない (${url.origin})`);
  }
  return url.href;
}

/**
 * 台本のシーンを撮影する surface を設定から引く。
 * @param {{surface: {repo: string, url: string}[]}} config
 * @param {string} repo シーンの surface
 * @returns {{repo: string, url: string, login: object | null}}
 * @throws {Error} 設定に無い surface のとき
 */
export function findSurface(config, repo) {
  const surface = config.surface.find((s) => s.repo === repo);
  if (!surface) throw new Error(`surface ${repo || "(空)"} が設定に無い`);
  return surface;
}

/**
 * カードを出す秒数。要点が多いほど読む時間をとる。
 * @param {{points?: string[], diagram?: string[]}} card
 * @returns {number}
 */
export function cardSeconds(card) {
  return 3 + 0.8 * (card.points?.length ?? 0) + 0.4 * (card.diagram?.length ?? 0);
}

/**
 * wait の操作で待つミリ秒。数でなければ 1000、5000 を超えたら 5000。
 * @param {string} value
 * @returns {number}
 */
export function waitMillis(value) {
  const n = Number.parseInt(value, 10);
  if (!Number.isFinite(n) || n < 0) return 1000;
  return Math.min(n, 5000);
}

/**
 * ブランドの色として使える値か。CSS に入れるので、色の書き方だけを通す。
 * @param {string} color
 * @returns {string} 使えればそのまま、使えなければ既定の色
 */
export function safeColor(color) {
  return /^(#[0-9a-fA-F]{3,8}|[a-zA-Z]+|(rgb|hsl)a?\([0-9.,%\s]+\))$/.test(color ?? "") ? color : "#2563eb";
}

/**
 * yuv420p で書き出せるよう偶数に丸めた動画の大きさ。
 * @param {{width: number, height: number}} viewport
 * @returns {{width: number, height: number}}
 */
export function frameSize(viewport) {
  const even = (n) => Math.max(2, Math.floor(n / 2) * 2);
  return { width: even(viewport.width), height: even(viewport.height) };
}

/**
 * 1 つの区間を同じ形式 (h264、30fps、無音) の mp4 にする ffmpeg の引数。
 * @param {{kind: "image" | "video", input: string, seconds?: number, start?: number}} segment
 *   image は静止画を seconds 秒、video は録画を start 秒目から
 * @param {{width: number, height: number}} size
 * @param {string} output
 * @returns {string[]}
 */
export function segmentArgs(segment, size, output) {
  const { width: w, height: h } = size;
  const fit = `scale=${w}:${h}:force_original_aspect_ratio=decrease,pad=${w}:${h}:(ow-iw)/2:(oh-ih)/2:white,setsar=1`;
  const encode = ["-an", "-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p", "-r", "30", output];
  if (segment.kind === "image") {
    const s = segment.seconds;
    const fades = `fade=t=in:st=0:d=0.3,fade=t=out:st=${(s - 0.3).toFixed(2)}:d=0.3`;
    return ["-y", "-loop", "1", "-framerate", "30", "-t", s.toFixed(2), "-i", segment.input, "-vf", `${fit},${fades},format=yuv420p`, ...encode];
  }
  const start = Math.max(0, segment.start ?? 0).toFixed(2);
  return ["-y", "-ss", start, "-i", segment.input, "-vf", `${fit},fps=30,fade=t=in:st=0:d=0.3,format=yuv420p`, ...encode];
}

/**
 * ffmpeg の concat demuxer に渡す一覧の中身。
 * @param {string[]} files 絶対パス
 * @returns {string}
 */
export function concatList(files) {
  return files.map((f) => `file '${f.replaceAll("'", "'\\''")}'`).join("\n") + "\n";
}
