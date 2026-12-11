import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import os from "node:os";
import { ServiceError } from "./errors.js";
import { PRODUCT_VERSION } from "./product.js";

export const AGENT_EXEC = String.raw`slz_agent_command=$1; shift; eval "exec $slz_agent_command \"\$@\""`;

export type RpcObject = Record<string, unknown>;
export function object(value: unknown): RpcObject {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as RpcObject)
    : {};
}
export function entries(value: unknown): RpcObject[] {
  return Array.isArray(value) ? value.map(object) : [];
}
export function string(value: unknown): string {
  return typeof value === "string" ? value : "";
}
export const codexUnavailable = () =>
  new ServiceError(
    "Codex is unavailable. Check the installation and configuration on your Mac.",
    503,
  );

export const externalCodexWriter = "This thread is open in another Codex app.";
export const terminalCodexWriter = "Open in a SlopZooka terminal";

export class CodexWriterConflict extends ServiceError {
  constructor() {
    super(externalCodexWriter, 409);
  }
}

function responseError(
  method: string,
  message: RpcObject,
): ServiceError | undefined {
  if (!message.error)
    return message.result && typeof message.result === "object"
      ? undefined
      : codexUnavailable();
  const error = object(message.error);
  const detail = string(error.message);
  if (/active writer/.test(detail)) return new CodexWriterConflict();
  if (
    method === "thread/read" &&
    error.code === -32600 &&
    /^thread (?:not loaded|not found): /.test(detail)
  )
    return new ServiceError("Thread not found.", 404);
  return new ServiceError(
    "Codex rejected the request. Check the session settings on the Mac.",
    422,
  );
}

export class CodexResponseTooLarge extends ServiceError {
  constructor() {
    super("Codex returned too much data. Try a smaller page.", 503);
  }
}

export class CodexConnection {
  private readonly child: ChildProcessWithoutNullStreams;
  private readonly pending = new Map<
    number,
    { method: string; finish: (error?: Error, response?: RpcObject) => void }
  >();
  private nextID = 1;
  private closed = false;
  readonly ready: Promise<void>;

  constructor(
    environment: NodeJS.ProcessEnv,
    private readonly timeoutMs: number,
    private readonly onEvent: (message: RpcObject) => void = () => {},
    private readonly onClose: () => void = () => {},
    appServerArguments: string[] = [],
    experimentalApi = false,
  ) {
    this.child = spawn(
      environment.SHELL ?? os.userInfo().shell ?? "/bin/zsh",
      [
        "-lic",
        AGENT_EXEC,
        "slopzooka-codex",
        environment.SLOPZOOKA_CODEX_COMMAND ?? "codex",
        "app-server",
        ...appServerArguments,
        "--listen",
        "stdio://",
      ],
      { cwd: os.homedir(), env: environment, stdio: "pipe" },
    );
    this.child.stderr.resume();
    this.child.once("error", () => this.stop());
    this.child.once("exit", () => this.stop());
    this.child.stdin.on("error", () => this.stop());
    this.child.stdout.setEncoding("utf8");
    let buffer = "";
    this.child.stdout.on("data", (chunk: string) => {
      buffer += chunk;
      let end: number;
      while (!this.closed && (end = buffer.indexOf("\n")) >= 0) {
        if (Buffer.byteLength(buffer.slice(0, end)) > 4 * 1024 * 1024)
          return this.stop(new CodexResponseTooLarge());
        const line = buffer.slice(0, end);
        buffer = buffer.slice(end + 1);
        let message: RpcObject;
        try {
          message = object(JSON.parse(line));
        } catch {
          continue; // Login-shell startup messages are not RPC frames.
        }
        const pending =
          typeof message.id === "number" && !message.method
            ? this.pending.get(message.id)
            : undefined;
        if (pending) {
          pending.finish(
            responseError(pending.method, message),
            object(message.result),
          );
        } else if (typeof message.method === "string") {
          this.onEvent(message);
        }
      }
      if (Buffer.byteLength(buffer) > 4 * 1024 * 1024)
        this.stop(new CodexResponseTooLarge());
    });
    this.ready = this.requestRaw("initialize", {
      ...(experimentalApi ? { capabilities: { experimentalApi: true } } : {}),
      clientInfo: {
        name: "slopzooka",
        title: "SlopZooka",
        version: PRODUCT_VERSION,
      },
    }).then(() => this.send({ method: "initialized", params: {} }));
  }

  private send(frame: RpcObject): void {
    if (this.closed) throw codexUnavailable();
    this.child.stdin.write(JSON.stringify(frame) + "\n");
  }

  async request(method: string, params: RpcObject): Promise<RpcObject> {
    await this.ready;
    return this.requestRaw(method, params);
  }

  respond(id: number | string, result: RpcObject): void {
    this.send({ id, result });
  }

  rejectRequest(id: number | string): void {
    this.send({
      id,
      error: { code: -32601, message: "Unsupported client request" },
    });
  }

  stop(error = codexUnavailable()): void {
    if (this.closed) return;
    this.closed = true;
    for (const { finish } of this.pending.values()) finish(error);
    this.child.stdin.end();
    if (this.child.exitCode === null && this.child.signalCode === null) {
      this.child.kill("SIGTERM");
      const deadline = setTimeout(() => this.child.kill("SIGKILL"), 1000);
      deadline.unref();
      this.child.once("exit", () => clearTimeout(deadline));
    }
    this.onClose();
  }

  private requestRaw(method: string, params: RpcObject): Promise<RpcObject> {
    if (this.closed || this.pending.size >= 16)
      return Promise.reject(codexUnavailable());
    const id = this.nextID++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => this.stop(), this.timeoutMs);
      const finish = (error?: Error, response?: RpcObject) => {
        clearTimeout(timer);
        this.pending.delete(id);
        if (error) reject(error);
        else resolve(response!);
      };
      this.pending.set(id, { method, finish });
      this.send({ id, method, params });
    });
  }
}
