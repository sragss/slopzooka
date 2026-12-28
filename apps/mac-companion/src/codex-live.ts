import { codexTitle, threadTitle } from "./codex-names.js";
import { type DevRecovery, reconcile, NotSent } from "./dev-recovery.js";
import { forkCodexWorktree } from "./codex-worktrees.js";
import { createHash, randomUUID } from "node:crypto";
import type { Express } from "express";
import {
  validThreadId,
  validThreadModelOption,
  type ThreadModel,
  type ThreadApproval,
  type ThreadQuestionAnswer,
  type ThreadQuestionRequest,
  type ThreadItem,
  type ThreadSnapshot,
  type ThreadSummary,
  type ThreadTurn,
  type ThreadUpdate,
} from "../../../packages/protocol/src/threads.js";
import { validId } from "../../../packages/protocol/src/index.js";
import {
  CodexConnection,
  CodexWriterConflict,
  entries,
  object,
  string,
  terminalCodexWriter,
  type RpcObject,
} from "./codex-connection.js";
import {
  boundedLiveSnapshot,
  codexItem,
  codexSummary,
  codexTurn,
  readCodexTurns,
  summaryHeading,
  threadItemLimit,
  threadTextLimit,
} from "./thread-projection.js";
import { settleAgentCalls } from "./thread-agents.js";
import { CodexThreads } from "./codex-threads.js";
import { ServiceError } from "./errors.js";
import {
  blockingQuestions,
  encodeAsyncReply,
  pendingAsyncQuestions,
  validAnswers,
} from "./thread-questions.js";
import type { Logger } from "./logger.js";
import {
  parseThreadTurn,
  type ThreadTurnRequest,
} from "./session-service-protocol.js";

const idleRetention = 10 * 60_000;
const viewerCloseGrace = 2_000;
const firstReleaseRetry = 1_000;
const releaseRetryInterval = 30_000;
const retryWindow = 60 * 60_000;
const liveThreadLimit = 32;
const definitive = (error: unknown) =>
  error instanceof ServiceError && error.statusCode < 500;
const terminalWriterConflict = () => new ServiceError(terminalCodexWriter, 409);

type PendingRequest = { rpcID: number | string } & (
  | (ThreadApproval & { kind: "approval"; resolving: boolean })
  | (ThreadQuestionRequest & { kind: "question" })
);
const approvals = (run: Run) =>
  [...run.pending.values()].filter((entry) => entry.kind === "approval");
const blocking = (run: Run) =>
  [...run.pending.values()].filter((entry) => entry.kind === "question");
type Run = {
  thread: ThreadSummary;
  instanceID: string;
  revision: number;
  turns: ThreadTurn[];
  agentNames: Map<string, string>;
  hasOlderTurns: boolean;
  pending: Map<number | string, PendingRequest>;
  answeredQuestions: Set<string>;
  questionReplies: Map<
    string,
    { requestID: string; fingerprint: string; result: Promise<void> }
  >;
  interrupt?: { turnID: string; result: Promise<void> };
  // Saved history may contain running turns owned by another Codex app.
  writer?: "attached" | Promise<void>;
  turn?: { starting: string } | { id: string };
  actions: Map<string, { fingerprint: string; result: Promise<void> }>;
  waiters: Set<() => void>;
  lastAccess: number;
  legacyViewerAt?: number;
  viewerClosedAt?: number;
  releaseRetryAt?: number;
  releasing?: Promise<void>;
  onDesktopClose?: () => void;
  ending?: Promise<void>;
  snapshot?: ThreadSnapshot;
  idle: ReturnType<typeof setTimeout> | undefined;
};

export class LiveCodex {
  private connection?: CodexConnection;
  private readonly runs = new Map<string, Run>();
  private readonly viewers = new Map<
    string,
    { threadID: string; at: number; closed: boolean }
  >();
  private readonly starts = new Map<
    string,
    { key: string; result: Promise<ThreadSummary>; startedAt: number }
  >();
  private readonly history: CodexThreads;
  private creating = 0;
  private stopped = false;

  constructor(
    private readonly logger: Logger,
    private readonly terminals: {
      hasCodexTerminal: (id: string) => boolean;
      hasTerminalWriter: (id: string) => Promise<boolean>;
    },
    private readonly environment: NodeJS.ProcessEnv = process.env,
    private readonly recovery?: DevRecovery,
  ) {
    this.history = new CodexThreads(logger, environment);
  }

  owns(id: string): boolean {
    const run = this.runs.get(id);
    return !!(run?.writer || run?.turn);
  }

  async models(): Promise<ThreadModel[]> {
    return this.history.withReader(async (rpc) => {
      const response = await rpc.request("model/list", {
        limit: 100,
        includeHidden: false,
      });
      return entries(response.data).flatMap((row) => {
        if (!validThreadModelOption(row.model) || row.hidden === true)
          return [];
        const efforts = entries(row.supportedReasoningEfforts)
          .map((entry) => entry.reasoningEffort)
          .filter(validThreadModelOption);
        return [
          {
            id: row.model,
            label: string(row.displayName).trim().slice(0, 100) || row.model,
            isDefault: row.isDefault === true,
            efforts,
            defaultEffort: efforts.find(
              (effort) => effort === row.defaultReasoningEffort,
            ),
          },
        ];
      });
    });
  }

