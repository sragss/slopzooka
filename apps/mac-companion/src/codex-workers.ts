import { installedNativeCua } from "./installed-cua.js";
import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import { writeFileSync, renameSync } from "node:fs";
import type { DevRecovery } from "./dev-recovery.js";
import fs from "node:fs/promises";
import path from "node:path";
import { createHash, randomUUID } from "node:crypto";
import { CodexRPC, type NativeMessage } from "./codex-rpc.js";
import { ServiceError } from "./errors.js";
import type { Logger } from "./logger.js";
import type { SessionManager } from "./sessions.js";
import {
  codexPreviewOverrides,
  type SessionLaunch,
} from "./session-service-protocol.js";
import { stopProcessTree } from "./process-tree.js";

const MAX_COORDINATED_WORKERS = 20;
export const WORKER_CAPABILITY = "coordinator-workers-v1";
export type WorkerLaunch = {
  nativeControl?: boolean;
  session: SessionLaunch;
  clientId: string;
  executable: string;
  model?: string;
  task: string;
  previewConfig: string;
  previewCommand: string;
  previewArgs: string[];
};
export type WorkerSubmission = {
  requestId: string;
  text: string;
  mode: "queue" | "steer";
  expectedTurnId?: string;
};
export type Delivery = {
  requestId: string;
  status:
    | "queued"
    | "running"
    | "completed"
    | "failed"
    | "interrupted"
    | "uncertain";
  turnId?: string;
  queuedId?: string;
};
export type WorkerQuestion = {
  id: string;
  title: string;
  details: string;
  choices: string[];
};
export type WorkerState = {
  sessionId: string;
  workspaceId: string;
  threadId?: string;
  status: string;
  turnId?: string;
  result?: string;
  error?: string;
  question?: WorkerQuestion;
  deliveries: Delivery[];
};
type NativeTurn = {
  id: string;
  status: string;
  items: { type: string; clientId?: string; text?: string }[];
};
type NativeThread = {
  id: string;
  status: { type: string };
  turns?: NativeTurn[];
};
type QueueEntry = { id: string; clientUserMessageId: string };
// Only persist routing and idempotency information. Never serialize launch
// environments, prompts, approvals, results or preview credentials.
type WorkerIdentity = {
  sessionId: string;
  workspaceId: string;
  cwd: string;
  executable: string;
  clientId: string;
  fingerprint: string;
  socket: string;
};
type Binding = WorkerIdentity & {
  pid: number;
  threadId: string;
  requests: [string, string][];
};
type Worker = {
  identity: WorkerIdentity;
  pid?: number;
  state: Omit<WorkerState, "deliveries">;
  child?: ChildProcess;
  rpc?: CodexRPC;
  ready: Promise<void>;
  tail: Promise<unknown>;
  submissions: Map<string, { payload: string; delivery: Delivery }>;
  pendingQuestion?: NativeMessage;
  stopped: boolean;
};
const quote = (value: string) => "'" + value.replaceAll("'", "'\\''") + "'";
function deliveryStatus(status: string): Delivery["status"] {
  if (status === "inProgress") return "running";
  if (status === "completed" || status === "interrupted") return status;
  return "failed";
}

const input = (text: string) => [{ type: "text", text }];
const fingerprint = (value: unknown) =>
  createHash("sha256").update(JSON.stringify(value)).digest("hex");

