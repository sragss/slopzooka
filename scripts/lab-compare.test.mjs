import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { differences, render } from "./lab-images.mjs";

const mac = { skip: process.platform !== "darwin" };
test("PNG comparisons ignore speckle while preserving single pixels, edges and subtle tints", mac, (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "slz-lab-compare-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  execFileSync("xcrun", ["swift", "lab-compare.test.swift", dir], {
    cwd: import.meta.dirname,
    timeout: 60_000,
    stdio: "inherit",
  });

  const png = (name) => path.join(dir, name + ".png");
  const diff = (...names) =>
    differences(
      dir,
      names.map((name) => [png("base"), png(name)]),
    );
  const names = ["base", "noise", "dot", "corner", "shift", "shade", "tile"];
  const pairs = diff(...names);
  assert.deepEqual(pairs, [
    { changed: false, pixels: 0, maxDelta: 0 },
    { changed: false, pixels: 1277, maxDelta: 2 },
    { changed: true, pixels: 1, maxDelta: 183, detail: [164, 100, 27, 27] },
    { changed: true, pixels: 1, maxDelta: 72, detail: [4, 0, 48, 44] },
    { changed: true, pixels: 81, maxDelta: 72, detail: [4, 0, 48, 124] },
    { changed: true, pixels: 191 * 127, maxDelta: 2 },
    { changed: true, pixels: 64, maxDelta: 1, detail: [0, 0, 28, 28] },
  ]);
  assert.deepEqual(diff("speckled")[0].detail, pairs[2].detail);
  const job = (name) => ({ before: png("base"), after: png(name), image: png(name + "-preview") });
  // The hot path renders and measures in the same invocation.
  const single = job("dot");
  assert.deepEqual(render(dir, [single], true, true), pairs[2]);
  const zoom = fs.readFileSync(single.detailImage);
  assert.equal(zoom.readUInt32BE(16), 27 * 8 * 2 + 8);
  assert.equal(zoom.readUInt32BE(20), 27 * 8);
  assert.ok(fs.statSync(single.image).size > 0);

  // A sweep can reuse the measured bounds, including a dot in the last tile.
  const jobs = names.map((name, i) => ({
    ...job(name),
    detail: pairs[i].detail,
    image: png(name + "-batch"),
  }));
  render(dir, jobs, true, false);
  assert.deepEqual(
    jobs.map((r) => !!r.detailImage),
    [false, false, true, true, true, false, true],
  );
  assert.deepEqual(fs.readFileSync(jobs[2].detailImage), zoom);
  const plain = { ...job("dot"), detail: pairs[2].detail };
  render(dir, [plain], false, false);
  assert.equal(plain.detailImage, undefined);

  fs.writeFileSync(png("broken"), "invalid");
  assert.throws(() => diff("narrow"), { status: 1 });
  assert.throws(() => diff("broken"), { status: 1 });
  assert.throws(() => diff("missing"), { code: "ENOENT" });
});
