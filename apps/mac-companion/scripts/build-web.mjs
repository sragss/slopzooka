import { build, context, version } from "esbuild";
import { createHash } from "node:crypto";
import fs from "node:fs/promises";
import { execFile } from "node:child_process";
import { parseArgs, promisify } from "node:util";

const execute = promisify(execFile);
const { values } = parseArgs({
  options: { watch: { type: "boolean" }, "thread-output": { type: "string" } },
});
const threadAssets = "src/thread-view";
const threadOutput = values["thread-output"] ?? "public/thread";
const threadStaticFiles = ["index.html", "chatgpt-black.svg", "chatgpt-white.svg"];
async function buildThreadStyles() {
  await Promise.all([
    ...threadStaticFiles.map((file) => fs.copyFile(`${threadAssets}/${file}`, `${threadOutput}/${file}`)),
    execute("./node_modules/.bin/tailwindcss", [
      "-i",
      `${threadAssets}/ui.css`,
      "-o",
      `${threadOutput}/ui.css`,
      "--minify",
    ]),
  ]);
}

const threadView = {
  name: "thread-assets",
  setup(builder) {
    builder.onLoad({ filter: /thread-view\.ts$/ }, async ({ path }) => ({
      contents: await fs.readFile(path, "utf8"),
      loader: "ts",
      watchFiles: [...threadStaticFiles, "ui.css", "../companion-theme.css"].map(
        (file) => `${threadAssets}/${file}`,
      ),
    }));
    builder.onEnd(async ({ errors }) => {
      if (errors.length) return;
      await buildThreadStyles();
    });
  },
};

await fs.mkdir(threadOutput, { recursive: true });

const names = ["harness", "terminal", "bug-report", "thread-view", "thread-rich", "thread-diagram"];
const entries = values["thread-output"] ? names.filter((name) => name.startsWith("thread-")) : names;
const options = entries.map((name) => ({
  entryPoints: [`src/${name}.ts`],
  bundle: true,
  format: name.startsWith("thread-") ? "iife" : "esm",
  ...(name === "thread-rich" ? { globalName: "slzThreadRich" } : {}),
  ...(name === "thread-diagram" ? { globalName: "slzThreadDiagram" } : {}),
  platform: "browser",
  outfile: name.startsWith("thread-")
    ? `${threadOutput}/${name === "thread-view" ? "ui" : name.slice(7)}.js`
    : `public/${name}.js`,
  minify: name.startsWith("thread-"),
  logLevel: "info",
  write: false,
  define: { __SLOPZOOKA_BUILD_ID__: JSON.stringify("__SLZ_BUILD_HASH__") },
  plugins: [
    ...(name === "thread-view" ? [threadView] : []),
    {
      name: "build-identity",
      setup(builder) {
        builder.onEnd(async (result) => {
          if (result.errors.length) return;
          for (const output of result.outputFiles) {
            const id = createHash("sha256").update(output.contents).digest("hex");
            await fs.writeFile(output.path, output.text.replaceAll("__SLZ_BUILD_HASH__", id));
          }
        });
      },
    },
  ],
}));

// A lab CSS edit still uses the shipping Tailwind build. Reuse the JS only
// while esbuild's local inputs, locked dependencies and output bytes agree.
async function buildLabAssets() {
  const marker = threadOutput + ".json";
  async function fingerprint(inputs) {
    const hash = createHash("sha256").update(version);
    const files = [
      import.meta.filename,
      "package.json",
      "../../pnpm-lock.yaml",
      "tsconfig.json",
      "../../tsconfig.base.json",
      ...inputs,
      ...options.map((option) => option.outfile),
    ];
    for (const file of files)
      hash
        .update(file)
        .update("\0")
        .update(await fs.readFile(file));
    return hash.digest("hex");
  }
  try {
    const saved = JSON.parse(await fs.readFile(marker, "utf8"));
    if (saved.hash === (await fingerprint(saved.inputs))) return buildThreadStyles();
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
  const results = await Promise.all(options.map((option) => build({ ...option, metafile: true })));
  const inputs = [...new Set(results.flatMap((r) => Object.keys(r.metafile.inputs)))].filter(
    (file) => !file.split("/").includes("node_modules"),
  );
  try {
    const hash = await fingerprint(inputs);
    await fs.writeFile(marker + ".tmp", JSON.stringify({ inputs, hash }));
    await fs.rename(marker + ".tmp", marker);
  } catch (error) {
    // Partial source fixtures may omit package manifests. Always rebuild there.
    if (error.code !== "ENOENT") throw error;
  }
}

if (values.watch) {
  const contexts = await Promise.all(options.map((option) => context(option)));
  await Promise.all(contexts.map((builder) => builder.watch()));
  console.log("Watching web assets. Use Reload Content in the headset; keep the companion running.");
} else if (values["thread-output"]) {
  await buildLabAssets();
} else {
  await Promise.all(options.map((option) => build(option)));
}
