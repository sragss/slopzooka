import type {
  ThreadIconImages,
  ThreadIconReference,
} from "../../../packages/protocol/src/threads.js";
import { entries, object, string, type RpcObject } from "./codex-connection.js";
import type { CodexThreads } from "./codex-threads.js";

const maxBytes = 64 * 1024;
const assetHosts = new Set([
  "cdn.openai.com",
  "images.openai.com",
  "persistent.oaistatic.com",
]);
const iconMime =
  /^image\/(png|webp|jpeg|gif|svg\+xml|x-icon|vnd\.microsoft\.icon)$/;

async function downloadIcon(
  value: unknown,
  mcpOrigin?: string,
  signal = AbortSignal.timeout(3500),
): Promise<string | undefined> {
  let url: URL;
  try {
    url = new URL(string(value), "https://chatgpt.com");
  } catch {
    return;
  }
  if (
    url.protocol !== "https:" ||
    url.username ||
    url.password ||
    !(
      url.origin === mcpOrigin ||
      (!url.port &&
        ((url.hostname === "t0.gstatic.com" && url.pathname === "/faviconV2") ||
          assetHosts.has(url.hostname) ||
          (url.hostname === "chatgpt.com" &&
            url.pathname.startsWith("/images/ecosystem/apps/"))))
    )
  )
    return;

  const response = await fetch(url, {
    redirect: "error",
    signal,
  });
  const type = response.headers.get("content-type")?.split(";")[0];
  if (
    !response.ok ||
    !type ||
    !iconMime.test(type) ||
    Number(response.headers.get("content-length")) > maxBytes ||
    !response.body
  ) {
    await response.body?.cancel();
    return;
  }
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) {
      await reader.cancel();
      return;
    }
    chunks.push(value);
  }
  return size
    ? `data:${type};base64,${Buffer.concat(chunks, size).toString("base64")}`
    : undefined;
}

function mcpIdentity(id: string): [string, string] | undefined {
  try {
    const fields: unknown = JSON.parse(
      Buffer.from(id, "base64url").toString("utf8"),
    );
    if (
      Array.isArray(fields) &&
      fields.length === 2 &&
      fields.every(
        (field) =>
          typeof field === "string" &&
          field.length > 0 &&
          !/\p{Cc}/u.test(field),
      )
    )
      return [fields[0] as string, fields[1] as string];
  } catch {
    return;
  }
}

function mcpIconOrigin(config: RpcObject, server: string): string | undefined {
  const servers = object(object(config.config).mcp_servers);
  if (!Object.hasOwn(servers, server)) return;
  try {
    const url = new URL(string(object(servers[server]).url));
    if (url.protocol === "https:" && !url.username && !url.password)
      return url.origin;
  } catch {
    return;
  }
}

function mcpIcon(
  src: string,
  origin: string | undefined,
  signal: AbortSignal,
): Promise<string | undefined> {
  if (src.startsWith("https://"))
    return downloadIcon(src, origin, signal).catch(() => undefined);
  // Inline MCP icon descriptors are presentation data, never navigation URLs.
  if (src.length > Math.ceil(maxBytes / 3) * 4 + 64)
    return Promise.resolve(undefined);
  const data = /^data:([^;,]+);base64,([A-Za-z0-9+/]+={0,2})$/.exec(src);
  if (
    !data ||
    !iconMime.test(data[1]!) ||
    Buffer.byteLength(data[2]!, "base64") > maxBytes
  )
    return Promise.resolve(undefined);
  return Promise.resolve(src);
}

type McpIcon = { src: string; theme?: "light" | "dark" };
type McpBranding = {
  icons: McpIcon[];
  tools: Map<string, McpIcon[]>;
  origin?: string;
};

function advertisedIcons(value: unknown): McpIcon[] {
  return entries(value)
    .slice(0, 8)
    .flatMap(({ src, theme }) =>
      typeof src === "string" &&
      src.length <= Math.ceil(maxBytes / 3) * 4 + 64 &&
      (theme == null || theme === "light" || theme === "dark")
        ? [{ src, theme: theme ?? undefined }]
        : [],
    );
}

function projectMcpBranding(server: RpcObject, origin?: string): McpBranding {
  const tools = new Map<string, McpIcon[]>();
  for (const [qualifiedName, raw] of Object.entries(object(server.tools))) {
    const tool = object(raw);
    const icons = advertisedIcons(tool.icons);
    if (!icons.length) continue;
    tools.set(qualifiedName, icons);
    if (typeof tool.name === "string") tools.set(tool.name, icons);
  }
  return {
    icons: advertisedIcons(object(server.serverInfo).icons),
    tools,
    origin,
  };
}

export class ThreadIconCache {
  private readonly cache = new Map<
    string,
    {
      expires: number;
      result: Promise<ThreadIconImages>;
    }
  >();
  private readonly active = new Set<Promise<ThreadIconImages>>();
  private readonly mcpServers = new Map<
    string,
    {
      expires: number;
      result: Promise<McpBranding | undefined>;
    }
  >();