  catalog({ writersOnly = false } = {}): ThreadSummary[] {
    return [...this.runs.values()]
      .filter((run) => !writersOnly || run.writer === "attached")
      .map((run) => ({ ...run.thread, live: !!run.turn }));
  }

  private movable(run: Run) {
    return (
      run.writer === "attached" &&
      !run.turn &&
      !run.pending.size &&
      !run.releasing &&
      !run.ending &&
      !run.interrupt
    );
  }

  // The menu only needs the reason to return, never a command or question.
  // Observing it must not register a viewer or postpone an idle release.
  handoffAttention() {
    const result: Record<string, "approval" | "question"> = {};
    for (const run of this.runs.values()) {
      if (run.writer !== "attached") continue;
      if (approvals(run).some((a) => !a.resolving))
        result[run.thread.id] = "approval";
      else if (
        blocking(run).length ||
        pendingAsyncQuestions(run.turns, run.answeredQuestions).length
      )
        result[run.thread.id] = "question";
    }
    return result;
  }

  desktopOffers(): Record<string, string> {
    return Object.fromEntries(
      [...this.runs.values()]
        .filter((run) => this.movable(run))
        .map((run) => [run.thread.id, this.revision(run)]),
    );
  }

  // Unlike End Session this can never interrupt a turn. An offer belongs to
  // one idle revision of one run, even across a service replacement.
  async releaseForDesktop(id: string, revision: string): Promise<boolean> {
    const run = this.runs.get(id);
    if (!run || !this.movable(run) || this.revision(run) !== revision)
      return false;
    let closed = false;
    const observed = new Promise<void>((resolve) => {
      run.onDesktopClose = () => {
        closed = true;
        resolve();
      };
    });
    clearTimeout(run.idle);
    run.idle = undefined;
    let timer: NodeJS.Timeout | undefined;
    run.releasing = this.detach(run, async () => {
      // An unsubscribe acknowledgement alone doesn't establish writer release.
      await Promise.race([
        observed,
        new Promise<void>((resolve) => {
          timer = setTimeout(resolve, 2000);
        }),
      ]);
    }).finally(() => {
      clearTimeout(timer);
      run.onDesktopClose = undefined;
      run.releasing = undefined;
      if (this.runs.get(id) === run) this.armIdle(run);
    });
    await run.releasing;
    return closed;
  }

  start(
    cwd: string,
    requestID: string,
    projectId?: string,
  ): Promise<ThreadSummary> {
    return this.create("thread/start", { cwd, projectId }, requestID);
  }

  branch(
    threadId: string,
    requestID: string,
    worktree = false,
  ): Promise<ThreadSummary> {
    if (worktree) return this.create("worktree", { threadId }, requestID);
    return this.create(
      "thread/fork",
      { threadId, excludeTurns: true },
      requestID,
    );
  }

  private create(
    method: "thread/start" | "thread/fork" | "worktree",
    params: RpcObject,
    requestID: string,
  ): Promise<ThreadSummary> {
    const key = JSON.stringify([method, params]);
    for (const [id, start] of this.starts)
      if (Date.now() - start.startedAt > retryWindow) this.starts.delete(id);
    const prior = this.starts.get(requestID);
    if (prior) {
      if (prior.key !== key)
        throw new ServiceError("Launch request was already used.", 409);
      return prior.result;
    }
    if (
      this.starts.size >= 128 ||
      this.runs.size + this.creating >= liveThreadLimit
    )
      throw new ServiceError("The live thread limit was reached.", 409);
    this.recovery?.claim("thread-launch", requestID);
    const connection = this.rpc();
    this.creating++;
    const result = (
      method === "worktree"
        ? forkCodexWorktree(
            connection,
            string(params.threadId),
            this.environment,
          )
        : connection.request(method, { ...params, ephemeral: false })
    )
      .then(async (response) => {
        const thread = codexSummary(object(response.thread));
        if (
          !thread ||
          (method === "thread/fork" && thread.id === params.threadId)
        )
          throw new ServiceError("Codex did not return a thread.", 503);
        // No live writer was acquired on the app-server connection.
        if (method === "worktree")
          return { ...thread, canResumeTerminal: true };
        const run = this.newRun(thread);
        if (method === "thread/fork") {
          try {
            Object.assign(
              run,
              await readCodexTurns(this.history, thread.id, {
                agentNames: run.agentNames,
              }),
            );
          } catch {
            // The fork exists. Keep its writer tracked until unsubscribe
            // succeeds, even if the first release attempt also fails.
            this.logger.warn("thread.fork.history_unavailable", {
              threadId: thread.id,
            });
            run.viewerClosedAt = Date.now();
          }
        }
        // The writer connection can exit while the reader hydrates the fork.
        if (this.connection === connection) run.writer = "attached";
        this.runs.set(thread.id, run);
        if (run.viewerClosedAt === undefined) {
          this.armIdle(run);
        } else {
          await this.releaseWriter(run);
        }
        this.logger.info("thread.started", { threadId: thread.id });
        return thread;
      })
      .finally(() => {
        this.creating--;
      });
    this.starts.set(requestID, { key, result, startedAt: Date.now() });
    void result.catch((error) => {
      if (definitive(error)) this.starts.delete(requestID);
    });
    return result;
  }

