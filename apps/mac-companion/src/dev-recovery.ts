import { createHash } from "node:crypto";
import { statSync, mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { ServiceError } from "./errors.js";

// The session service alone enables recovery and chooses its private home.
export class DevRecovery {
  readonly bindings: string;
  private readonly receipts: string;
  constructor(home: string) {
    this.bindings = path.join(home, "worker-bindings");
    this.receipts = path.join(home, "send-receipts");
  }

  bindingFile(socket: string) {
    return path.join(this.bindings, path.basename(socket) + ".json");
  }

  private record(scope: string, id: string) {
    return path.join(
      this.receipts,
      createHash("sha256")
        .update(JSON.stringify([scope, id]))
        .digest("hex"),
    );
  }

  claimed(scope: string, id: string) {
    try {
      return !!statSync(this.record(scope, id), { throwIfNoEntry: false });
    } catch {
      throw new ServiceError(
        "Cannot check the previous send. Restore local storage first.",
        503,
      );
    }
  }

  // Exclusive creation precedes dispatch. Never write prompts or credentials.
  claim(scope: string, id: string) {
    try {
      mkdirSync(this.receipts, { recursive: true, mode: 0o700 });
      writeFileSync(this.record(scope, id), "", {
        flag: "wx",
        mode: 0o600,
        flush: true,
      });
    } catch (error) {
      const failure = error as NodeJS.ErrnoException;
      if (failure.syscall === "open" && failure.code === "EEXIST")
        throw new ServiceError(
          "Request already reserved. Check the previous result before continuing.",
          409,
        );
      throw new NotSent();
    }
  }
}

type Turn = { status: string; items: { type: string; clientId?: string }[] };
export async function reconcile(
  thread: string,
  request: string,
  read: () => Promise<unknown>,
): Promise<never> {
  let status: string | undefined;
  try {
    const result = (await read()) as { thread: { id: string; turns: Turn[] } };
    if (result.thread.id === thread) {
      const matches = result.thread.turns.filter((t) =>
        t.items.some((i) => i.type === "userMessage" && i.clientId === request),
      );
      if (matches.length === 1) status = matches[0]?.status;
    }
  } catch {
    // An unavailable history must not authorize a second send.
  }
  const known = ["completed", "interrupted", "failed", "inProgress"];
  if (status && known.includes(status))
    throw new ServiceError(
      "The previous send reached Codex (" +
        status +
        "). Review that turn. Nothing was resent.",
      409,
    );
  throw new ServiceError(
    "Delivery of the previous send is unknown. Check the thread before sending again.",
    409,
  );
}

export class NotSent extends ServiceError {
  constructor() {
    super(
      "Not sent. Restore local storage and retry with the same request ID.",
      503,
    );
  }
}
