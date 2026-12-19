import { createHash, randomUUID } from "node:crypto";
import { link, mkdir, realpath, rm, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import {
  maxThreadImageBytes,
  validThreadImageId,
} from "../../../packages/protocol/src/threads.js";
import { ServiceError } from "./errors.js";

export class ThreadImages {
  constructor(private readonly home: string) {}

  root(threadId: string): string {
    return path.join(this.home, "thread-images", threadId);
  }

  async put(
    threadId: string,
    filename: string,
    bytes: Buffer,
  ): Promise<string> {
    const extension = imageExtension(bytes);
    if (!extension || bytes.length > maxThreadImageBytes)
      throw new ServiceError(
        "Choose a PNG, JPEG, GIF, or WebP image up to 5 MB.",
        400,
      );
    const safeName = path
      .parse(filename)
      .name.normalize("NFC")
      .replace(/[^\p{L}\p{N}._ -]/gu, "_")
      .trim();
    const name = Array.from(safeName).slice(0, 64).join("") || "image";
    const hash = createHash("sha256").update(bytes).digest("hex");
    const id = `${hash}--${name}.${extension}`;
    const dir = this.root(threadId);
    await mkdir(dir, { recursive: true, mode: 0o700 });
    const destination = path.join(await realpath(dir), id);
    const staged = destination + "." + randomUUID();
    try {
      await writeFile(staged, bytes, { mode: 0o600, flag: "wx" });
      await link(staged, destination).catch((error: NodeJS.ErrnoException) => {
        if (error.code !== "EEXIST") throw error;
      });
    } finally {
      await rm(staged, { force: true });
    }
    return id;
  }

  async locate(threadId: string, id: string): Promise<string> {
    const missing = () =>
      new ServiceError("An attached image is missing. Add it again.", 400);
    if (!validThreadImageId(id)) throw missing();
    const root = this.root(threadId);
    const canonical = await realpath(root).catch(() => {
      throw missing();
    });
    const filename = path.join(root, id);
    const resolved = await realpath(filename).catch(() => {
      throw missing();
    });
    if (
      resolved !== path.join(canonical, id) ||
      !(await stat(resolved)).isFile()
    )
      throw missing();
    return filename;
  }
}

export function imageExtension(bytes: Buffer): string | undefined {
  if (bytes.length < 12) return;
  if (bytes.subarray(0, 8).equals(Buffer.from("89504e470d0a1a0a", "hex")))
    return "png";
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "jpg";
  if (["GIF87a", "GIF89a"].includes(bytes.toString("ascii", 0, 6)))
    return "gif";
  if (
    bytes.toString("ascii", 0, 4) === "RIFF" &&
    bytes.toString("ascii", 8, 12) === "WEBP"
  )
    return "webp";
}
