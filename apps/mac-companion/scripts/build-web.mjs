import { build, context } from "esbuild";
import { createHash } from "node:crypto";
import fs from "node:fs/promises";
import { execFile } from "node:child_process";
import { promisify } from "node:util";

const execute = promisify(execFile);
const threadAssets = "src/thread-view";
const threadOutput = "public/thread";
const threadStaticFiles = ["index.html", "chatgpt-black.svg", "chatgpt-white.svg"];
const threadView = {
  name: "thread-assets",
  setup(builder) {
    builder.onLoad({ filter: /thread-view\.ts$/ }, async ({ path }) => ({
      contents: await fs.readFile(path, "utf8"),
      loader: "ts",
      watchFiles: [...threadStaticFiles, "ui.css"].map((file) => `${threadAssets}/${file}`),
    }));
    builder.onEnd(async ({ errors }) => {
      if (errors.length) return;
      await fs.mkdir(threadOutput, { recursive: true });
      await Promise.all([
        ...threadStaticFiles.map((file) => fs.copyFile(`${threadAssets}/${file}`, `${threadOutput}/${file}`)),
        execute("./node_modules/.bin/tailwindcss", ["-i", `${threadAssets}/ui.css`, "-o", `${threadOutput}/ui.css`, "--minify"]),
      ]);
    });
  },
};

await fs.mkdir(threadOutput, { recursive: true });

const options = ["harness", "terminal", "bug-report", "thread-view", "thread-rich", "thread-diagram"].map((name) => ({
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
            const id = createHash("sha256")
              .update(output.contents)
              .digest("hex");
            await fs.writeFile(
              output.path,
              output.text.replaceAll("__SLZ_BUILD_HASH__", id),
            );
          }
        });
      },
    },
  ],
}));

if (process.argv.includes("--watch")) {
  const contexts = await Promise.all(options.map((option) => context(option)));
  await Promise.all(contexts.map((builder) => builder.watch()));
  console.log(
    "Watching web assets. Use Reload Content in the headset; keep the companion running.",
  );
} else {
  await Promise.all(options.map((option) => build(option)));
}
