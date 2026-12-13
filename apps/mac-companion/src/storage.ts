import { randomUUID } from "node:crypto";
import fs from "node:fs/promises";

// Each owner gets an independent queue. A failed operation never blocks the next.
export function serialQueue() {
  let tail: Promise<unknown> = Promise.resolve();
  return function enqueue<T>(operation: () => Promise<T>): Promise<T> {
    const next = tail.then(operation);
    tail = next.catch(() => undefined);
    return next;
  };
}

// The caller owns validation, directory creation and read-modify-write ordering.
export async function writeAtomicJSON(
  file: string,
  value: unknown,
  format: "compact" | "pretty" | "pretty-newline" = "compact",
): Promise<void> {
  const data = JSON.stringify(value, null, format === "compact" ? 0 : 2);
  const temporary = `${file}.${randomUUID()}.tmp`;
  try {
    await fs.writeFile(
      temporary,
      format === "pretty-newline" ? data + "\n" : data,
      { mode: 0o600, flag: "wx" },
    );
    await fs.rename(temporary, file);
  } finally {
    await fs.rm(temporary, { force: true });
  }
}
