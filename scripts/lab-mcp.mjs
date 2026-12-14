import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import { createRequire } from "node:module";
import path from "node:path";
import { promisify } from "node:util";
import { mcpTools } from "./lab-commands.mjs";

// Use the SDK versions already pinned by the companion's stdio adapter.
const require = createRequire(new URL("../apps/mac-companion/package.json", import.meta.url));
const { McpServer } = require("@modelcontextprotocol/server");
const { serveStdio } = require("@modelcontextprotocol/server/stdio");
const z = require("zod/v4");
const run = promisify(execFile);
const root = path.resolve(import.meta.dirname, "..");
const cache = path.join(root, ".build/lab");

async function invoke(args, signal) {
  let response;
  try {
    response = await run(process.execPath, [path.join(root, "scripts/lab.mjs"), ...args, "--json"], {
      cwd: root,
      signal,
      timeout: 600_000,
      maxBuffer: 8 * 1024 * 1024,
    });
  } catch (error) {
    // Only pass through the CLI's structured error, never a child process dump.
    let message;
    try {
      message = JSON.parse(error.stderr?.trim().split("\n").at(-1)).error;
    } catch {}
    if (typeof message === "string") throw Error(message.slice(0, 2048));
    throw Error(
      error.killed ? "Lab command timed out or was cancelled." : "Lab command failed. Check the local CLI.",
    );
  }
  try {
    return JSON.parse(response.stdout);
  } catch {
    throw Error("The lab CLI returned invalid JSON.");
  }
}

const text = (value) => ({ type: "text", text: value });
async function artifact(file, extension) {
  if (typeof file === "string" && file.startsWith(cache + path.sep) && file.endsWith(extension)) {
    const actual = await fs.realpath(file).catch(() => "");
    if (actual.startsWith(cache + path.sep) && actual.endsWith(extension)) return actual;
  }
  throw Error("Expected a local lab artifact under .build/lab.");
}

async function content(result) {
  const summary = (result.summary ?? JSON.stringify(result)).slice(0, 8192);
  if (!result.report) return [text(summary)];
  const report = await artifact(result.report, ".json");
  const blocks = [text(summary + "\nFull report " + report)];
  let remaining = 4 * 1024 * 1024;
  let count = 0;
  const previews = result.previews ?? [];
  // Keep each hover and post-pinch pair together. Older reports identify
  // pairs only by label. Each ordinary preview gets its own numeric key.
  const groups = Map.groupBy(
    previews,
    ({ group, label }, i) => group ?? label.match(/^(.+) · (?:rest → hover|after tap)$/)?.[1] ?? i,
  );
  let shown = 0;
  for (const [key, group] of groups) {
    if (shown === 3) break;
    if (group.length !== (typeof key === "number" ? 1 : 2)) continue;
    const files = await Promise.all(
      group.map(async ({ image, label }) => {
        const file = await artifact(image, ".png");
        return { file, label, stat: await fs.stat(file) };
      }),
    );
    const bytes = files.reduce((sum, { stat }) => sum + stat.size, 0);
    if (bytes > remaining || files.some(({ stat }) => !stat.isFile())) continue;
    for (const { file, label, stat } of files) {
      const data = await fs.readFile(file);
      if (data.length !== stat.size || data.toString("hex", 0, 8) !== "89504e470d0a1a0a")
        throw Error("The lab preview is not a PNG.");
      blocks.push(text(label.slice(0, 160)), {
        type: "image",
        mimeType: "image/png",
        data: data.toString("base64"),
      });
    }
    remaining -= bytes;
    count += group.length;
    shown++;
  }
  if (count < previews.length) {
    // On-demand crops are derivatives. They don't overwrite the saved report.
    const more = result.focus
      ? (await Promise.all(previews.map(({ image }) => artifact(image, ".png")))).join("\n")
      : "See the full report for all images.";
    blocks.push(text(`Showing ${count} of ${previews.length} previews. ${more}`));
  }
  return blocks;
}

serveStdio(() => {
  const server = new McpServer(
    { name: "slopzooka-lab", version: "0.1.0" },
    {
      instructions:
        "Run local SlopZooka UI experiments with synthetic data. Start a sweep with lab_start before editing. For native edits, focus lab_review on compact, then omit size for the final sweep. Inspect images and measurements. A simulator cannot establish headset input, placement or comfort.",
    },
  );
  for (const { name, argv, ...definition } of mcpTools(z)) {
    server.registerTool(name, definition, async (input, context) => {
      try {
        const result = await invoke(argv(input), context.mcpReq.signal);
        return { content: await content(result) };
      } catch (error) {
        return { isError: true, content: [text(error.message)] };
      }
    });
  }
  return server;
});
