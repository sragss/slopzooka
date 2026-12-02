import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { once } from "node:events";
import fs from "node:fs/promises";
import path from "node:path";
import { setTimeout } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import express from "express";
import { z } from "zod";
import { SessionServiceClient } from "../src/session-service-client.js";
import { checkModel, traceTuples } from "./model-check.js";

const session = "replay-terminal";
const input = z.object({
  commandId: z.string(),
  text: z.string(),
  sendReturn: z.boolean(),
});
const logEvent = z.object({
  event: z.string(),
  fields: z.record(z.string(), z.unknown()).optional(),
});

export async function replayTerminal(
  binary: string,
  scratch: string,
  jar: string,
) {
  const module = fileURLToPath(
    new URL(
      "../../../verification/terminal-command/TerminalCommand.tla",
      import.meta.url,
    ),
  );
  checkModel(jar, scratch, module, "TerminalCommand");
  const row = z.tuple([
    z.literal("COMMAND_REPLAY"),
    z.number(),
    z.string(),
    z.string(),
    z.number(),
    z.number(),
  ]);
  const steps = traceTuples(
    checkModel(jar, scratch, module, "CommandReplay"),
    "COMMAND_REPLAY",
  ).map((value, index) => {
    const [, step, event, phase, attempts, writes] = row.parse(value);
    if (step !== index) throw new Error("Out of order command trace");
    return { step, event, phase, attempts, writes };
  });
  const trace = path.join(scratch, "command.json");
  await fs.writeFile(trace, JSON.stringify(steps));

  const home = path.join(scratch, "command-home");
  await fs.mkdir(home);
  const service = await SessionServiceClient.forHome(home);
  const app = express();
  app.use(express.json());
  // The loopback adapter drops no bytes. Swift controls reply delivery after
  // this route forwards the request to the real private session service.
  app.post(`/api/sessions/${session}/input`, async (req, res) => {
    const { commandId, text, sendReturn } = input.parse(req.body);
    res.json(await service.paste(session, commandId, text, sendReturn));
  });
  app.get("/replay/writes", async (_req, res) => {
    assert.ok(await service.flushLogs());
    const events = (await fs.readFile(service.logPath, "utf8"))
      .trim()
      .split("\n")
      .map((line) => logEvent.parse(JSON.parse(line)));
    res.json({
      writes: events.filter(
        (event) =>
          event.event === "input.submitted" &&
          event.fields?.sessionId === session,
      ).length,
    });
  });
  const server = app.listen(0, "127.0.0.1");
  try {
    await once(server, "listening");
    const address = server.address();
    assert.ok(address && typeof address !== "string");
    await service.connectOrStart();
    await service.create({
      id: session,
      workspaceId: "replay",
      cwd: home,
      profile: null,
      environment: {
        PATH: process.env.PATH ?? "/usr/bin:/bin",
        SHELL: "/bin/sh",
      },
    });
    const output = await promisify(execFile)(
      binary,
      ["--terminal-command-replay", trace, `http://127.0.0.1:${address.port}`],
      { timeout: 15_000 },
    );
    process.stdout.write(output.stdout);
    // Drain the real shell after the retry and independently verify its side effect.
    await service.paste(
      session,
      "replay-barrier",
      "printf done > replay-barrier",
      true,
    );
    const marker = path.join(home, "replay-barrier");
    for (let i = 0; i < 100; i++) {
      if ((await fs.readFile(marker, "utf8").catch(() => "")) === "done") {
        assert.equal(
          await fs.readFile(path.join(home, "replay-writes"), "utf8"),
          "x",
        );
        return;
      }
      await setTimeout(10);
    }
    throw new Error("The PTY did not execute the replay barrier");
  } catch (error) {
    if (error && typeof error === "object" && "stderr" in error)
      console.error(error.stderr);
    throw error;
  } finally {
    server.closeAllConnections();
    await new Promise<void>((resolve) => server.close(() => resolve()));
    await service.stop().catch(() => undefined);
    await fs.rm(path.dirname(service.socketPath), {
      recursive: true,
      force: true,
    });
  }
}
