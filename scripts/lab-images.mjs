import { execFileSync } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs";
import path from "node:path";

function compare(cache, args) {
  const swift = path.join(import.meta.dirname, "lab-compare.swift");
  const key = createHash("sha256")
    .update(fs.readFileSync(swift))
    .update(process.arch)
    .update("-O")
    .digest("hex");
  const binary = path.join(cache, "compare-" + key);
  if (!fs.existsSync(binary)) {
    const temporary = binary + "-" + randomUUID();
    execFileSync("xcrun", ["swiftc", "-O", swift, "-o", temporary], { timeout: 60000 });
    fs.renameSync(temporary, binary);
  }
  return execFileSync(binary, args, { timeout: 30000, encoding: "utf8" });
}

// Equal PNG bytes are a cheap fast path. A different encoding or noisy
// compositor can still represent the same UI. Compare those pairs in a batch.
export function differences(cache, pairs) {
  const output = [];
  const pending = [];
  for (const [i, [before, after]] of pairs.entries()) {
    if (fs.readFileSync(before).equals(fs.readFileSync(after)))
      output[i] = { changed: false, pixels: 0, maxDelta: 0 };
    else pending.push(i);
  }
  if (pending.length) {
    const diffs = JSON.parse(compare(cache, ["--diff", ...pending.flatMap((i) => pairs[i])]));
    if (diffs.length !== pending.length) throw Error("Missing lab image comparison.");
    pending.forEach((index, i) => (output[index] = diffs[i]));
  }
  return output;
}

export function render(cache, jobs, preview, measure) {
  const detailPath = ({ image }) =>
    path.join(path.dirname(image), path.basename(image, ".png") + "-detail.png");
  const data = compare(cache, [
    ...(preview ? [measure ? "--review" : "--preview"] : []),
    ...jobs.flatMap((job) => [
      job.before ?? "",
      job.after,
      job.image,
      String(job.terminalWidth ?? 0),
      ...(preview ? [detailPath(job), JSON.stringify(job.detail ?? null)] : []),
    ]),
  ]);
  const changes = measure ? JSON.parse(data) : [];
  if (preview) {
    jobs.forEach((job, i) => {
      if (job.before && (measure ? changes[i].detail : job.detail)) job.detailImage = detailPath(job);
    });
  }
  return changes[0];
}

// Read just the PNG header for projection. Cached inspections never decode
// full-size screenshots or start the Swift helper.
export function imageSize(file) {
  const header = Buffer.alloc(24);
  const fd = fs.openSync(file, "r");
  try {
    if (fs.readSync(fd, header) !== header.length || header.toString("ascii", 12, 16) !== "IHDR")
      throw Error("Expected a captured PNG.");
    return [header.readUInt32BE(16), header.readUInt32BE(20)];
  } finally {
    fs.closeSync(fd);
  }
}

export function renderFocus(cache, jobs) {
  if (!jobs.length) return;
  // Interrupted renders must not leave a cache hit on a partial PNG.
  const pending = jobs.map((job) => ({ ...job, image: job.image + ".tmp" }));
  try {
    compare(cache, ["--focus", JSON.stringify(pending)]);
    pending.forEach(({ image }, i) => fs.renameSync(image, jobs[i].image));
  } catch (error) {
    for (const { image } of pending) fs.rmSync(image, { force: true });
    throw Error(error.stderr?.toString().trim() || "Could not render the selected region.");
  }
}
