import { randomUUID } from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import {
  readPreviewConfig,
  type PreviewControlConfig,
} from "./preview-control.js";

export const defaultPreviewHome = path.join(os.homedir(), ".slopzooka");
export const previewRegistry =
  process.env.SLOPZOOKA_PREVIEW_REGISTRY ??
  path.join(defaultPreviewHome, "preview-destinations");

export const previewDestinationID = (config: PreviewControlConfig) =>
  `${config.hostId.toLowerCase()}/${config.clientId.toLowerCase()}`;

export async function registerPreviewDestination(
  file: string,
  config: PreviewControlConfig,
): Promise<void> {
  await fs.mkdir(previewRegistry, { recursive: true, mode: 0o700 });
  const name = previewDestinationID(config).replace("/", "-") + ".route";
  const link = path.join(previewRegistry, name);
  const temp = link + "." + randomUUID();
  try {
    await fs.symlink(file, temp);
    await fs.rename(temp, link);
  } finally {
    await fs.rm(temp, { force: true });
  }
}

export async function previewDestinations(fallback?: PreviewControlConfig) {
  const directory = await fs.lstat(previewRegistry).catch(() => undefined);
  const entries =
    directory?.isDirectory() &&
    directory.uid === process.getuid?.() &&
    !(directory.mode & 0o077)
      ? await fs.readdir(previewRegistry).catch(() => [])
      : [];
  const configs = await Promise.all(
    entries
      .filter((name) => /^[a-f0-9-]{73}\.route$/.test(name))
      .slice(0, 16)
      .map(async (name) => {
        const config = await readPreviewConfig(
          path.join(previewRegistry, name),
        ).catch(() => undefined);
        return config &&
          previewDestinationID(config).replace("/", "-") + ".route" === name
          ? config
          : undefined;
      }),
  );
  const targets = new Map<string, PreviewControlConfig>();
  for (const config of [fallback, ...configs]) {
    if (config) targets.set(previewDestinationID(config), config);
  }
  return targets;
}