  private async waitForWriterRelease(threadID: string): Promise<void> {
    let release = this.runs.get(threadID)?.releasing;
    while (release) {
      if (this.runs.get(threadID)?.onDesktopClose)
        throw new ServiceError("This chat is moving to Codex Desktop.", 409);
      await release;
      release = this.runs.get(threadID)?.releasing;
    }
  }

  private admitWriter(threadID: string, viewerID?: string): Run | undefined {
    const run = this.runs.get(threadID);
    if (run?.ending || run?.releasing)
      throw new ServiceError("This Codex session is ending.", 409);
    // Check at the point of use, after the async wait. A close or release
    // can arrive before the caller resumes.
    if (viewerID && !this.seeViewer(threadID, viewerID))
      throw new ServiceError("This thread view was closed.", 409);
    return run;
  }

  private retainRun(thread: ThreadSummary): Run {
    if (this.runs.size + this.creating >= liveThreadLimit)
      throw new ServiceError("The live thread limit was reached.", 409);
    const run = this.newRun(thread);
    this.runs.set(thread.id, run);
    this.armIdle(run);
    return run;
  }

  async attach(thread: ThreadSummary, viewerID?: string): Promise<void> {
    await this.waitForWriterRelease(thread.id);
    const existing = this.admitWriter(thread.id, viewerID);
    if (this.terminals.hasCodexTerminal(thread.id))
      throw terminalWriterConflict();
    const run = existing ?? this.retainRun(thread);
    return this.ensureAttached(run);
  }

  private async ensureAttached(run: Run): Promise<void> {
    if (run.writer === "attached") return;
    if (run.writer) return run.writer;
    // Refresh history before subscribing. A disconnect retires the entire attempt.
    const attaching = readCodexTurns(this.history, run.thread.id, {
      agentNames: run.agentNames,
    })
      .then(async (history) => {
        if (run.writer !== attaching)
          throw new ServiceError("Codex disconnected.", 503);
        Object.assign(run, history);
        await this.resume(run);
        if (run.writer !== attaching)
          throw new ServiceError("Codex disconnected.", 503);
        run.writer = "attached";
      })
      .finally(() => {
        if (run.writer === attaching) run.writer = undefined;
        this.changed(run);
      });
    run.writer = attaching;
    return attaching;
  }

  private async resume(run: Run): Promise<void> {
    const result = await this.rpc()
      .request("thread/resume", {
        threadId: run.thread.id,
        excludeTurns: true,
      })
      .catch(async (error: unknown) => {
        if (
          error instanceof CodexWriterConflict &&
          (await this.terminals.hasTerminalWriter(run.thread.id))
        )
          throw terminalWriterConflict();
        throw error;
      });
    const resumed = object(result.thread);
    run.thread = {
      ...run.thread,
      model: string(resumed.model) || string(result.model) || run.thread.model,
      effort:
        string(resumed.reasoningEffort) ||
        string(result.reasoningEffort) ||
        run.thread.effort,
    };
  }

  async send(thread: ThreadSummary, turn: ThreadTurnRequest): Promise<void> {
    await this.waitForWriterRelease(thread.id);
    const {
      requestId,
      text,
      model,
      effort,
      images,
      viewerId,
      allowSteering = false,
    } = turn;
    const existing = this.admitWriter(thread.id, viewerId);
    // A retry may come from another viewer. Retain only the content fingerprint.
    const fingerprint = createHash("sha256")
      .update(JSON.stringify([text, images, model, effort, allowSteering]))
      .digest("hex");
    const previous = existing?.actions.get(requestId);
    if (previous) {
      if (previous.fingerprint !== fingerprint)
        throw new ServiceError("Send request was already used.", 409);
      return previous.result;
    }
    if (this.terminals.hasCodexTerminal(thread.id))
      throw terminalWriterConflict();
    if (this.recovery?.claimed(thread.id, requestId))
      return reconcile(thread.id, requestId, () =>
        this.rpc().request("thread/read", {
          threadId: thread.id,
          includeTurns: true,
        }),
      );
    const active = existing?.turn;
    if (active && !allowSteering)
      throw new ServiceError(
        "This thread is already running. Wait for it to finish.",
        409,
      );
    if (active && "starting" in active)
      throw new ServiceError("Wait for the current turn to start.", 409);
    const run = existing ?? this.retainRun(thread);
    if (run.actions.size >= 256)
      throw new ServiceError(
        "This thread reached its live request limit.",
        409,
      );
    const result = active
      ? this.steerTurn(run, active.id, requestId, text)
      : this.sendTurn(run, turn);
    run.actions.set(requestId, { fingerprint, result });
    void result.catch((error) => {
      if (error instanceof NotSent || definitive(error))
        run.actions.delete(requestId);
    });
    return result;
  }

