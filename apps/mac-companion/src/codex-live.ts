import { forkCodexWorktree } from "./codex-worktrees.js";
import { createHash, randomUUID } from "node:crypto";
import type { Express } from "express";
import {
  validThreadId,
  maxThreadImages,
  validThreadModelOption,
  type ThreadModel,
  type ThreadTurnOptions,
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
  boundedTurns,
  codexItem,
  codexSummary,
  codexTurn,
  readCodexTurns,
  summaryHeading,
  threadItemLimit,
  threadTextLimit,
  threadTitle,
} from "./thread-projection.js";
import { CodexThreads } from "./codex-threads.js";
import { ServiceError } from "./errors.js";
import {
  blockingQuestions,
  encodeAsyncReply,
  pendingAsyncQuestions,
  validAnswers,
} from "./thread-questions.js";
import type { Logger } from "./logger.js";

export const LIVE_CODEX_CAPABILITY = "live-codex-v1";
export const CODEX_IMAGE_CAPABILITY = "codex-turn-images-v1";
export const CODEX_MODEL_CAPABILITY = "codex-turn-model-v1";
export const CODEX_WRITE_ATTACH_CAPABILITY = "codex-write-attach-v1";
export const CODEX_VIEWER_CLOSE_CAPABILITY = "codex-viewer-close-v1";
export const CODEX_BRANCH_CAPABILITY = "codex-branch-v1";
export const CODEX_END_CAPABILITY = "codex-end-v1";
export const CODEX_STEER_CAPABILITY = "codex-steer-v1";
const idleRetention = 10 * 60_000;
const viewerCloseGrace = 2_000;
const firstReleaseRetry = 1_000;
const releaseRetryInterval = 30_000;
const retryWindow = 60 * 60_000;
const liveThreadLimit = 32;
const definitive = (error: unknown) =>
  error instanceof ServiceError && error.statusCode < 500;
const terminalWriterConflict = () => new ServiceError(terminalCodexWriter, 409);

