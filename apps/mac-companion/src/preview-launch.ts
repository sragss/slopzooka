import { createHash } from "node:crypto";
import {
  defaultPreviewHome,
  registerPreviewDestination,
} from "./preview-destinations.js";
import { writePreviewConfig } from "./preview-control.js";
import path from "node:path";
import type { Request } from "express";
import * as z from "zod/v4";
import { ServiceError } from "./errors.js";
import type { SessionLaunch } from "./session-service-protocol.js";
import type { Logger } from "./logger.js";

// The private file is shared by launches from this pairing. The owner session
// travels separately, so a concurrent resume cannot overwrite another owner.
export function headsetCodexLaunch(options: {
  home: string;
  hostId: string;
  origin: string;
  previewCommand: string;
  previewArgs: string[];
  logger: Logger;
}) {
  const registered = new Map<string, Promise<void>>();
  const registers =
    options.home === defaultPreviewHome ||
    !!process.env.SLOPZOOKA_PREVIEW_REGISTRY;
  function pairing(req: Request) {
    const client = z.uuid().safeParse(req.header("X-SlopZooka-Client-ID"));
    const token = req.header("Authorization")?.match(/^Bearer (.+)$/)?.[1];
    if (!client.success || !token) return undefined;
    const clientId = client.data.toLowerCase();
    return {
      config: {
        origin: options.origin,
        hostId: options.hostId,
        clientId,
        token,
      },
      file: path.join(
        options.home,
        "preview-routes",
        options.hostId + "-" + clientId + ".json",
      ),
    };
  }
  async function publish(route: NonNullable<ReturnType<typeof pairing>>) {
    await writePreviewConfig(route.file, route.config);
    if (registers) await registerPreviewDestination(route.file, route.config);
  }
  function register(req: Request) {
    if (!registers) return;
    const route = pairing(req);
    if (!route) return;
    const key =
      route.config.clientId +
      ":" +
      createHash("sha256").update(route.config.token).digest("hex");
    if (registered.has(key)) return;
    if (registered.size >= 32)
      registered.delete(registered.keys().next().value!);
    registered.set(
      key,
      publish(route).catch(() => {
        registered.delete(key);
        options.logger.warn("preview.route.registration_failed", {
          clientId: route.config.clientId,
        });
      }),
    );
  }
  async function bind(
    req: Request,
    sessionId: string,
  ): Promise<SessionLaunch["previewMcp"]> {
    if (req.header("X-SlopZooka-Client-ID") === undefined) return undefined;
    const route = pairing(req);
    if (!route)
      throw new ServiceError(
        "A paired headset client is required for this preview route.",
        400,
      );
    // The bound terminal can use its private route even without shared discovery.
    await writePreviewConfig(route.file, route.config);
    register(req);
    options.logger.info("preview.route.requested", {
      hostId: options.hostId,
      clientId: route.config.clientId,
      sessionId,
    });
    return {
      command: options.previewCommand,
      args: [...options.previewArgs, route.file, sessionId],
    };
  }
  return Object.assign(bind, { register });
}