  private async sendTurn(run: Run, turn: ThreadTurnRequest): Promise<void> {
    const { requestId, text, model, effort, images } = turn;
    const starting = { starting: requestId };
    run.turn = starting;
    this.changed(run);
    try {
      await this.ensureAttached(run);
      this.recovery?.claim(run.thread.id, requestId);
      await this.rpc().request("turn/start", {
        threadId: run.thread.id,
        clientUserMessageId: requestId,
        input: [
          ...(text ? [{ type: "text", text, text_elements: [] }] : []),
          ...images.map((path) => ({ type: "localImage", path })),
        ],
        model,
        effort,
      });
      if (model || effort) {
        run.thread = {
          ...run.thread,
          model: model ?? run.thread.model,
          effort: effort ?? run.thread.effort,
        };
        this.changed(run);
      }
    } catch (error) {
      if (run.turn === starting) run.turn = undefined;
      this.changed(run);
      throw error;
    }
  }

  private async steerTurn(
    run: Run,
    turnID: string,
    requestID: string,
    text: string,
  ): Promise<void> {
    this.recovery?.claim(run.thread.id, requestID);
    await this.rpc().request("turn/steer", {
      threadId: run.thread.id,
      expectedTurnId: turnID,
      clientUserMessageId: requestID,
      input: [{ type: "text", text, text_elements: [] }],
    });
  }

  async interrupt(threadID: string, turnID: string): Promise<void> {
    const run = this.runs.get(threadID);
    if (
      !run?.turn ||
      !("id" in run.turn) ||
      run.turn.id !== turnID ||
      !this.connection
    )
      throw new ServiceError("This turn is no longer running.", 409);
    if (run.interrupt?.turnID === turnID) return run.interrupt.result;
    const result = this.connection
      .request("turn/interrupt", { threadId: threadID, turnId: turnID })
      .then(() => undefined);
    run.interrupt = { turnID, result };
    try {
      await result;
    } catch (error) {
      if (run.interrupt?.result === result) run.interrupt = undefined;
      throw error;
    }
  }

  async end(id: string): Promise<void> {
    const run = this.runs.get(id);
    if (!run) return;
    if (run.releasing) await run.releasing;
    if (this.runs.get(id) !== run) return;
    if (run.ending) return run.ending;
    clearTimeout(run.idle);
    run.idle = undefined;
    run.ending = Promise.resolve()
      .then(async () => {
        if (run.writer !== "attached") await run.writer?.catch(() => {});
        if (run.turn) {
          const turn = run.turn;
          if ("starting" in turn)
            throw new ServiceError(
              "Codex is starting a turn. Try again shortly.",
              409,
            );
          await this.interrupt(id, turn.id).catch((error: unknown) => {
            if (run.turn) throw error;
          });
          const deadline = Date.now() + 5000;
          while (run.turn && Date.now() < deadline)
            await this.waitForChange(run, deadline - Date.now());
          if (run.turn)
            throw new ServiceError(
              "Codex is still stopping the turn. Try again shortly.",
              409,
            );
        }
        await this.detach(run);
      })
      .finally(() => {
        run.ending = undefined;
        if (this.runs.get(id) === run) this.armIdle(run);
      });
    return run.ending;
  }

  approve(
    threadID: string,
    approvalID: string,
    decision: "accept" | "decline",
  ): void {
    const run = this.runs.get(threadID);
    const approval = run && approvals(run).find(({ id }) => id === approvalID);
    if (!run || !approval || !this.connection || approval.resolving)
      throw new ServiceError("This approval has already resolved.", 409);
    this.connection.respond(approval.rpcID, { decision });
    approval.resolving = true;
    this.changed(run);
  }

