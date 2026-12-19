// Only the ranked vocabulary crosses the native bridge. Never forward raw turns.
export type DictationSource = {
  model?: string;
  repository?: string;
  branch?: string;
  title?: string;
  visible?: string[];
  recent?: string[];
};

const sensitive =
  /(?:bearer\s|pass(?:word|wd)|credential|secret|api[-_ ]?key|access[-_ ]?token|private key|authorization:|\bsk-|gh[pousr]_|github_pat_|xox[baprs]-|-----BEGIN)/i;
const ordinary = new Set(
  "ok words live about after again also before being build check could doing first from going have here into just like make more need only other really right should some something still that their them then there these they thing think this those through using want what when where which while with would your here open show test testing does will were much than been over works please let's".split(
    " ",
  ),
);
const canonical = new Map(
  [
    "SlopZooka",
    "visionOS",
    "macOS",
    "iOS",
    "SwiftUI",
    "WebKit",
    "Codex",
    "OpenAI",
    "GPT",
    "Astra",
    "GitHub",
    "pnpm",
    "Whisper",
    "Parakeet",
    "SpeechAnalyzer",
    "SpeechTranscriber",
    "DictationTranscriber",
    "TypeScript",
    "Xcode",
    "JavaScript",
    "ChatGPT",
    "Dictation",
    "Transcriber",
    "Apple",
    "worktree",
  ].map((word) => [word.toLowerCase(), word]),
);

function clean(text: string) {
  return text
    .slice(0, 4096)
    .split(/\r?\n/)
    .filter((line) => !sensitive.test(line))
    .join(" ")
    .replace(/\S*(?:@|:\/\/|[=?&]|[a-zA-Z0-9]{24,}|\d{7,})\S*/g, " ");
}

export function dictationHints(source: DictationSource): string[] {
  const scores = new Map<
    string,
    { word: string; score: number; count: number }
  >();
  function add(word: string, score: number) {
    word = word.trim();
    if (
      !word ||
      word.length > 56 ||
      sensitive.test(word) ||
      !/^[\p{L}][\p{L}\p{N} ._+/-]*$/u.test(word)
    )
      return;
    const key = word.toLowerCase();
    if (ordinary.has(key)) return;
    const old = scores.get(key);
    scores.set(key, {
      word: canonical.get(key) ?? (old && old.score >= score ? old.word : word),
      score: Math.max(score, old?.score ?? 0),
      count: (old?.count ?? 0) + 1,
    });
  }
  function scan(text: string, weight: number) {
    const words =
      clean(text).match(/[\p{L}][\p{L}\p{N}]*(?:[._-][\p{L}\p{N}]+)*/gu) ?? [];
    for (const word of words.slice(0, 240)) {
      const known = canonical.has(word.toLowerCase());
      const identifier = /[a-z][A-Z]|[A-Z]{2}|[0-9._-]/.test(word);
      if (known || identifier || word.length >= 4)
        add(
          word,
          weight + (known ? 38 : identifier ? 32 : /^[A-Z]/.test(word) ? 9 : 0),
        );
    }
  }
  const model = clean(source.model ?? "").trim();
  const normalized = model.replace(
    /^gpt[- ]?(\d+)(?:\.(\d+))?[- ]?([a-z]+)?$/i,
    (_, major, minor, family) =>
      "GPT-" +
      major +
      (minor ? "." + minor : "") +
      (family
        ? " " + family[0].toUpperCase() + family.slice(1).toLowerCase()
        : ""),
  );
  add(normalized, 120);
  scan(normalized, 70);
  const repo =
    clean(source.repository ?? "")
      .trim()
      .split("/")
      .at(-1) ?? "";
  add(repo, 110);
  const branch = source.branch ?? "";
  if (!sensitive.test(branch)) {
    if (
      clean(branch) === branch ||
      /^slz\/codex-\d{4}-\d{2}-\d{2}-\d{9}-\d{6}$/.test(branch)
    )
      add(branch, 100);
    scan(branch.replace(/[\d-]{7,}/g, " ").replace(/[-_/]/g, " "), 55);
  }
  const title = clean(source.title ?? "").trim();
  if (title.split(/\s+/).length <= 3) add(title, 96);
  scan(title, title.length > 100 ? 23 : 36);
  for (const text of source.visible?.slice(-24) ?? []) scan(text, 28);
  for (const [i, text] of (source.recent?.slice(-8).reverse() ?? []).entries())
    scan(text, 22 - i * 2);
  const rank = (v: { score: number; count: number }) =>
    v.score + Math.min(15, (v.count - 1) * 4);
  return Array.from(scores.values())
    .filter((value) => rank(value) >= 36)
    .sort((a, b) => rank(b) - rank(a))
    .slice(0, 40)
    .map((x) => x.word);
}