/** Owns only coordinated workers alongside SessionManager, never in the HTTP/model process. */
export class CodexWorkers {
  private workers = new Map<string, Worker>();
  constructor(
    private directory: string,
    private sessions: SessionManager,
    private logger: Logger,
    private recovery?: DevRecovery,
    private nativeRuntime: typeof installedNativeCua = installedNativeCua,
  ) {}
  async start(launch: WorkerLaunch): Promise<WorkerState> {
    const id = launch.session.id;
    let worker = this.workers.get(id);
    const signature = fingerprint(launch);
    if (worker && worker.identity.fingerprint !== signature)
      throw new ServiceError("Worker ID already used for another launch", 409);
    if (!worker) {
      if (this.workers.size >= MAX_COORDINATED_WORKERS)
        throw new ServiceError(
          `All ${MAX_COORDINATED_WORKERS} coordinated worker slots are in use on this Mac. End a session you no longer need, then retry in the existing worktree.`,
          409,
        );
      this.recovery?.claim("worker-launch", id);
      worker = this.register({
        clientId: launch.clientId,
        fingerprint: signature,
        sessionId: id,
        workspaceId: launch.session.workspaceId,
        cwd: launch.session.cwd,
        executable: launch.executable,
        socket: path.join(this.directory, `w-${randomUUID().slice(0, 8)}.sock`),
      });
      worker.ready = this.boot(worker, launch).catch(async (error: unknown) => {
        worker!.state.status = "failed";
        worker!.state.error =
          error instanceof ServiceError
            ? error.message
            : "Worker startup failed; inspect diagnostics before retrying.";
        this.logger.warn("worker.start.failed", { sessionId: id });
        if (!worker!.state.turnId && worker!.child?.pid) {
          worker!.rpc?.close();
          await stopProcessTree(worker!.child.pid, () => {
            worker!.child?.kill("SIGTERM");
          });
        }
        throw error;
      });
    }
    await worker.ready;
    return this.snapshot(worker);
  }
  private register(
    identity: WorkerIdentity,
    requests: Binding["requests"] = [],
  ) {
    const { sessionId, workspaceId } = identity;
    const w: Worker = {
      identity,
      state: { sessionId, workspaceId, status: "starting" },
      ready: Promise.resolve(),
      tail: Promise.resolve(),
      submissions: new Map(
        requests.map(([requestId, payload]) => [
          requestId,
          { payload, delivery: { requestId, status: "uncertain" } },
        ]),
      ),
      stopped: false,
    };
    this.workers.set(sessionId, w);
    return w;
  }

  // Persist the reservation before dispatch. Rebuild delivery status only from
  // the owner's native queue and turns. Never resubmit missing requests.
  private save(w: Worker, next?: [string, string]) {
    if (!this.recovery) return;
    // The launch ID and fingerprint are already in the worker identity.
    const requests: Binding["requests"] = [];
    for (const [id, { payload }] of w.submissions)
      if (id !== w.identity.sessionId) requests.push([id, payload]);
    if (next) requests.push(next);
    const binding: Binding = {
      ...w.identity,
      pid: w.pid!,
      threadId: w.state.threadId!,
      requests,
    };
    const file = this.recovery.bindingFile(w.identity.socket);
    writeFileSync(file + ".tmp", JSON.stringify(binding), {
      mode: 0o600,
      flush: true,
    });
    renameSync(file + ".tmp", file);
  }