  async answerQuestion(
    threadID: string,
    questionID: string,
    values: ThreadQuestionAnswer[],
    requestID: string,
    viewerID?: string,
  ): Promise<void> {
    const run = this.admitWriter(threadID, viewerID);
    if (run?.writer !== "attached")
      throw new ServiceError("Enable writing before answering.", 409);
    const answers = new Map(
      values.map(({ id, answer }) => [id, answer.trim()]),
    );
    if (answers.size !== values.length)
      throw new ServiceError("Invalid question answer.", 400);
    const fingerprint = createHash("sha256")
      .update(JSON.stringify([...answers].sort()))
      .digest("hex");
    const prior = run.questionReplies.get(questionID);
    if (prior?.requestID === requestID && prior.fingerprint === fingerprint)
      return prior.result;
    const question = blocking(run).find(({ id }) => id === questionID);
    const request =
      question ??
      pendingAsyncQuestions(run.turns, run.answeredQuestions).find(
        (q) => q.id === questionID,
      );
    if (!request || prior)
      throw new ServiceError(
        "This question is no longer waiting for an answer.",
        409,
      );
    if (
      values.some(({ id }) => {
        const question = request.questions.find((entry) => entry.id === id);
        const answer = answers.get(id);
        return (
          !question ||
          (!question.allowOther &&
            !!answer &&
            !question.options.some((option) => option.label === answer))
        );
      })
    )
      throw new ServiceError("Invalid question answer.", 400);

    const delivery = async () => {
      if (question) {
        const response = Object.fromEntries(
          request.questions.map(({ id }) => {
            const answer = answers.get(id);
            return [id, { answers: answer ? [answer] : [] }];
          }),
        );
        this.rpc().respond(question.rpcID, { answers: response });
        run.pending.delete(question.rpcID);
      } else {
        const text = encodeAsyncReply(request.questions, answers);
        await this.send(run.thread, {
          requestId: requestID,
          text,
          images: [],
          viewerId: viewerID,
          allowSteering: true,
        });
        for (const question of request.questions)
          run.answeredQuestions.add(question.id);
      }
      this.changed(run);
    };
    const result = delivery();
    run.questionReplies.set(questionID, { requestID, fingerprint, result });
    void result.catch((error: unknown) => {
      if (definitive(error)) run.questionReplies.delete(questionID);
    });
    return result;
  }

  async update(
    id: string,
    after: string,
    signal: AbortSignal,
    viewerID?: string | null,
    wait = true,
  ): Promise<ThreadUpdate | null> {
    // A null ID is a viewer running an older client. Internal reads omit it.
    if (viewerID && !this.seeViewer(id, viewerID)) return null;
    const run = this.viewableRun(id);
    if (!run) return null;
    if (viewerID !== undefined) run.lastAccess = Date.now();
    if (viewerID === null) run.legacyViewerAt = run.lastAccess;
    if (wait && after === this.revision(run) && run.waiters.size < 32)
      await this.waitForChange(run, 3500, signal);
    if (this.viewableRun(id) !== run) return null;
    if (after === this.revision(run)) return {};
    const snapshot = (run.snapshot ??= boundedLiveSnapshot({
      thread: { ...run.thread, live: !!run.turn },
      revision: this.revision(run),
      turns: run.turns,
      hasOlderTurns: run.hasOlderTurns,
      approvals: approvals(run)
        .filter((a) => !a.resolving)
        .map(({ id, title, detail }) => ({ id, title, detail })),
      questions: [
        ...blocking(run).map(({ id, questions }) => ({
          id,
          questions,
        })),
        ...pendingAsyncQuestions(run.turns, run.answeredQuestions)
          .reverse()
          .slice(0, 6),
      ],
      canSend: run.writer === "attached",
      busy: !!run.turn,
    }));
    return { snapshot };
  }

  private waitForChange(
    run: Run,
    timeout: number,
    signal?: AbortSignal,
  ): Promise<void> {
    return new Promise<void>((resolve) => {
      const timer = setTimeout(finish, timeout);
      function finish() {
        clearTimeout(timer);
        run.waiters.delete(finish);
        signal?.removeEventListener("abort", finish);
        resolve();
      }
      run.waiters.add(finish);
      signal?.addEventListener("abort", finish, { once: true });
      if (signal?.aborted) finish();
    });
  }

  private viewableRun(id: string): Run | undefined {
    const run = this.runs.get(id);
    return run && !run.releasing && (run.writer === "attached" || run.turn)
      ? run
      : undefined;
  }

  private seeViewer(threadID: string, viewerID: string): boolean {
    const previous = this.viewers.get(viewerID);
    if (previous && (previous.closed || previous.threadID !== threadID))
      return false;
    this.saveViewer(threadID, viewerID, false);
    return true;
  }

  private saveViewer(
    threadID: string,
    viewerID: string,
    closed: boolean,
  ): void {
    const now = Date.now();
    if (this.viewers.size >= 1024) {
      for (const [id, viewer] of this.viewers)
        if (now - viewer.at >= idleRetention) this.viewers.delete(id);
    }
    if (this.viewers.size >= 1024 && !this.viewers.has(viewerID))
      throw new ServiceError(
        "Too many thread viewers. Try again shortly.",
        503,
      );
    this.viewers.set(viewerID, { threadID, at: now, closed });
  }

  closeViewer(id: string, viewerID: string): void {
    const viewer = this.viewers.get(viewerID);
    if (viewer && (viewer.threadID !== id || viewer.closed)) return;
    // Keep a tombstone so a poll or attach already in flight cannot reopen it.
    this.saveViewer(id, viewerID, true);
    const run = this.runs.get(id);
    if (!run || !viewer) return;
    run.viewerClosedAt = Date.now();
    clearTimeout(run.idle);
    run.idle = undefined;
    this.armIdle(run);
  }

