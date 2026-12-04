import katex from "katex";
import hljs from "highlight.js/lib/core";
import bash from "highlight.js/lib/languages/bash";
import javascript from "highlight.js/lib/languages/javascript";
import json from "highlight.js/lib/languages/json";
import python from "highlight.js/lib/languages/python";
import swift from "highlight.js/lib/languages/swift";
import typescript from "highlight.js/lib/languages/typescript";

for (const [name, grammar] of Object.entries({
  bash,
  javascript,
  json,
  python,
  swift,
  typescript,
}))
  hljs.registerLanguage(name, grammar);

export const rich = {
  highlight(source: string, language: string): string | undefined {
    return hljs.getLanguage(language)
      ? hljs.highlight(source, { language, ignoreIllegals: true }).value
      : undefined;
  },
  math(source: string): string {
    return katex.renderToString(source, {
      displayMode: true,
      output: "mathml",
      trust: false,
      maxExpand: 100,
      maxSize: 10,
    });
  },
};