type Approval = ThreadApproval & { rpcID: number | string; resolving: boolean };
type BlockingQuestion = ThreadQuestionRequest & { rpcID: number | string };
type Run = {
  thread: ThreadSummary;
  instanceID: string;
  revision: number;
  turns: ThreadTurn[];
  hasOlderTurns: boolean;
  approvals: Map<string, Approval>;
  blockingQuestions: Map<string, BlockingQuestion>;
  answeredQuestions: Set<string>;
  questionReplies: Map<
    string,
    { requestID: string; fingerprint: string; result: Promise<void> }
  >;
  interrupt?: { turnID: string; result: Promise<void> };
  busy: boolean;
  attached: boolean;
  attaching?: Promise<void>;
  actions: Map<
    string,
    {
      text: string;
      images: string[];
      options: ThreadTurnOptions;
      allowSteering: boolean;
      result: Promise<void>;
    }
  >;
  waiters: Set<() => void>;
  lastAccess: number;
  legacyViewerAt?: number;
  viewerClosedAt?: number;
  releaseRetryAt?: number;
  releasing?: Promise<void>;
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
  ) {
    this.history = new CodexThreads(logger, environment);
  }

  owns(id: string): boolean {
    const run = this.runs.get(id);
    return !!run && (run.attached || run.busy || !!run.attaching);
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
      .filter((run) => !writersOnly || run.attached)
      .map((run) => ({ ...run.thread, live: run.busy }));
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
            Object.assign(run, await readCodexTurns(this.history, thread.id));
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
        run.attached = this.connection === connection;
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
    if (run.attached) return;
    return (run.attaching ??= this.resume(run).finally(() => {
      run.attaching = undefined;
      this.changed(run);
    }));
  }

  private async resume(run: Run): Promise<void> {
    // Refresh on every attempt and finish loading before live events can arrive.
    Object.assign(run, await readCodexTurns(this.history, run.thread.id));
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
    run.attached = true;
  }

  async send(
    thread: ThreadSummary,
    requestID: string,
    text: string,
    options: ThreadTurnOptions,
    images: string[],
    viewerID?: string,
    allowSteering = false,
  ): Promise<void> {
    await this.waitForWriterRelease(thread.id);
    const existing = this.admitWriter(thread.id, viewerID);
    const previous = existing?.actions.get(requestID);
    if (previous) {
      if (
        previous.text !== text ||
        previous.options.model !== options.model ||
        previous.options.effort !== options.effort ||
        previous.allowSteering !== allowSteering ||
        JSON.stringify(previous.images) !== JSON.stringify(images)
      )
        throw new ServiceError("Send request was already used.", 409);
      return previous.result;
    }
    if (this.terminals.hasCodexTerminal(thread.id))
      throw terminalWriterConflict();
    const active = existing?.busy ? existing.turns.at(-1) : undefined;
    if (existing?.busy && !allowSteering)
      throw new ServiceError(
        "This thread is already running. Wait for it to finish.",
        409,
      );
    if (existing?.busy && active?.state !== "running")
      throw new ServiceError("Wait for the current turn to start.", 409);
    const run = existing ?? this.retainRun(thread);
    if (run.actions.size >= 256)
      throw new ServiceError(
        "This thread reached its live request limit.",
        409,
      );
    const result = active
      ? this.steerTurn(run, active.id, requestID, text)
      : this.sendTurn(run, requestID, text, options, images);
    run.actions.set(requestID, {
      text,
      images,
      options,
      allowSteering,
      result,
    });
    void result.catch((error) => {
      if (definitive(error)) run.actions.delete(requestID);
    });
    return result;
  }

  private async sendTurn(
    run: Run,
    requestID: string,
    text: string,
    options: ThreadTurnOptions,
    images: string[],
  ): Promise<void> {
    run.busy = true;
    this.changed(run);
    try {
      await this.ensureAttached(run);
      await this.rpc().request("turn/start", {
        threadId: run.thread.id,
        clientUserMessageId: requestID,
        input: [
          ...(text ? [{ type: "text", text, text_elements: [] }] : []),
          ...images.map((path) => ({ type: "localImage", path })),
        ],
        ...options,
      });
      if (options.model || options.effort) {
        run.thread = {
          ...run.thread,
          model: options.model ?? run.thread.model,
          effort: options.effort ?? run.thread.effort,
        };
        this.changed(run);
      }
    } catch (error) {
      if (!run.turns.some((turn) => turn.state === "running")) run.busy = false;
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
    await this.rpc().request("turn/steer", {
      threadId: run.thread.id,
      expectedTurnId: turnID,
      clientUserMessageId: requestID,
      input: [{ type: "text", text, text_elements: [] }],
    });
  }

  async interrupt(threadID: string, turnID: string): Promise<void> {
    const run = this.runs.get(threadID);
    const turn = run?.turns.at(-1);
    if (
      !run?.busy ||
      turn?.id !== turnID ||
      turn.state !== "running" ||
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
        await run.attaching?.catch(() => {});
        if (run.busy) {
          const turn = run.turns.at(-1);
          if (turn?.state !== "running")
            throw new ServiceError(
              "Codex is starting a turn. Try again shortly.",
              409,
            );
          await this.interrupt(id, turn.id).catch((error: unknown) => {
            if (run.busy) throw error;
          });
          const deadline = Date.now() + 5000;
          while (run.busy && Date.now() < deadline)
            await this.waitForChange(run, deadline - Date.now());
          if (run.busy)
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
    const approval = run?.approvals.get(approvalID);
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
    if (!run?.attached)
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
    const blocking = run.blockingQuestions.get(questionID);
    const request =
      blocking ??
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
      if (blocking) {
        const response = Object.fromEntries(
          request.questions.map(({ id }) => {
            const answer = answers.get(id);
            return [id, { answers: answer ? [answer] : [] }];
          }),
        );
        this.rpc().respond(blocking.rpcID, { answers: response });
        run.blockingQuestions.delete(questionID);
      } else {
        const text = encodeAsyncReply(request.questions, answers);
        await this.send(run.thread, requestID, text, {}, [], viewerID, true);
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
  ): Promise<ThreadUpdate | null> {
    // A null ID is a viewer running an older client. Internal reads omit it.
    if (viewerID && !this.seeViewer(id, viewerID)) return null;
    const run = this.viewableRun(id);
    if (!run) return null;
    if (viewerID !== undefined) run.lastAccess = Date.now();
    if (viewerID === null) run.legacyViewerAt = run.lastAccess;
    if (after === this.revision(run) && run.waiters.size < 32)
      await this.waitForChange(run, 3500, signal);
    if (this.viewableRun(id) !== run) return null;
    if (after === this.revision(run)) return {};
    const snapshot = (run.snapshot ??= {
      thread: { ...run.thread, live: run.busy },
      revision: this.revision(run),
      turns: boundedTurns(run.turns),
      hasOlderTurns: run.hasOlderTurns,
      approvals: [...run.approvals.values()]
        .filter((a) => !a.resolving)
        .map(({ id, title, detail }) => ({ id, title, detail })),
      questions: [
        ...[...run.blockingQuestions.values()].map(({ id, questions }) => ({
          id,
          questions,
        })),
        ...pendingAsyncQuestions(run.turns, run.answeredQuestions)
          .reverse()
          .slice(0, 6),
      ],
      canSend: run.attached,
      busy: run.busy,
    });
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
    return run && !run.releasing && (run.attached || run.busy)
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
      hasOlderTurns: false,
      approvals: new Map(),
      blockingQuestions: new Map(),
      answeredQuestions: new Set(),
      questionReplies: new Map(),
      busy: false,
      attached: false,
      actions: new Map(),
      waiters: new Set(),
      lastAccess: Date.now(),
      idle: undefined,
    };
  }

  private armIdle(run: Run): void {
    if (
      this.stopped ||
      run.busy ||
      run.attaching ||
      run.releasing ||
      run.ending ||
      run.idle
    )
      return;
    run.idle = setTimeout(
      () => {
        run.idle = undefined;
        if (run.busy || run.attaching || run.releasing || run.ending) return;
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

  private async detach(run: Run): Promise<void> {
    const threadId = run.thread.id;
    if (run.attached)
      await this.connection?.request("thread/unsubscribe", { threadId });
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
          run.attached = false;
          run.busy = false;
          run.approvals.clear();
          run.blockingQuestions.clear();
          run.interrupt = undefined;
          for (const turn of run.turns)
            if (turn.state === "running") turn.state = "interrupted";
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
        if (!run || !questions.length || run.blockingQuestions.size >= 8) {
          this.connection?.rejectRequest(message.id);
        } else {
          const id = randomUUID();
          run.blockingQuestions.set(id, { id, rpcID: message.id, questions });
          this.changed(run);
        }
      } else {
        this.approvalRequest(run, message.id, string(message.method), params);
      }
      return;
    }
    if (!run) return;
    switch (message.method) {
      case "turn/started":
      case "turn/completed": {
        const turn = codexTurn(object(params.turn));
        if (!turn) return;
        const existing = run.turns.find((entry) => entry.id === turn.id);
        if (existing) {
          existing.state = turn.state;
          existing.durationMs =
            turn.durationMs ??
            (turn.state !== "running" && existing.startedAt
              ? Date.now() - existing.startedAt
              : undefined);
          for (const item of turn.items) this.upsert(existing, item);
        } else {
          if (turn.state === "running") turn.startedAt ??= Date.now();
          run.turns.push(turn);
          if (run.turns.length > 8) {
            run.turns.shift();
            run.hasOlderTurns = true;
          }
        }
        run.busy = message.method === "turn/started";
        run.thread.updatedAt = Date.now();
        if (!run.busy) {
          run.approvals.clear();
          run.blockingQuestions.clear();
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
        run.thread.title = threadTitle(
          string(params.threadName),
          run.thread.title,
        );
        break;
      }
      case "serverRequest/resolved":
        for (const [id, approval] of run.approvals) {
          if (approval.rpcID === params.requestId) run.approvals.delete(id);
          for (const [id, question] of run.blockingQuestions)
            if (question.rpcID === params.requestId)
              run.blockingQuestions.delete(id);
        }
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
      run.approvals.size >= 8 ||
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
    run.approvals.set(approvalId, {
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
    const {
      requestId,
      text,
      thread,
      model,
      effort,
      viewerId,
      images = [],
      allowSteering = false,
    } = req.body ?? {};
    if (
      !validThreadId(req.params.id) ||
      (viewerId !== undefined && !validThreadId(viewerId)) ||
      !validId(requestId) ||
      typeof text !== "string" ||
      !Array.isArray(images) ||
      typeof allowSteering !== "boolean" ||
      (allowSteering &&
        (images.length > 0 || model !== undefined || effort !== undefined)) ||
      images.length > maxThreadImages ||
      images.some(
        (image: unknown) =>
          typeof image !== "string" ||
          !image.startsWith("/") ||
          image.includes("\0"),
      ) ||
      (!text.trim() && !images.length) ||
      text.length > 16_000 ||
      (model !== undefined && !validThreadModelOption(model)) ||
      (effort !== undefined && !validThreadModelOption(effort)) ||
      thread?.id !== req.params.id ||
      thread?.provider !== "codex"
    )
      throw new ServiceError("Invalid turn request.", 400);
    await live.send(
      thread as ThreadSummary,
      requestId,
      text,
      { model, effort },
      images,
      viewerId,
      allowSteering,
    );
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