  private idleDeadline(run: Run): number {
    let deadline = run.lastAccess + idleRetention;
    if (run.viewerClosedAt !== undefined) {
      let latestViewerAt = run.legacyViewerAt ?? 0;
      for (const viewer of this.viewers.values())
        if (viewer.threadID === run.thread.id && !viewer.closed)
          latestViewerAt = Math.max(latestViewerAt, viewer.at);
      deadline = Math.max(
        run.viewerClosedAt + viewerCloseGrace,
        latestViewerAt + idleRetention,
      );
    }
    return Math.max(deadline, run.releaseRetryAt ?? 0);
  }

  stop(): void {
    this.stopped = true;
    this.history.stop();
    for (const run of this.runs.values()) clearTimeout(run.idle);
    this.connection?.stop();
  }

  private newRun(thread: ThreadSummary): Run {
    return {
      thread,
      instanceID: randomUUID(),
      revision: 0,
      turns: [],
      agentNames: new Map(),
      hasOlderTurns: false,
      pending: new Map(),
      answeredQuestions: new Set(),
      questionReplies: new Map(),
      actions: new Map(),
      waiters: new Set(),
      lastAccess: Date.now(),
      idle: undefined,
    };
  }

  private armIdle(run: Run): void {
    if (
      this.stopped ||
      run.turn ||
      run.writer instanceof Promise ||
      run.releasing ||
      run.ending ||
      run.idle
    )
      return;
    run.idle = setTimeout(
      () => {
        run.idle = undefined;
        if (
          run.turn ||
          run.writer instanceof Promise ||
          run.releasing ||
          run.ending
        )
          return;
        if (Date.now() < this.idleDeadline(run)) {
          this.armIdle(run);
          return;
        }
        void this.releaseWriter(run);
      },
      Math.max(1, this.idleDeadline(run) - Date.now()),
    );
    run.idle.unref();
  }

  private releaseWriter(run: Run): Promise<void> {
    run.releasing = this.release(run).finally(() => {
      run.releasing = undefined;
      if (this.runs.get(run.thread.id) === run) this.armIdle(run);
    });
    return run.releasing;
  }

  private async release(run: Run): Promise<void> {
    const threadId = run.thread.id;
    try {
      await this.detach(run);
    } catch {
      const firstFailure = run.releaseRetryAt === undefined;
      run.releaseRetryAt =
        Date.now() + (firstFailure ? firstReleaseRetry : releaseRetryInterval);
      if (firstFailure) this.logger.warn("thread.release.failed", { threadId });
    }
  }

  private async detach(
    run: Run,
    waitForClose?: () => Promise<void>,
  ): Promise<void> {
    const threadId = run.thread.id;
    if (run.writer === "attached")
      await this.connection?.request("thread/unsubscribe", { threadId });
    if (waitForClose) await waitForClose();
    this.runs.delete(threadId);
    for (const wake of run.waiters) wake();
  }

  private revision(run: Run): string {
    return `${run.instanceID}:${run.revision}`;
  }
  private changed(run: Run): void {
    run.revision++;
    run.snapshot = undefined;
    run.lastAccess = Date.now();
    this.armIdle(run);
    for (const wake of run.waiters) wake();
  }
  private rpc(): CodexConnection {
    if (this.stopped)
      throw new ServiceError("The thread runtime is stopping.", 503);
    if (this.connection) return this.connection;
    this.connection = new CodexConnection(
      this.environment,
      30_000,
      (message) => this.event(message),
      () => {
        this.connection = undefined;
        for (const run of this.runs.values()) {
          run.writer = undefined;
          run.turn = undefined;
          run.pending.clear();
          run.interrupt = undefined;
          for (const turn of run.turns) {
            if (turn.state !== "running") continue;
            turn.state = "interrupted";
            settleAgentCalls(turn);
          }
          this.changed(run);
        }
      },
      // This server belongs to SlopZooka. Release once its final subscription ends.
      ["-c", "thread_unload_delay_secs=0"],
      true,
    );
    return this.connection;
  }

