import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";

const mac = { skip: process.platform !== "darwin" };
test("hover checks separate missing, misaligned and moving targets without a simulator", mac, (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "slz-lab-hover-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const binary = path.join(dir, "checks");
  execFileSync("xcrun", ["swiftc", "lab-hover.swift", "lab-hover.test.swift", "-o", binary], {
    cwd: import.meta.dirname,
    timeout: 60000,
    stdio: "inherit",
  });
  execFileSync(binary, [dir], { timeout: 15000, stdio: "inherit" });
});