  async restore() {
    const store = this.recovery?.bindings;
    if (!store) return;
    await fs.mkdir(store, { recursive: true, mode: 0o700 });
    const files = (await fs.readdir(store)).filter((file) =>
      file.endsWith(".json"),
    );
    await Promise.all(
      files.map(async (file) => {
        const { threadId, requests, pid, ...identity }: Binding = JSON.parse(
          await fs.readFile(path.join(store, file), "utf8"),
        );
        if (
          !/^w-[0-9a-f]{8}\.sock\.json$/.test(file) ||
          identity.socket + ".json" !== path.join(this.directory, file)
        )
          throw Error("Unexpected worker socket");
        const w = this.register(identity, [
          [identity.sessionId, identity.fingerprint],
          ...requests,
        ]);
        w.pid = pid;
        w.state.threadId = threadId;
        await this.reconnect(w);
      }),
    );
  }
  owns(threadId: string) {
    return [...this.workers.values()].some(
      (w) => w.state.threadId === threadId,
    );
  }
  private async boot(w: Worker, launch: WorkerLaunch) {
    const nativeArgs = launch.nativeControl
      ? await this.nativeRuntime(
          launch.session.environment.HOME!,
          this.directory,
        )
      : [];
    const args = [
      ...nativeArgs,
      ...codexPreviewOverrides({
        command: launch.previewCommand,
        args: [...launch.previewArgs, launch.previewConfig, launch.session.id],
      }),
      "app-server",
      "--listen",
      `unix://${w.identity.socket}`,
    ];
    const env = { ...launch.session.environment };
    // The companion may have been started from iTerm. Its identity must not
    // misdirect a worker into controlling that unrelated native terminal.
    env.TERM_PROGRAM = "SlopZooka";
    delete env.TERM_PROGRAM_VERSION;
    delete env.TERM_SESSION_ID;
    delete env.ITERM_SESSION_ID;
    // Pi's model credentials never belong in a coding worker or its children.
    delete env.SLOPZOOKA_COORDINATOR_CONFIG;
    for (const key of Object.keys(env))
      if (key.startsWith("BROWSER_USE_ACCESS_") || key === "CODEX_THREAD_ID")
        delete env[key];
    const child = spawn(launch.executable, args, {
      cwd: launch.session.cwd,
      env,
      stdio: "ignore",
    });
    w.child = child;
    child.on("error", () => {
      w.state.status = "failed";
      w.state.error = "Codex executable could not start";
    });
    child.on("exit", () => {
      w.state.status = "unavailable";
      w.state.question = undefined;
      w.rpc?.close();
    });
    const rpc = await this.connect(w);
    const start = await rpc.call<{ thread: NativeThread; model?: string }>(
      "thread/start",
      {
        cwd: launch.session.cwd,
        ...(launch.model ? { model: launch.model } : {}),
        developerInstructions:
          `SlopZooka worktree ID: ${JSON.stringify(launch.session.workspaceId)}. Terminal/session ID: ${JSON.stringify(launch.session.id)}. ` +
          "This is a SlopZooka coordinated worktree. Use repo and worktree in user-facing replies. Keep local repos on this Mac. Only add a remote, publish or push when the user explicitly asks. Your terminal is rendered inside SlopZooka on Apple Vision Pro, not iTerm or Terminal.app. SlopZooka window/worktree display names are owned by the coordinator's explicit tools. Do not try shell OSC title escapes or native Mac terminal control to rename them; report that the coordinator must perform that action. The user's request may include preparing apps and showing previews on their headset. Use the configured slopzooka-previews MCP only for explicitly requested headset previews. Use your existing tools for setup and app interaction. Do not claim a layout acknowledgement proves the user sees the content. Report missing tools, permissions, or offline headset honestly. Begin the final reply with a concise outcome paragraph including essential limitations; put supporting details after it. Do not spawn other coding agents for these coordination tasks." +
          (launch.nativeControl
            ? " Native computer control is provided by the slopzooka-native MCP. Follow its live guidance and finish each interaction with its completion summary to release shared Mac input. Other workers may code in parallel. After a busy response, reobserve the exact target before acting. Use native app control with an exact app path or bundle ID, not browser/tab APIs; this worker has no delegated browser-extension authority."
            : ""),
      },
    );
    if (!start.thread?.id)
      throw new ServiceError("Codex did not return a thread identity", 503);
    w.state.threadId = start.thread.id;
    // Qualify native queue support before admitting any user work.
    await rpc.call("thread/queue/list", { threadId: start.thread.id });
    if (w.stopped)
      throw new ServiceError("Worker launch stopped before submission", 409);
    const id = w.identity.sessionId;
    w.pid = child.pid;
    this.save(w);
    const first = await rpc.call<{ turn: NativeTurn }>("turn/start", {
      threadId: start.thread.id,
      clientUserMessageId: id,
      input: input(launch.task),
    });
    w.state.turnId = first.turn.id;
    w.state.status = "running";
    w.submissions.set(id, {
      payload: w.identity.fingerprint,
      delivery: { requestId: id, turnId: first.turn.id, status: "running" },
    });
    this.terminal(w, env);
    this.logger.info("worker.started", {
      sessionId: launch.session.id,
      threadId: start.thread.id,
      model: start.model,
    });
    if (w.stopped) await this.stop(launch.session.id);
  }
  private terminal(w: Worker, env: NodeJS.ProcessEnv) {
    const command = [
      w.identity.executable,
      "--remote",
      `unix://${w.identity.socket}`,
    ]
      .map(quote)
      .join(" ");
    this.sessions.create(
      w.identity.workspaceId,
      w.identity.cwd,
      "codex",
      w.state.sessionId,
      { ...env, SLOPZOOKA_CODEX_COMMAND: command },
      { threadId: w.state.threadId!, title: "Codex · coordinated" },
    );
  }

  private backendAlive(w: Worker) {
    try {
      return execFileSync(
        "/bin/ps",
        ["-ww", "-p", String(w.pid), "-o", "command="],
        { encoding: "utf8" },
      )
        .trim()
        .endsWith(" --listen unix://" + w.identity.socket);
    } catch {
      return false;
    }
  }

