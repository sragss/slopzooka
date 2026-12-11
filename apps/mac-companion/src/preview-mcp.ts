import { McpServer } from "@modelcontextprotocol/server";
import { serveStdio } from "@modelcontextprotocol/server/stdio";
import * as z from "zod/v4";
import {
  PreviewControl,
  previewName,
  previewWebURL,
  readPreviewConfig,
  previewReadinessMessage,
  type PreviewControlConfig,
} from "./preview-control.js";
import { randomUUID } from "node:crypto";
import { eventLogger } from "./log-events.js";
import { logContext } from "./logger.js";
import { boundedLogEvent } from "../../../packages/protocol/src/diagnostics.js";
import { ServiceError } from "./errors.js";
import {
  previewDestinationID,
  previewDestinations,
} from "./preview-destinations.js";

try {
  const file = process.argv[2] ?? "";
  if (!file) throw new Error("Configuration file required");
  const initial = await readPreviewConfig(file).catch(() => undefined);
  const binding = initial?.ownerSessionId ?? process.argv[3];
  const sessionId = binding ?? process.env.SLOPZOOKA_SESSION_ID;
  const identity = initial && previewDestinationID(initial);
  let sending = 0;

  function client(config: PreviewControlConfig) {
    const logger = eventLogger(
      "preview-mcp",
      (raw) => {
        const event = boundedLogEvent(raw);
        if (!process.stderr.writableNeedDrain)
          process.stderr.write(JSON.stringify(event) + "\n");
        if (sending >= 4) return;
        sending++;
        void control
          .sendDiagnostic(event)
          .catch(() => {})
          .finally(() => {
            sending--;
          });
      },
      { context: logContext },
    )("preview-routing", {
      hostId: config.hostId,
      clientId: config.clientId,
      sessionId,
    });
    const control = new PreviewControl(
      { ...config, ownerSessionId: sessionId },
      logger,
    );
    return control;
  }

  async function destinations() {
    const current = await readPreviewConfig(file).catch(() => undefined);
    if (!binding) return previewDestinations(current);
    if (!current || !identity || previewDestinationID(current) !== identity)
      throw new ServiceError(
        "The preview pairing that launched this session is missing or changed. Reconnect that headset pairing.",
        409,
      );
    return new Map([[identity, current]]);
  }

  const label = (config: PreviewControlConfig) =>
    `SlopZooka :${new URL(config.origin).port} · headset …${config.clientId.slice(-6)}`;
  const handleSchema = z.string().min(1).max(586);
  async function useDestination(
    destination: string,
    action: (control: PreviewControl) => ReturnType<PreviewControl["open"]>,
  ) {
    const config = (await destinations()).get(destination);
    if (!config)
      throw new ServiceError(
        "This headset pairing is unavailable. Refresh preview_list.",
        409,
      );
    try {
      const result = await action(client(config));
      return { ...result, preview_id: destination + "/" + result.preview_id };
    } catch (error) {
      throw new ServiceError(
        `${label(config)} — ${routeError(error)}`,
        error instanceof ServiceError ? error.statusCode : 503,
      );
    }
  }
  async function useHandle(
    value: string,
    action: (
      control: PreviewControl,
      id: string,
    ) => Promise<Awaited<ReturnType<PreviewControl["open"]>>>,
  ) {
    const [host, headset, ...parts] = value.split("/");
    const id = parts.join("/");
    if (!host || !headset || !id)
      throw new ServiceError(
        "This handle does not belong to the selected headset. Refresh preview_list.",
        409,
      );
    return useDestination(`${host}/${headset}`, (control) =>
      action(control, id),
    );
  }

  function routeError(error: unknown): string {
    if (error instanceof ServiceError) {
      if (error.statusCode === 401 || error.statusCode === 403)
        return "The companion rejected the pairing. Pair the headset again.";
      return error.message;
    }
    return "Could not reach the companion or read its preview response. Check that the named companion is running and updated.";
  }

  const run = async (tool: string, operation: () => Promise<unknown>) => {
    try {
      const result = await logContext.run(
        { actionId: randomUUID(), tool },
        operation,
      );
      return {
        content: [{ type: "text" as const, text: JSON.stringify(result) }],
      };
    } catch (error) {
      return {
        isError: true,
        content: [
          {
            type: "text" as const,
            text:
              error instanceof ServiceError
                ? error.message
                : "Preview request failed. Check the companion connection and private configuration, then retry.",
          },
        ],
      };
    }
  };
  serveStdio(() => {
    const server = new McpServer(
      {
        name: "slopzooka-previews",
        version: "0.1.0",
      },
      {
        instructions:
          "This MCP may remain installed during ordinary laptop coding. Do not call its tools or create headset previews unless the user explicitly requests a Vision Pro/headset preview (or a follow-up change to that requested preview). Start with preview_list. If it returns choose_destination, ask the user and call preview_list with the chosen destination. Choose one presentation per request. Prefer preview_open_web for a web app the user will view or interact with on the headset over Local Network. Use preview_open when the user wants a specific Mac window, needs to see actions in that window, or is using Direct to Mac and accepts a Mac window stream. If unavailable, explain the reported destination and reason, then continue their ordinary coding task; do not automatically poll, retry, or queue a preview. Availability means the headset answered a fresh readiness check, not that the user has seen the result. Never claim visual confirmation from a layout acknowledgement.",
      },
    );
    server.registerTool(
      "preview_list",
      {
        description:
          "Only for a user-requested headset preview. Check the headset, then list web apps in web_sources and Mac windows in sources. If web_preview_available is true, prefer preview_open_web for a URL the user can open in the headset’s browser view. Use preview_open to show a specific Mac window. The capture state describes Mac window streaming. Check web_preview_available separately.",
        inputSchema: z.object({ destination: z.string().max(73).optional() }),
        annotations: { readOnlyHint: true },
      },
      ({ destination }) =>
        run("preview_list", async () => {
          const routes = await destinations();
          const requested = destination ? routes.get(destination) : undefined;
          if (destination && !requested)
            throw new ServiceError(
              "That headset pairing is unavailable to this session. Call preview_list without a destination.",
              409,
            );
          const candidates = requested ? [requested] : [...routes.values()];
          const checks = await Promise.all(
            candidates.map(async (config) => {
              const target = {
                id: previewDestinationID(config),
                label: label(config),
              };
              try {
                const control = client(config);
                const readiness = await control.readiness();
                if (!readiness.available) await control.list(readiness);
                return {
                  target,
                  control,
                  readiness,
                  status: {
                    ...target,
                    available: readiness.available,
                    reason: readiness.reason,
                    message: readiness.available
                      ? undefined
                      : previewReadinessMessage(readiness),
                  },
                };
              } catch (error) {
                return {
                  target,
                  status: {
                    ...target,
                    available: false,
                    message: routeError(error),
                  },
                };
              }
            }),
          );
          const ready = checks.filter((check) => check.readiness?.available);
          const selection = binding
            ? "session_binding"
            : destination
              ? "explicit"
              : "only_ready";
          const options = checks.map((check) => check.status);
          if (ready.length !== 1) {
            const ambiguous = ready.length > 1;
            const checked = options
              .map((option) => `${option.label}: ${option.message ?? "ready"}`)
              .join(" ");
            return {
              state: ambiguous ? "choose_destination" : "not_available",
              headset_available: ambiguous,
              message: ambiguous
                ? "Multiple headset pairings are ready. Ask the user which one to use, then pass its id as destination."
                : "Headset preview is not available right now. " +
                  (checked ||
                    "No registered headset pairing. Open the launcher on a paired headset."),
              destinations: options,
              sources: [],
              web_sources: [],
              previews: [],
            };
          }
          const { target, control, readiness } = ready[0]!;
          const result = await control!.list(readiness);
          const handle = (id: string) => target.id + "/" + id;
          return {
            ...result,
            destination: target,
            selection,
            sources: result.sources.map((source) => ({
              ...source,
              id: handle(source.id),
            })),
            web_sources: result.web_sources.map((source) => ({
              ...source,
              id: handle(source.id),
            })),
            previews: result.previews.map((preview) => ({
              ...preview,
              presentation: preview.targetID.startsWith("window:")
                ? "window"
                : "web",
              id: handle(preview.id),
              targetID: handle(preview.targetID),
            })),
          };
        }),
    );
    server.registerTool(
      "preview_open_web",
      {
        description:
          "Only for a user-requested headset preview. Prefer this for a running dev server or website the user wants to view or interact with on Vision Pro. It loads the page in the headset’s browser view over Local Network without requiring an open Mac browser window. It does not mirror a Mac tab’s login, scroll position, or interactions. For the exact Mac tab or native app window, use preview_open. Use frontend_id from web_sources, or provide the exact HTTP(S) URL and destination from preview_list. An undiscovered URL is saved in Frontends. Reuses an existing preview for the same frontend. Does not launch the app, reload it, or verify visibility.",
        inputSchema: z.object({
          frontend_id: handleSchema.optional(),
          url: previewWebURL.optional(),
          destination: z.string().max(73).optional(),
          name: previewName.optional(),
        }),
      },
      ({ frontend_id, url, destination, name }) =>
        run("preview_open_web", async () => {
          if (frontend_id && !url && !destination)
            return useHandle(frontend_id, (control, id) =>
              control.openWeb({ frontendId: id }, name),
            );
          if (url && destination && !frontend_id)
            return useDestination(destination, (control) =>
              control.openWeb({ url }, name),
            );
          throw new ServiceError(
            "Provide frontend_id or url with destination from preview_list.",
            400,
          );
        }),
    );
    server.registerTool(
      "preview_open",
      {
        description:
          "Only for a user-requested headset preview. Stream an existing Mac window over Local Network or Direct to Mac. Use this for a native Mac app, the exact state of an existing Mac tab, or to show the user actions you perform in that Mac window using computer-use tools. For a standalone web app on Local Network, prefer preview_open_web. Pick source_id from sources in preview_list. Reuses the preview of that window. Does not launch the app, control its input, or verify visibility. If unavailable, report the reason and do not poll or queue a retry.",
        inputSchema: z.object({
          source_id: handleSchema,
          name: previewName.optional(),
        }),
      },
      ({ source_id, name }) =>
        run("preview_open", async () =>
          useHandle(source_id, (control, id) => control.open(id, name)),
        ),
    );
    server.registerTool(
      "preview_rename",
      {
        description:
          "Only for a user-requested headset preview. Name an open preview while preserving its scene and content.",
        inputSchema: z.object({
          preview_id: handleSchema,
          name: previewName,
        }),
      },
      ({ preview_id, name }) =>
        run("preview_rename", async () =>
          useHandle(preview_id, (control, id) => control.rename(id, name)),
        ),
    );
    server.registerTool(
      "preview_reload",
      {
        description:
          "Only for a user-requested headset preview. Reload an open preview in place after the source app changes. Use preview_id from preview_list. Keeps the scene and its placement, using Local Network for web previews and either route for Mac window streams. Does not restart the source app or confirm that the page loaded. Never close and reopen a preview as a substitute for reload.",
        inputSchema: z.object({ preview_id: handleSchema }),
      },
      ({ preview_id }) =>
        run("preview_reload", async () =>
          useHandle(preview_id, (control, id) => control.reload(id)),
        ),
    );
    server.registerTool(
      "preview_close",
      {
        description:
          "Only for a user-requested headset preview. Dismiss the preview window and leave the source app and terminal processes running. Use preview_reload to refresh content in place. Acknowledgement is desired state, not observed headset visibility.",
        inputSchema: z.object({ preview_id: handleSchema }),
      },
      ({ preview_id }) =>
        run("preview_close", async () =>
          useHandle(preview_id, (control, id) => control.close(id)),
        ),
    );
    return server;
  });
} catch {
  // stdout is exclusively MCP. Do not print configuration or credential-bearing exceptions.
  process.stderr.write(
    "SlopZooka preview MCP could not start. Supply a valid owner-only configuration file for a local companion and explicit headset client.\n",
  );
  process.exitCode = 1;
}
