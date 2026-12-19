export type ThreadProvider = "codex" | "claude";
export type ThreadIdentity = { provider: ThreadProvider; id: string };
export type ThreadSummary = ThreadIdentity & {
  title: string;
  cwd: string;
  updatedAt: number;
  canResumeTerminal: boolean;
  repository?: string;
  model?: string;
  effort?: string;
  pinned?: boolean;
  live?: boolean;
};
export type ThreadTurnOptions = { model?: string; effort?: string };
export type ThreadModel = {
  id: string;
  label: string;
  isDefault: boolean;
  efforts: string[];
  defaultEffort?: string;
};
export const validThreadModelOption = (value: unknown): value is string =>
  typeof value === "string" &&
  /^[a-zA-Z0-9][a-zA-Z0-9._:/-]{0,119}$/.test(value);
export type ThreadCatalog = {
  threads: ThreadSummary[];
  warnings: Partial<Record<ThreadProvider, string>>;
  workspaces: { id: string; title: string }[];
  canStartCodex: boolean;
};
export type ThreadImage = {
  id: string;
  name: string;
  /** Private to the Mac service. Public snapshots omit the original path. */
  imagePath?: string;
};
export type ThreadContext = {
  repository?: {
    name: string;
    branch: string;
    changes?: { added: number; removed: number; files: number };
  };
};
export type ThreadIconReference = {
  kind: "app" | "site" | "mcp";
  id: string;
  name?: string;
};
export type ThreadIconImages = { light?: string; dark?: string };

export function validThreadIcon(kind: unknown, id: unknown): boolean {
  if (typeof id !== "string") return false;
  if (kind === "app") return /^[a-zA-Z0-9_-]{1,128}$/.test(id);
  if (kind === "mcp") return /^[a-zA-Z0-9_-]{1,512}$/.test(id);
  if (kind !== "site" || id.length > 253) return false;
  return (
    /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:[a-z]{2,63}|xn--[a-z0-9-]{2,59})$/.test(
      id,
    ) &&
    !/\.(?:localhost|local|internal|intranet|lan|home|corp|test|example|invalid|onion|arpa)$/.test(
      id,
    )
  );
}

export function threadSiteIcon(value: string): ThreadIconReference | undefined {
  try {
    const url = new URL(value);
    const id = url.hostname.replace(/\.$/, "");
    if (
      !["http:", "https:"].includes(url.protocol) ||
      url.username ||
      url.password ||
      !validThreadIcon("site", id)
    )
      return;
    return { kind: "site", id };
  } catch {
    return;
  }
}

/** Agent identities, instructions and replies stay on the Mac. The status of a
 * collaboration call is independent of the last known state of each agent. */
export type ThreadAgentActivity = {
  action:
    | "spawn"
    | "send"
    | "wait"
    | "close"
    | "resume"
    | "interrupt"
    | "list"
    | "complete";
  status: "inProgress" | "completed" | "failed" | "interrupted";
  targets: {
    name?: string;
    status?:
      | "pendingInit"
      | "running"
      | "interrupted"
      | "completed"
      | "errored"
      | "shutdown"
      | "notFound";
  }[];
};

export type ThreadItem = {
  id: string;
  kind: "prompt" | "answer" | "commentary" | "activity" | "summary";
  text: string;
  recordedAt?: number;
  agent?: ThreadAgentActivity;
  /** A ChatGPT message delivered from a different chat. */
  delegation?: { sentAt?: number };
  questions?: ThreadQuestion[];
  answeredQuestionIds?: string[];
  completedLabel?: string;
  label?: string;
  activeLabel?: string;
  icon?: ThreadIconReference;
  href?: string;
  imageName?: string;
  sources?: ThreadImage[];
  /** Private to the Mac service. Public snapshots omit the original path. */
  imagePath?: string;
};
export type ThreadTurn = {
  id: string;
  state: "running" | "completed" | "interrupted" | "failed";
  items: ThreadItem[];
  /** The recent snapshot omitted some of this turn's items. */
  partial?: boolean;
  startedAt?: number;
  durationMs?: number;
};
export type ThreadApproval = {
  id: string;
  title: string;
  detail: string;
};
export type ThreadQuestion = {
  id: string;
  title: string;
  header?: string;
  options: { label: string; description?: string }[];
  allowOther: boolean;
  secret?: boolean;
};
export type ThreadQuestionRequest = {
  id: string;
  questions: ThreadQuestion[];
};
export type ThreadQuestionAnswer = { id: string; answer: string };
export type ThreadHistoryPage = { turns: ThreadTurn[]; nextCursor?: string };
export const codexRecentHistoryLimit = 6;
export const maxThreadImages = 4;
export const maxThreadImageBytes = 5 * 1024 * 1024;
export const validThreadImageId = (value: unknown): value is string =>
  typeof value === "string" &&
  /^[0-9a-f]{64}--[\p{L}\p{N}._ -]{1,64}\.(?:png|jpg|gif|webp)$/u.test(value);
export type ThreadSnapshot = {
  thread: ThreadSummary;
  revision: string;
  turns: ThreadTurn[];
  hasOlderTurns?: boolean;
  approvals: ThreadApproval[];
  questions?: ThreadQuestionRequest[];
  canSend: boolean;
  canAttachImages?: boolean;
  canEnableWriting?: boolean;
  busy: boolean;
};
export type ThreadUpdate = { snapshot?: ThreadSnapshot };
export type ThreadSheet = {
  name: string;
  rows: { address: string; text: string; editable: boolean }[][];
};
export type ThreadArtifact = {
  name: string;
  type: string;
  text?: string;
  base64?: string;
  pages?: string[];
  pageCount?: number;
  previewURL?: string;
  sheets?: ThreadSheet[];
};
export const validThreadId = (value: unknown): value is string =>
  typeof value === "string" &&
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value);