  // A new server can publish its socket just before listen(). Only retry
  // connection establishment, never a request whose outcome may be unknown.
  private async connect(w: Worker) {
    for (let i = 0; ; i++) {
      const rpc = new CodexRPC(w.identity.socket, (message) => {
        if (w.rpc === rpc) this.receive(w, message);
      });
      try {
        await rpc.ready;
      } catch (error) {
        rpc.close();
        const code = (error as Error & { cause?: NodeJS.ErrnoException }).cause
          ?.code;
        if (
          w.state.threadId ||
          w.state.status !== "starting" ||
          w.stopped ||
          i >= 99 ||
          (code !== "ENOENT" && code !== "ECONNREFUSED")
        )
          throw error;
        await new Promise((resolve) => setTimeout(resolve, 50));
        continue;
      }
      if (w.stopped) {
        rpc.close();
        throw new ServiceError("Worker stopped", 409);
      }
      try {
        await rpc.initialize();
        if (this.recovery && w.state.threadId) {
          // thread/read can project a live turn as interrupted from another
          // process. Require this exact server to still have the thread loaded.
          const loaded = await rpc.call<{ data: string[] }>(
            "thread/loaded/list",
            {},
          );
          if (!loaded.data.includes(w.state.threadId!))
            throw Error("Worker no longer loaded");
        }
        if (w.stopped) throw new ServiceError("Worker stopped", 409);
        w.rpc = rpc;
      } catch (error) {
        rpc.close();
        throw error;
      }
      return rpc;
    }
  }

  private async reconnect(w: Worker) {
    try {
      if (!w.child && !this.backendAlive(w)) throw Error("Worker exited");
      const rpc = await this.connect(w);
      await rpc.call("thread/resume", { threadId: w.state.threadId });
      await this.reconcile(w);
      if (!this.sessions.hasLaunch(w.identity.sessionId)) {
        const { HOME, PATH, SHELL, USER } = process.env;
        this.terminal(w, { HOME, PATH, SHELL, USER });
      }
    } catch {
      w.rpc?.close();
      w.rpc = undefined;
      w.state.status = "unavailable";
      this.logger.warn("worker.reconnect.failed", {
        sessionId: w.state.sessionId,
      });
    }
  }

