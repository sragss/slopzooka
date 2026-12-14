import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import { createInterface } from "node:readline";
import { isDeepStrictEqual, promisify } from "node:util";
import { captureWidths, sampleWidths } from "./lab-sweep.mjs";
import { threadLayout } from "./lab-thread-layout.mjs";
import { swiftSources } from "./swift-sources.mjs";

const run = promisify(execFile);

export const threadScenarios = ["threads.pending-question", "threads.question-retry"];

async function driver(root, cache) {
  const native = path.join(root, "apps/vision-client/SlopZooka/SlopZooka");
  const tests = path.join(root, "apps/vision-client/tests");
  const sources = [
    path.join(root, "packages/transport/NativeStream.swift"),
    ...(await swiftSources(path.join(root, "apps/shared"))).sort(),
    ...["CompanionModels", "CompanionTransport", "WindowVoiceControlLayout"].map((name) =>
      path.join(native, name + ".swift"),
    ),
    ...["ThreadRendererFixture", "WebKitTestWindow", "ThreadRendererLab"].map((name) =>
      path.join(tests, name + ".swift"),
    ),
  ];
  const flags = ["swiftc", "-swift-version", "5", "-parse-as-library", "-whole-module-optimization"];
  const [swift, sdk] = await Promise.all([
    run("xcrun", ["--find", "swiftc"]),
    run("xcrun", ["--sdk", "macosx", "--show-sdk-path"]),
  ]);
  // Resolve the selected toolchain without paying for a compiler launch on cache hits.
  const compiler = swift.stdout.trim();
  const { ino, size, mtimeMs } = await fs.stat(compiler);
  const key = createHash("sha256").update(
    JSON.stringify([compiler, ino, size, mtimeMs, process.arch, sdk.stdout, flags]),
  );
  for (const source of sources)
    key
      .update(path.relative(root, source))
      .update("\0")
      .update(await fs.readFile(source));
  const driverHash = key.digest("hex");
  const executable = path.join(cache, "threads-" + driverHash);
  await fs.mkdir(cache, { recursive: true });
  if (
    await fs.access(executable, fs.constants.X_OK).then(
      () => true,
      () => false,
    )
  ) {
    return { executable, driverHash, compileMs: 0 };
  }
  // Concurrent labs can build independently. Publish only a complete executable.
  const temp = await fs.mkdtemp(path.join(cache, "swift-"));
  const start = performance.now();
  try {
    const binary = path.join(temp, "threads");
    await run("xcrun", [...flags, ...sources, "-o", binary], { cwd: root, timeout: 90_000 });
    await fs.rename(binary, executable);
    return { executable, driverHash, compileMs: Math.round(performance.now() - start) };
  } finally {
    await fs.rm(temp, { recursive: true, force: true });
  }
}

export async function runThreads(options) {
  return (await captureThreads(options)).records;
}

export async function sweepThreads(options) {
  return captureThreads(options, options.sweep ?? { min: 320, max: 1200, step: 40 });
}

async function captureThreads(
  {
    root,
    output,
    cache,
    scenario,
    widths = [],
    probeWidths = [],
    appearance,
    assets = path.join(root, "apps/mac-companion/public/thread"),
  },
  sweep,
) {
  if (!threadScenarios.includes(scenario) || !["light", "dark"].includes(appearance)) {
    throw new Error("Invalid Threads scenario or appearance");
  }
  if (
    (!widths.length && !sweep) ||
    !widths.every((width) => Number.isInteger(width) && width >= 320 && width <= 2400)
  ) {
    throw new Error("Threads widths must be integers between 320 and 2400");
  }
  await fs.access(path.join(assets, "index.html"));
  await fs.mkdir(output, { recursive: true });
  const { executable, driverHash, compileMs } = await driver(root, cache);
  const job = run(
    executable,
    [assets, output, scenario, appearance, ...(sweep ? ["--sweep"] : widths.map(String))],
    {
      cwd: root,
      env: { ...process.env, SLOPZOOKA_TEST_SHOW_WINDOWS: "0", SLOPZOOKA_HOME: path.join(output, ".home") },
      timeout: sweep ? 60_000 : 10_000 + widths.length * 15_000,
    },
  );
  const retry = scenario === "threads.question-retry";
  const expectedAttempts = retry ? 2 : 0;

  function validate(row, width, attempts) {
    if (
      row.name !== `${scenario}-${width}-${appearance}` ||
      row.measurements?.viewportWidth !== width ||
      row.measurements.viewportHeight !== 620 ||
      !row.measurements.siblings?.length ||
      !Array.isArray(row.measurements.blocked) ||
      row.answerAttempts !== attempts
    )
      throw new Error(`Unexpected Threads observation for ${scenario} at ${width}px`);
    return row;
  }

  let samples = [];
  let captures;
  if (sweep) {
    // Ask for measurements first, then revisit only the chosen frames for PNGs.
    // All observations come from a single live document, including retry state.
    const { stdin, stdout } = job.child;
    const completion = job.then(
      () => null,
      (error) => error,
    );
    const replies = createInterface({ input: stdout })[Symbol.asyncIterator]();
    stdin.on("error", () => job.child.kill());
    async function reply() {
      const line = await replies.next();
      if (line.done) throw (await completion) ?? new Error("Incomplete Threads sweep");
      return JSON.parse(line.value);
    }
    async function request(width, capture = false) {
      stdin.write((capture ? "capture " : "") + width + "\n");
      return validate(await reply(), width, retry ? 1 : 0);
    }
    try {
      samples = await sampleWidths(
        sweep,
        widths,
        async (width) => {
          const { measurements, captureMs } = await request(width);
          return { width, measurements, measureMs: captureMs };
        },
        probeWidths,
      );
      widths = captureWidths(samples, widths);
      captures = [];
      for (const width of widths) {
        const row = await request(width, true);
        const sample = samples.find((s) => s.width === width);
        if (!isDeepStrictEqual(sample.measurements, row.measurements))
          throw new Error(`Threads geometry changed between measurement and screenshot at ${width}px`);
        captures.push(row);
      }
      stdin.end();
      const summary = await reply();
      if (summary.answerAttempts !== expectedAttempts) throw new Error("Unexpected Threads retry count");
      for (const row of captures) row.answerAttempts = summary.answerAttempts;
      await job;
    } finally {
      if (job.child.exitCode === null) job.child.kill();
    }
  } else {
    const { stdout } = await job;
    captures = stdout
      .trim()
      .split("\n")
      .map((line, i) => validate(JSON.parse(line), widths[i], expectedAttempts));
  }
  if (captures.length !== widths.length) throw new Error("Incomplete Threads capture");
  const records = captures.map(({ name, measurements, captureMs, scrollerStyle, answerAttempts }, index) => ({
    name,
    scenario,
    width: widths[index],
    height: measurements.viewportHeight,
    appearance,
    image: path.join(output, name + ".png"),
    measurements,
    answerAttempts,
    scrollerStyle,
    driverHash,
    ...threadLayout(measurements),
    timings: { captureMs, compileMs: index === 0 ? compileMs : 0 },
  }));
  return { records, samples };
}