  private event(message: RpcObject): void {
    const params = object(message.params);
    const run = this.runs.get(string(params.threadId));
    if (typeof message.id === "string" || typeof message.id === "number") {
      if (message.method === "item/tool/requestUserInput") {
        const questions = blockingQuestions(params.questions);
        if (!run || !questions.length || blocking(run).length >= 8) {
          this.connection?.rejectRequest(message.id);
        } else {
          const id = randomUUID();
          run.pending.set(message.id, {
            kind: "question",
            id,
            rpcID: message.id,
            questions,
          });
          this.changed(run);
        }
      } else {
        this.approvalRequest(run, message.id, string(message.method), params);
      }
      return;
    }
    if (!run) return;
    switch (message.method) {
      case "thread/closed":
        run.onDesktopClose?.();
        break;
      case "turn/started":
      case "turn/completed": {
        const turn = codexTurn(object(params.turn), run.agentNames);
        if (!turn) return;
        const existing = run.turns.find((entry) => entry.id === turn.id);
        // A late completion may update history, but cannot displace the active turn.
        if (!existing && message.method === "turn/completed" && run.turn)
          return;
        if (existing) {
          existing.state = turn.state;
          existing.durationMs =
            turn.durationMs ??
            (turn.state !== "running" && existing.startedAt
              ? Date.now() - existing.startedAt
              : undefined);
          for (const item of turn.items) this.upsert(existing, item);
          settleAgentCalls(existing);
        } else {
          if (turn.state === "running") turn.startedAt ??= Date.now();
          run.turns.push(turn);
          if (run.turns.length > 8) {
            run.turns.shift();
            run.hasOlderTurns = true;
          }
        }
        run.thread.updatedAt = Date.now();
        if (message.method === "turn/started") {
          run.turn = { id: turn.id };
        } else if (run.turn && "id" in run.turn && run.turn.id === turn.id) {
          run.turn = undefined;
          run.pending.clear();
          run.interrupt = undefined;
        }
        break;
      }
      case "item/started":
      case "item/completed":
      case "item/agentMessage/delta": {
        const turn = run.turns.find((entry) => entry.id === params.turnId);
        if (!turn) return;
        if (message.method === "item/agentMessage/delta") {
          const item = turn.items.find((entry) => entry.id === params.itemId);
          if (item)
            this.upsert(turn, {
              ...item,
              text: (item.text + string(params.delta)).slice(
                0,
                threadTextLimit,
              ),
            });
          else if (typeof params.itemId === "string")
            this.upsert(turn, {
              id: params.itemId,
              kind: "commentary",
              text: string(params.delta).slice(0, threadTextLimit),
            });
        } else {
          const row = object(params.item);
          const item = codexItem(
            // Web search has no item status in App Server's wire schema.
            row.type === "webSearch" && message.method === "item/started"
              ? { ...row, status: "inProgress" }
              : row,
            message.method === "item/completed",
            params.completedAtMs,
            params.startedAtMs,
            run.agentNames,
          );
          if (!item) return;
          if (item.kind === "prompt" && run.thread.title === "Codex thread")
            run.thread.title = threadTitle(item.text, run.thread.title);
          this.upsert(turn, item);
        }
        break;
      }
      case "turn/plan/updated": {
        const turn = run.turns.find(
          (entry) => entry.id === params.turnId && entry.state === "running",
        );
        if (!turn) return;
        const previous = [...turn.items]
          .reverse()
          .find((item) => item.kind === "summary");
        if (previous && previous.label !== "Plan") return;
        const active = entries(params.plan).find(
          (step) => step.status === "inProgress",
        );
        const text = summaryHeading(active?.step);
        if ((previous?.text ?? "") === text) return;
        this.upsert(turn, {
          id: `slz-plan-summary:${run.revision}`,
          kind: "summary",
          label: "Plan",
          text,
        });
        break;
      }
      case "thread/name/updated": {
        run.thread.title = codexTitle(params.threadName, run.thread.title);
        break;
      }
      case "serverRequest/resolved":
        if (
          typeof params.requestId === "number" ||
          typeof params.requestId === "string"
        )
          run.pending.delete(params.requestId);
        break;
      default:
        return;
    }
    this.changed(run);
  }

  private upsert(turn: ThreadTurn, item: ThreadItem): void {
    const index = turn.items.findIndex((entry) => entry.id === item.id);
    if (index >= 0) {
      const recordedAt = turn.items[index]?.recordedAt ?? item.recordedAt;
      turn.items[index] = { ...item, recordedAt };
    } else turn.items.push(item);
    if (turn.items.length > threadItemLimit) {
      const removable = turn.items.findIndex(
        (entry) =>
          !entry.questions &&
          (entry.kind === "activity" ||
            entry.kind === "commentary" ||
            entry.kind === "summary"),
      );
      if (removable >= 0) {
        turn.items.splice(removable, 1);
        turn.partial = true;
      }
    }
  }

  private approvalRequest(
    run: Run | undefined,
    id: number | string,
    method: string,
    params: RpcObject,
  ): void {
    if (
      !run ||
      approvals(run).length >= 8 ||
      (method !== "item/commandExecution/requestApproval" &&
        method !== "item/fileChange/requestApproval")
    ) {
      this.connection?.rejectRequest(id);
      return;
    }
    const network = object(params.networkApprovalContext);
    const title = network.host
      ? "Allow network access?"
      : method === "item/fileChange/requestApproval"
        ? "Allow file changes?"
        : "Run this command?";
    const detail = [
      string(network.host) || string(params.command),
      string(params.reason),
    ]
      .filter(Boolean)
      .join("\n")
      .slice(0, 2000);
    const approvalId = randomUUID();
    run.pending.set(id, {
      kind: "approval",
      id: approvalId,
      rpcID: id,
      title,
      detail,
      resolving: false,
    });
    this.changed(run);
  }
}

