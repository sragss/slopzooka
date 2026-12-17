import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { DevRecovery, reconcile, NotSent } from "../src/dev-recovery.js";

test("Dev reserves a send once per thread and stores no input", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "slz-receipt-"));
  try {
    const recovery = new DevRecovery(dir);
    const folder = path.join(dir, "send-receipts");
    assert.equal(recovery.claimed("thread", "request"), false);
    recovery.claim("thread", "request");
    assert.equal(recovery.claimed("thread", "request"), true);
    assert.equal(recovery.claimed("other", "request"), false);
    assert.throws(() => recovery.claim("thread", "request"), {
      statusCode: 409,
    });
    const [name] = fs.readdirSync(folder);
    assert.match(name!, /^[a-f0-9]{64}$/);
    assert.equal(fs.statSync(path.join(folder, name!)).size, 0);
    fs.renameSync(folder, path.join(dir, "saved"));
    fs.writeFileSync(folder, "");
    assert.throws(() => recovery.claim("thread", "new"), NotSent);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("only one matching user message turn establishes delivery, no history authorizes resend", async () => {
  const turn = {
    status: "completed",
    items: [{ type: "userMessage", clientId: "request" }],
  };
  const check = (id: string, turns: unknown[]) =>
    reconcile("thread", "request", async () => ({ thread: { id, turns } }));
  await assert.rejects(check("thread", [turn]), /reached Codex \(completed\)/);
  await assert.rejects(check("other", [turn]), /unknown/);
  await assert.rejects(check("thread", []), /unknown/);
  await assert.rejects(check("thread", [turn, turn]), /unknown/);
  await assert.rejects(
    reconcile("thread", "request", async () => {
      throw Error();
    }),
    { statusCode: 409 },
  );
});
