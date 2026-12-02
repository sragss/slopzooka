import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import fs from "node:fs/promises";
import path from "node:path";

export async function resolveTlc(folder: string) {
  if (process.env.TLA2TOOLS_JAR) return path.resolve(process.env.TLA2TOOLS_JAR);
  const release =
    "https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar";
  const response = await fetch(release, {
    signal: AbortSignal.timeout(30_000),
  });
  if (!response.ok) throw new Error(`TLC download failed (${response.status})`);
  const bytes = Buffer.from(await response.arrayBuffer());
  const checksum = createHash("sha256").update(bytes).digest("hex");
  if (
    checksum !==
    "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"
  )
    throw new Error("TLC jar failed SHA-256 verification");
  const jar = path.join(folder, "tla2tools.jar");
  await fs.writeFile(jar, bytes);
  return jar;
}

export function checkModel(
  jar: string,
  scratch: string,
  module: string,
  config: string,
  maxBuffer = 1024 * 1024,
) {
  try {
    const log = execFileSync(
      "java",
      [
        "-Xmx256m",
        "-cp",
        jar,
        "tlc2.TLC",
        "-workers",
        "1",
        "-metadir",
        path.join(scratch, path.basename(module) + "-" + config),
        "-config",
        path.join(path.dirname(module), config + ".cfg"),
        module,
      ],
      { encoding: "utf8", timeout: 30_000, maxBuffer },
    );
    console.log(
      log.split("\n").find((line) => line.includes("distinct states found")),
    );
    return log;
  } catch (error) {
    if (error && typeof error === "object" && "stdout" in error)
      console.error(
        String(error.stdout)
          .split("\n")
          .filter((line) => !line.startsWith('"<<'))
          .slice(-40)
          .join("\n"),
      );
    throw error;
  }
}

export function traceTuples(log: string, marker: string): unknown[] {
  const rows = log
    .split("\n")
    .filter((line) => line.startsWith(`"<<\\"${marker}\\"`));
  if (!rows.length) throw new Error(`TLC emitted no ${marker} rows`);
  // Each emitted value is a quoted TLC tuple of names, numbers, and nested tuples.
  return rows.map((row) => {
    const tuple: unknown = JSON.parse(row);
    if (typeof tuple !== "string") throw new Error("Invalid TLC trace tuple");
    return JSON.parse(
      tuple.replaceAll("<<", "[").replaceAll(">>", "]"),
    ) as unknown;
  });
}
