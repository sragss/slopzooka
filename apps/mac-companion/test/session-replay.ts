import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { once } from "node:events";
import fs from "node:fs/promises";
import path from "node:path";
import { promisify } from "node:util";
import express from "express";
import { SessionServiceClient } from "../src/session-service-client.js";

export async function withSessionService(
  home: string,
  run: (
    app: express.Express,
    service: SessionServiceClient,
    replay: (binary: string, mode: string, trace: string) => Promise<void>,
  ) => Promise<void>,
) {
  const service = await SessionServiceClient.forHome(home);
  const app = express();
  app.use(express.json());
  const server = app.listen(0, "127.0.0.1");
  try {
    await once(server, "listening");
    const address = server.address();
    assert.ok(address && typeof address !== "string");
    await service.connectOrStart();
    await run(app, service, async (binary, mode, trace) => {
      const output = await promisify(execFile)(
        binary,
        [mode, trace, `http://127.0.0.1:${address.port}`],
        { timeout: 15_000 },
      );
      process.stdout.write(output.stdout);
    });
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