  private receive(w: Worker, message: NativeMessage) {
    if (message.method === "slopzooka/disconnected") {
      w.state.status = "unavailable";
      w.state.question = undefined;
      w.pendingQuestion = undefined;
      return;
    }
    const p = message.params ?? {};
    if (message.id !== undefined && message.method) {
      const schema = p.requestedSchema as
        | { required?: unknown[]; properties?: Record<string, unknown> }
        | undefined;
      const emptyForm =
        message.method === "mcpServer/elicitation/request" &&
        p.mode === "form" &&
        schema &&
        !schema.required?.length &&
        !Object.keys(schema.properties ?? {}).length;
      const supported =
        emptyForm ||
        [
          "item/commandExecution/requestApproval",
          "item/fileChange/requestApproval",
        ].includes(message.method);
      const details = JSON.stringify(p, null, 2);
      if (!supported || details.length > 16000) {
        w.rpc?.send({
          id: message.id,
          error: {
            code: -32601,
            message:
              "This request needs an unsupported approval/input UI. No permission granted. Stop and use a normal terminal session.",
          },
        });
        w.state.error =
          "Worker requested input not supported by the coordinator yet. No permission was granted.";
        return;
      }
      if (w.pendingQuestion) {
        w.rpc?.send({
          id: message.id,
          result: emptyForm
            ? { action: "decline", content: null, _meta: null }
            : { decision: "decline" },
        });
        return;
      }
      w.pendingQuestion = message;
      w.state.question = {
        id: String(message.id),
        title: "Codex needs your approval",
        details,
        choices: ["Allow once", "Decline"],
      };
      w.state.status = "waiting";
      return;
    }
    if (p.threadId !== w.state.threadId) return;
    if (message.method === "turn/started") {
      const turn = p.turn as NativeTurn;
      w.state.turnId = turn.id;
      w.state.status = "running";
      w.state.result = undefined;
    }
    if (message.method === "item/completed") {
      const item = p.item as NativeTurn["items"][number];
      if (item?.type === "agentMessage" && typeof item.text === "string")
        w.state.result = item.text.slice(0, 6000);
      if (item?.type === "userMessage" && item.clientId) {
        const delivery = w.submissions.get(item.clientId)?.delivery;
        if (delivery) {
          delivery.turnId = String(p.turnId);
          delivery.status = "running";
        }
      }
    }
    if (message.method === "turn/completed") {
      const turn = p.turn as NativeTurn;
      w.state.status = turn.status;
      w.state.turnId = undefined;
      for (const { delivery } of w.submissions.values())
        if (delivery.turnId === turn.id)
          delivery.status = deliveryStatus(turn.status);
      if (w.pendingQuestion) {
        w.pendingQuestion = undefined;
        w.state.question = undefined;
      }
    }
  }
  private get(id: string) {
    const w = this.workers.get(id);
    if (!w)
      throw new ServiceError(
        "This terminal has no coordinated worker binding",
        404,
      );
    return w;
  }
  private snapshot(w: Worker): WorkerState {
    return structuredClone({
      ...w.state,
      deliveries: Array.from(w.submissions.values(), (s) => s.delivery).slice(
        -16,
      ),
    });
  }
  async list(clientId: string) {
    const owned = [...this.workers.values()].filter(
      (w) => w.identity.clientId === clientId,
    );
    await Promise.all(
      owned.map((w) =>
        this.serialize(w, async () => {
          if (
            !w.rpc?.connected &&
            w.state.threadId &&
            !w.stopped &&
            (!w.child ||
              (w.child.exitCode === null && w.child.signalCode === null))
          )
            await this.reconnect(w);
        }),
      ),
    );
    return owned.map((w) => this.snapshot(w));
  }
  client(id: string) {
    return this.get(id).identity.clientId;
  }
  private serialize<T>(w: Worker, fn: () => Promise<T>): Promise<T> {
    const result = w.tail.then(fn);
    w.tail = result.catch(() => undefined);
    return result;
  }
  async submit(id: string, request: WorkerSubmission): Promise<WorkerState> {
    const w = this.get(id);
    await w.ready;
    return this.serialize(w, async () => {
      if (!w.rpc?.connected)
        throw new ServiceError("Worker unavailable. No input sent.", 409);
      const payload = fingerprint(request);
      const existing = w.submissions.get(request.requestId);
      if (existing) {
        if (existing.payload !== payload)
          throw new ServiceError("Request ID reused with different input", 409);
        await this.reconcile(w);
        return this.snapshot(w);
      }
      // The launch and up to 128 follow-ups share one request ledger.
      if (w.submissions.size > 128)
        throw new ServiceError(
          "Worker request limit reached; start another session",
          409,
        );
      const delivery: Delivery = {
        requestId: request.requestId,
        status: "uncertain",
      };
      this.save(w, [request.requestId, payload]);
      w.submissions.set(request.requestId, { payload, delivery });
      const rpc = w.rpc;
      try {
        if (request.mode === "steer") {
          if (
            !request.expectedTurnId ||
            request.expectedTurnId !== w.state.turnId
          )
            throw new ServiceError(
              "Active turn changed; refresh before steering",
              409,
            );
          const receipt = await rpc.call<{ turnId: string }>("turn/steer", {
            threadId: w.state.threadId,
            expectedTurnId: request.expectedTurnId,
            clientUserMessageId: request.requestId,
            input: input(request.text),
          });
          delivery.turnId = receipt.turnId;
          if (delivery.status === "uncertain") delivery.status = "running";
        } else {
          const result = await rpc.call<{ queuedSubmission: QueueEntry }>(
            "thread/queue/add",
            {
              threadId: w.state.threadId,
              clientUserMessageId: request.requestId,
              input: input(request.text),
            },
          );
          delivery.queuedId = result.queuedSubmission.id;
          if (delivery.status === "uncertain") delivery.status = "queued";
          if (delivery.status === "queued" && !w.state.turnId) {
            try {
              await rpc.call("thread/queue/start", {
                threadId: w.state.threadId,
                queuedSubmissionId: delivery.queuedId,
              });
            } catch {
              await this.reconcile(w);
            }
          }
        }
      } catch (error) {
        if (error instanceof ServiceError && error.statusCode === 409)
          delivery.status = "failed";
        else await this.reconcile(w).catch(() => {});
        throw error;
      }
      return this.snapshot(w);
    });
  }
  private async reconcile(w: Worker) {
    const rpc = w.rpc!;
    const queue = await rpc.call<{ data: QueueEntry[] }>("thread/queue/list", {
      threadId: w.state.threadId,
    });
    const response = await rpc.call<{ thread: NativeThread }>("thread/read", {
      threadId: w.state.threadId,
      includeTurns: true,
    });
    const active = response.thread.turns?.find(
      (turn) => turn.status === "inProgress",
    );
    w.state.turnId = active?.id;
    const latest = response.thread.turns?.at(-1);
    // Thread status (active/idle) is not our turn status (running/completed).
    // Reconnection must project the same state as live turn notifications.
    w.state.status = w.pendingQuestion
      ? "waiting"
      : active
        ? "running"
        : (latest?.status ?? response.thread.status.type);
    // Match item/completed: the last agent message is the current reply.
    // Keep its opening outcome; supporting details remain in the terminal.
    const text = latest?.items
      .filter((item) => item.type === "agentMessage")
      .at(-1)?.text;
    w.state.result = text ? text.slice(0, 6000) : undefined;
    for (const { delivery } of w.submissions.values()) {
      const id = delivery.requestId;
      const queued = queue.data.find((q) => q.clientUserMessageId === id);
      if (queued) {
        delivery.status = "queued";
        delivery.queuedId = queued.id;
        continue;
      }
      const turn = response.thread.turns?.find(
        (t) =>
          t.id === delivery.turnId ||
          t.items.some((i) => i.type === "userMessage" && i.clientId === id),
      );
      if (turn) {
        delivery.turnId = turn.id;
        delivery.status = deliveryStatus(turn.status);
      }
      // Absence is not evidence that a timed-out mutation never arrived.
    }
  }
  async answer(id: string, questionId: string, accept: boolean) {
    const w = this.get(id);
    if (!w.pendingQuestion || String(w.pendingQuestion.id) !== questionId)
      throw new ServiceError("Approval is no longer pending", 409);
    w.rpc!.send({
      id: w.pendingQuestion.id,
      result:
        w.pendingQuestion.method === "mcpServer/elicitation/request"
          ? {
              action: accept ? "accept" : "decline",
              content: accept ? {} : null,
              _meta: null,
            }
          : { decision: accept ? "accept" : "decline" },
    });
    w.pendingQuestion = undefined;
    w.state.question = undefined;
    w.state.status = "running";
    return this.snapshot(w);
  }
  async stop(id: string, requestIds?: string[]) {
    const w = this.get(id);
    if (!requestIds) w.stopped = true;
    if (!w.rpc || !w.state.threadId) {
      if (requestIds)
        throw new ServiceError("Agent is unavailable for cancellation.", 409);
      return this.snapshot(w);
    }
    return this.serialize(w, async () => {
      const queue = await w.rpc!.call<{ data: QueueEntry[] }>(
        "thread/queue/list",
        { threadId: w.state.threadId },
      );
      for (const entry of queue.data)
        if (requestIds?.includes(entry.clientUserMessageId)) {
          await w.rpc!.call("thread/queue/delete", {
            threadId: w.state.threadId,
            queuedSubmissionId: entry.id,
          });
          const delivery = w.submissions.get(
            entry.clientUserMessageId,
          )?.delivery;
          if (delivery) delivery.status = "interrupted";
        }
      const turnId = w.state.turnId;
      const scoped =
        !requestIds ||
        (turnId &&
          requestIds.some(
            (id) => w.submissions.get(id)?.delivery.turnId === turnId,
          ));
      if (turnId && scoped)
        await w.rpc!.call("turn/interrupt", {
          threadId: w.state.threadId,
          turnId,
        });
      if (w.pendingQuestion && scoped)
        await this.answer(id, String(w.pendingQuestion.id), false);
      return this.snapshot(w);
    });
  }
  async end(id: string) {
    const w = this.workers.get(id);
    if (!w) return;
    w.stopped = true;
    // A stale binding grants no authority over a different server's socket.
    const attached = !w.child && w.rpc?.connected && this.backendAlive(w);
    w.rpc?.close();
    if (
      w.child?.pid &&
      w.child.exitCode === null &&
      w.child.signalCode === null
    )
      await stopProcessTree(w.child.pid, () => {
        w.child?.kill("SIGTERM");
      });
    else if (!w.child && w.pid && attached) process.kill(w.pid, "SIGTERM");
    if (this.recovery)
      await fs.rm(this.recovery.bindingFile(w.identity.socket), {
        force: true,
      });
    if (w.child || attached) await fs.rm(w.identity.socket, { force: true });
    this.workers.delete(id);
  }
  async close() {
    await Promise.all([...this.workers.keys()].map((id) => this.end(id)));
  }
}