export function installLiveCodexRoutes(app: Express, live: LiveCodex): void {
  app.get("/live-codex", (_req, res) => {
    res.json({ threads: live.catalog() });
  });
  app.post("/live-codex", async (req, res) => {
    const { cwd, requestId, projectId } = req.body ?? {};
    if (
      (projectId !== undefined && typeof projectId !== "string") ||
      typeof cwd !== "string" ||
      !cwd.startsWith("/") ||
      cwd.includes("\0") ||
      !validId(requestId)
    )
      throw new ServiceError("Invalid thread launch.", 400);
    res.json({ thread: await live.start(cwd, requestId, projectId) });
  });
  app.get("/live-codex/models", async (_req, res) => {
    res.json({ models: await live.models() });
  });
  app.post(
    ["/live-codex/:id/branch", "/live-codex/:id/branch-worktree"],
    async (req, res) => {
      const { requestId } = req.body ?? {};
      if (!validThreadId(req.params.id) || !validId(requestId))
        throw new ServiceError("Invalid branch request.", 400);
      res.json({
        thread: await live.branch(
          req.params.id,
          requestId,
          /\/branch-worktree\/?$/i.test(req.path),
        ),
      });
    },
  );
  app.post("/live-codex/:id/release-for-desktop", async (req, res) => {
    if (!validThreadId(req.params.id) || typeof req.body?.revision !== "string")
      throw new ServiceError("Invalid thread handoff.", 400);
    res.json({
      released: await live.releaseForDesktop(req.params.id, req.body.revision),
    });
  });
  app.post("/live-codex/:id/end", async (req, res) => {
    if (!validThreadId(req.params.id))
      throw new ServiceError("Invalid thread.", 400);
    await live.end(req.params.id);
    res.json({ ok: true });
  });
  app.get("/live-codex/:id", async (req, res) => {
    const viewer = req.query.viewer;
    if (
      !validThreadId(req.params.id) ||
      (viewer !== undefined && viewer !== "" && !validThreadId(viewer))
    )
      throw new ServiceError("Invalid thread.", 400);
    const controller = new AbortController();
    res.once("close", () => controller.abort());
    const update = await live.update(
      req.params.id,
      string(req.query.after),
      controller.signal,
      viewer === "" ? null : viewer,
      req.query.wait !== "0",
    );
    if (!res.destroyed) res.json({ update });
  });
  app.post("/live-codex/:id/attach", async (req, res) => {
    const { thread, viewerId } = req.body ?? {};
    if (
      !validThreadId(req.params.id) ||
      (viewerId !== undefined && !validThreadId(viewerId)) ||
      thread?.id !== req.params.id ||
      thread?.provider !== "codex"
    )
      throw new ServiceError("Invalid thread.", 400);
    await live.attach(thread as ThreadSummary, viewerId);
    res.json({ ok: true });
  });
  app.post("/live-codex/:id/questions", async (req, res) => {
    const { questionId, answers, requestId, viewerId } = req.body ?? {};
    if (
      !validThreadId(req.params.id) ||
      typeof questionId !== "string" ||
      !questionId ||
      questionId.length > 160 ||
      !validAnswers(answers) ||
      !validId(requestId) ||
      (viewerId !== undefined && !validThreadId(viewerId))
    )
      throw new ServiceError("Invalid question answer.", 400);
    await live.answerQuestion(
      req.params.id,
      questionId,
      answers,
      requestId,
      viewerId,
    );
    res.json({ ok: true });
  });
  app.post("/live-codex/:id/viewer-close", (req, res) => {
    const { viewerId } = req.body ?? {};
    if (!validThreadId(req.params.id) || !validThreadId(viewerId))
      throw new ServiceError("Invalid thread viewer.", 400);
    live.closeViewer(req.params.id, viewerId);
    res.json({ ok: true });
  });
  app.post("/live-codex/:id/turns", async (req, res) => {
    const turn = parseThreadTurn(
      req.body,
      (path) =>
        typeof path === "string" &&
        path.startsWith("/") &&
        !path.includes("\0"),
    );
    const thread = req.body?.thread;
    if (
      !turn ||
      !validThreadId(req.params.id) ||
      thread?.id !== req.params.id ||
      thread?.provider !== "codex"
    )
      throw new ServiceError("Invalid turn request.", 400);
    await live.send(thread, turn);
    res.json({ ok: true });
  });
  app.post("/live-codex/:id/interrupt", async (req, res) => {
    const { turnId } = req.body ?? {};
    if (!validThreadId(req.params.id) || !validId(turnId))
      throw new ServiceError("Invalid turn request.", 400);
    await live.interrupt(req.params.id, turnId);
    res.json({ ok: true });
  });
  app.post("/live-codex/:id/approvals", (req, res) => {
    const { approvalId, decision } = req.body ?? {};
    if (
      !validThreadId(req.params.id) ||
      typeof approvalId !== "string" ||
      (decision !== "accept" && decision !== "decline")
    )
      throw new ServiceError("Invalid approval.", 400);
    live.approve(req.params.id, approvalId, decision);
    res.json({ ok: true });
  });
}