  constructor(private readonly codex: CodexThreads) {}

  get(reference: ThreadIconReference): Promise<ThreadIconImages> {
    const key = `${reference.kind}:${reference.id}`;
    const cached = this.cache.get(key);
    if (cached && cached.expires > Date.now()) return cached.result;
    this.cache.delete(key);
    if (this.cache.size >= 48) {
      const oldest = [...this.cache].find(
        ([, value]) => value.expires !== Infinity,
      );
      if (!oldest) return Promise.resolve({});
      this.cache.delete(oldest[0]);
    }
    const entry = {
      expires: Infinity,
      result: this.load(reference).then((icons) => {
        entry.expires =
          Date.now() + (icons.light || icons.dark ? 600_000 : 30_000);
        return icons;
      }),
    };
    this.cache.set(key, entry);
    return entry.result;
  }

  private async load(
    reference: ThreadIconReference,
  ): Promise<ThreadIconImages> {
    while (this.active.size >= 3) await Promise.race(this.active);
    const pending = this.resolve(reference).catch((): ThreadIconImages => ({}));
    this.active.add(pending);
    try {
      return await pending;
    } finally {
      this.active.delete(pending);
    }
  }

  private async resolve(
    reference: ThreadIconReference,
  ): Promise<ThreadIconImages> {
    const { kind, id } = reference;
    if (kind === "mcp") return this.resolveMcp(id);
    if (kind === "site") {
      const url = new URL("https://t0.gstatic.com/faviconV2");
      url.search = new URLSearchParams({
        client: "SOCIAL",
        type: "FAVICON",
        fallback_opts: "TYPE,SIZE,URL",
        url: `https://${id}`,
        size: "32",
        drop_404_icon: "true",
      }).toString();
      return { light: await downloadIcon(url.href) };
    }
    const result = await this.codex.withReader((rpc) =>
      rpc.request("app/read", { appIds: [id], includeTools: false }),
    );
    const app = entries(result.apps).find((row) => row.id === id);
    if (!app) return {};
    const light = downloadIcon(app.iconUrl).catch(() => undefined);
    const [lightIcon, darkIcon] = await Promise.all([
      light,
      app.iconUrlDark && app.iconUrlDark !== app.iconUrl
        ? downloadIcon(app.iconUrlDark).catch(() => undefined)
        : undefined,
    ]);
    return { light: lightIcon, dark: darkIcon };
  }

  private async resolveMcp(id: string): Promise<ThreadIconImages> {
    const identity = mcpIdentity(id);
    if (!identity) return {};
    const [serverName, toolName] = identity;
    const branding = await this.mcpBranding(serverName);
    if (!branding) return {};
    const { tools, icons, origin } = branding;
    const lists = [tools.get(toolName) ?? [], icons];
    const downloads = new Map<string, Promise<string | undefined>>();
    const deadline = AbortSignal.timeout(4000);
    const select = async (theme: "light" | "dark") => {
      for (const candidates of lists) {
        for (const candidate of [
          ...candidates.filter((icon) => icon.theme === theme),
          ...candidates.filter((icon) => icon.theme == null),
        ]) {
          const { src } = candidate;
          if (!src) continue;
          let icon = downloads.get(src);
          if (!icon) {
            icon = mcpIcon(src, origin, deadline);
            downloads.set(src, icon);
          }
          const image = await icon;
          if (image) return image;
        }
      }
    };
    const [light, dark] = await Promise.all([select("light"), select("dark")]);
    return { light, dark };
  }

  private mcpBranding(name: string): Promise<McpBranding | undefined> {
    const cached = this.mcpServers.get(name);
    if (cached && cached.expires > Date.now()) return cached.result;
    this.mcpServers.delete(name);
    if (this.mcpServers.size >= 8)
      this.mcpServers.delete(this.mcpServers.keys().next().value!);
    // Keep discovery out of the App Server process that owns live turns.
    const result = this.codex
      .withReader(async (rpc) => {
        const deadline = setTimeout(() => rpc.stop(), 7000);
        try {
          const config = rpc
            .request("config/read", { includeLayers: false })
            .catch(() => ({}));
          let cursor: string | undefined;
          for (let page = 0; page < 4; page++) {
            const status = await rpc.request("mcpServerStatus/list", {
              serverName: name,
              detail: "toolsAndAuthOnly",
              limit: 8,
              cursor,
            });
            const server = entries(status.data).find(
              (entry) => entry.name === name,
            );
            if (server)
              return projectMcpBranding(
                server,
                mcpIconOrigin(await config, name),
              );
            const next = string(status.nextCursor);
            if (!next || next === cursor) return;
            cursor = next;
          }
        } finally {
          clearTimeout(deadline);
        }
      })
      .catch(() => undefined);
    this.mcpServers.set(name, { expires: Date.now() + 60_000, result });
    return result;
  }
}
