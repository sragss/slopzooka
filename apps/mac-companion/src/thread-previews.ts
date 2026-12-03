import type MarkdownIt from "markdown-it";
import type {
  ThreadArtifact as Artifact,
  ThreadSummary,
} from "../../../packages/protocol/src/threads.js";
import type { diagram as DiagramRenderer } from "./thread-diagram.js";
import type { rich as RichRenderer } from "./thread-rich.js";

type Markdown = ReturnType<typeof MarkdownIt>;

type Edit = string | number;
type Read = (
  reference: string,
  edits?: Record<string, Edit>,
) => Promise<Artifact>;
export type PreviewContext = { thread: ThreadSummary; read: Read };

const extensions =
  /\.(?:png|jpe?g|gif|webp|mp4|webm|mp3|wav|m4a|pdf|md|tex|html|xlsx|docx|pptx)$/i;
const inlineMedia = /\.(?:png|jpe?g|gif|webp|mp4|webm|mp3|wav|m4a)$/i;
const marker = /^\uE200visualize\uE202(.{1,1500})\uE201$/;
const libs = window as Window & {
  slzThreadRich?: { rich: typeof RichRenderer };
  slzThreadDiagram?: { diagram: typeof DiagramRenderer };
};
const loading = new Map<string, Promise<void>>();

function loadScript(name: "rich" | "diagram"): Promise<void> {
  let pending = loading.get(name);
  if (!pending) {
    const script = document.createElement("script");
    pending = new Promise<void>((resolve, reject) => {
      script.onload = () => resolve();
      script.onerror = () => {
        script.remove();
        loading.delete(name);
        reject(new Error("The preview renderer could not be loaded."));
      };
    });
    loading.set(name, pending);
    script.src = `./${name}.js`;
    document.head.append(script);
  }
  return pending;
}

function reference(url: string, context?: PreviewContext): string | undefined {
  if (!context || context.thread.provider !== "codex") return;
  try {
    url = decodeURIComponent(url);
  } catch {
    return;
  }
  // An address on the Mac's loopback interface isn't a headset URL.
  // The generated HTML counterpart uses the same file viewer and route.
  const loopback =
    /^https?:\/\/(?:127\.0\.0\.1|localhost)(?::\d+)?\/([^/?#]+\.html)$/i.exec(
      url,
    );
  if (loopback) return "outputs/" + loopback[1];
  const prefix = context.thread.cwd.replace(/\/$/, "") + "/outputs/";
  if (url.startsWith(prefix) && extensions.test(url)) {
    return "outputs/" + url.slice(prefix.length);
  }
  const m =
    /\/\.codex\/visualizations\/(\d{4}\/\d{2}\/\d{2})\/([^/]+)\/([^/]+\.html)$/i.exec(
      url,
    );
  if (m?.[2] === context.thread.id) return `visualizations/${m[1]}/${m[3]}`;
}

export function installPreviews(markdown: Markdown): void {
  const esc = markdown.utils.escapeHtml;
  const http = (url: string) => /^https?:\/\//i.test(url);
  markdown.validateLink = (url) =>
    http(url) || (/^\/(?!\/)/.test(url) && extensions.test(url));

  const linkOpen =
    markdown.renderer.rules.link_open ??
    ((tokens, index, options, _env, renderer) =>
      renderer.renderToken(tokens, index, options));
  markdown.renderer.rules.link_open = (
    tokens,
    index,
    options,
    env,
    renderer,
  ) => {
    const href = String(tokens[index]?.attrGet("href") ?? "");
    const local = reference(href, env?.preview as PreviewContext | undefined);
    if (local) return `<a href="#" data-artifact="${esc(local)}">`;
    return http(href) ? linkOpen(tokens, index, options, env, renderer) : "<a>";
  };

  markdown.renderer.rules.image = (tokens, index, _options, env) => {
    const token = tokens[index]!;
    const href = String(token.attrGet("src") ?? "");
    const local = reference(href, env?.preview as PreviewContext | undefined);
    if (!local || !inlineMedia.test(local)) return esc(token.content);
    return `<span class="inline-preview" data-artifact="${esc(local)}" data-caption="${esc(token.content)}"></span>`;
  };

  markdown.block.ruler.before(
    "fence",
    "threadPreview",
    (state, start, end, silent) => {
      const line = (row: number) =>
        state.src.slice(
          state.bMarks[row]! + state.tShift[row]!,
          state.eMarks[row]!,
        );
      const first = line(start);
      const viz = marker.exec(first);
      if (viz) {
        if (silent) return true;
        const token = state.push("threadWidget", "", 0);
        token.content = viz[1]!;
        state.line = start + 1;
        return true;
      }
      if (!first.startsWith("$$")) return false;
      let next = start;
      const sameLine = first.length > 4 && first.endsWith("$$");
      if (!sameLine) {
        if (first.trim() !== "$$") return false;
        while (++next < end && line(next).trim() !== "$$") {
          // Scan for the end of the display-math block.
        }
        if (next >= end) return false;
      }
      if (silent) return true;
      const token = state.push("threadMath", "", 0);
      token.content = sameLine
        ? first.slice(2, -2)
        : state.getLines(start + 1, next, state.blkIndent, false);
      state.line = next + 1;
      return true;
    },
    { alt: ["paragraph", "reference", "blockquote"] },
  );

  markdown.renderer.rules.threadMath = (tokens, index) =>
    `<pre class="preview-math" data-math>${esc(tokens[index]!.content)}</pre>`;
  markdown.renderer.rules.threadWidget = (tokens, index, _options, env) => {
    try {
      const spec = JSON.parse(tokens[index]!.content) as {
        path?: string;
        mode?: string;
      };
      const local =
        typeof spec.path === "string" &&
        reference(spec.path, env?.preview as PreviewContext | undefined);
      if (local) {
        const width = spec.mode === "wide" ? "wide" : "regular";
        const label = local
          .split("/")
          .at(-1)!
          .replace(/\.html$/i, "")
          .replaceAll("-", " ");
        return `<div class="preview-widget" data-width="${width}" data-output="${esc(local)}"><button type="button" data-widget="${esc(local)}">Run preview · ${esc(label)}</button></div>`;
      }
    } catch {
      /* A malformed visualization marker gets the text fallback. */
    }
    return '<p class="preview-status">Interactive preview unavailable</p>';
  };
}

function element<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  text?: string,
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  return node;
}

function failure(container: HTMLElement, error: unknown): void {
  const notice = element(
    "p",
    error instanceof Error ? error.message : "Preview unavailable",
  );
  notice.className = "preview-status";
  container.replaceChildren(notice);
}

function bytes(artifact: Artifact): Uint8Array<ArrayBuffer> {
  const decoded = atob(artifact.base64 ?? "");
  const output = new Uint8Array(decoded.length);
  for (let i = 0; i < decoded.length; i++) output[i] = decoded.charCodeAt(i);
  return output;
}

const blobURLs = new WeakMap<HTMLElement, string>();
export function clearPreviews(node: HTMLElement): void {
  for (const child of Array.from(
    node.querySelectorAll<HTMLElement>("[data-preview-blob]"),
  )) {
    const url = blobURLs.get(child);
    if (url) URL.revokeObjectURL(url);
  }
}

function blob(node: HTMLElement, content: Blob): string {
  const url = URL.createObjectURL(content);
  node.dataset.previewBlob = "";
  blobURLs.set(node, url);
  return url;
}

function media(artifact: Artifact, label: string): HTMLElement {
  const [kind] = artifact.type.split("/");
  const data = new Blob([bytes(artifact)], { type: artifact.type });
  if (kind === "image") {
    const image = element("img");
    image.alt = label;
    image.src = blob(image, data);
    return image;
  }
  const tag = element(kind === "video" ? "video" : "audio");
  tag.controls = true;
  tag.preload = "metadata";
  tag.setAttribute("aria-label", label);
  tag.src = blob(tag, data);
  if (tag instanceof HTMLVideoElement) return tag;
  const card = element("span");
  card.className = "audio-preview";
  card.append(element("strong", artifact.name), tag);
  return card;
}

function htmlFrame(artifact: Artifact): HTMLIFrameElement {
  const frame = element("iframe");
  frame.title = artifact.name;
  frame.setAttribute("sandbox", "allow-scripts");
  frame.referrerPolicy = "no-referrer";
  const url = artifact.previewURL;
  if (
    !url ||
    !/^(?:\/thread\/preview\/|slz-thread-preview:\/\/asset\/)[a-f0-9-]{36}$/i.test(
      url,
    )
  )
    throw new Error("The interactive preview has expired.");
  frame.src = url;
  return frame;
}

function documentPages(container: HTMLElement, artifact: Artifact): void {
  const pages = artifact.pages ?? [];
  if (!pages.length) throw new Error("No preview pages are available.");
  const tools = element("div");
  const frame = element("div");
  const prev = element("button", "Previous");
  const next = element("button", "Next");
  const zoom = element("button", "Zoom in");
  const status = element("span");
  tools.className = "preview-controls";
  tools.append(prev, status, next, zoom);
  frame.className = "document-page";
  container.replaceChildren(tools, frame);
  let page = 0;
  const draw = () => {
    prev.disabled = page === 0;
    next.disabled = page >= pages.length - 1;
    status.textContent = `Page ${page + 1} of ${artifact.pageCount ?? pages.length}`;
    if (next.disabled && (artifact.pageCount ?? 0) > pages.length)
      status.textContent += " · Preview limit";
    clearPreviews(frame);
    const image = media(
      { name: artifact.name, type: "image/jpeg", base64: pages[page] },
      `Page ${page + 1}`,
    );
    frame.replaceChildren(image);
  };
  prev.onclick = () => {
    page--;
    draw();
  };
  next.onclick = () => {
    page++;
    draw();
  };
  zoom.onclick = () => {
    zoom.textContent = frame.classList.toggle("preview-zoomed")
      ? "Zoom out"
      : "Zoom in";
  };
  draw();
}

function spreadsheet(
  container: HTMLElement,
  artifact: Artifact,
  ref: string,
  read: Read,
): void {
  const view = element("div");
  view.className = "table-scroll spreadsheet-preview";
  const tabs = element("select");
  tabs.setAttribute("aria-label", "Sheet");
  const status = element("p");
  status.className = "preview-status";
  status.setAttribute("role", "status");
  const caption = element("p", "Edits are local to this preview");
  caption.className = "preview-status";
  const edits: Record<string, Edit> = {};
  let sheets = artifact.sheets ?? [];
  let selected = 0;
  let request = 0;
  const draw = () => {
    const sheet = sheets[selected];
    if (!sheet) return;
    const table = element("table");
    const headings = table.createTHead().insertRow();
    headings.append(element("th", "Row"));
    for (let i = 0; i < (sheet.rows[0]?.length ?? 0); i++) {
      headings.append(element("th", String.fromCharCode(65 + i)));
    }
    const body = table.createTBody();
    for (const [y, cells] of sheet.rows.entries()) {
      const row = body.insertRow();
      const number = element("th", String(y + 1));
      number.scope = "row";
      row.append(number);
      for (const cell of cells) {
        const td = row.insertCell();
        if (!cell.editable) {
          td.textContent = cell.text;
          continue;
        }
        const input = element("input");
        input.value = cell.text;
        input.maxLength = 2000;
        input.setAttribute("aria-label", cell.address);
        const sheetIndex = selected;
        input.onkeydown = (event) => {
          if (event.key === "Enter") input.blur();
        };
        input.onchange = () => {
          const value = input.value;
          const numeric = /^-?(?:\d+(?:\.\d*)?|\.\d+)$/.test(value)
            ? Number(value)
            : NaN;
          edits[`${sheetIndex}:${cell.address}`] = Number.isFinite(numeric)
            ? numeric
            : value;
          const id = ++request;
          status.textContent = "Calculating…";
          void read(ref, edits)
            .then((reply) => {
              if (id !== request) return;
              sheets = reply.sheets ?? sheets;
              status.textContent = "";
              draw();
            })
            .catch((error: unknown) => {
              if (id === request)
                status.textContent =
                  error instanceof Error ? error.message : "Calculation failed";
            });
        };
        td.append(input);
      }
    }
    view.replaceChildren(table);
  };
  tabs.replaceChildren(
    ...sheets.map((sheet, index) => new Option(sheet.name, String(index))),
  );
  tabs.hidden = sheets.length < 2;
  tabs.onchange = () => {
    selected = Number(tabs.value);
    draw();
  };
  container.replaceChildren(tabs, caption, view, status);
  draw();
}

export async function openFile(
  ref: string,
  context: PreviewContext,
  markdown: Markdown,
  name?: string,
): Promise<void> {
  const dialog = element("dialog");
  const close = element("button", "Close");
  const title = element("h2", name ?? ref.split("/").at(-1));
  const header = element("div");
  const content = element("div", "Loading preview…");
  dialog.className = "file-preview";
  dialog.setAttribute("aria-label", title.textContent ?? "File preview");
  header.className = "preview-controls";
  header.append(title, close);
  content.className = "file-preview-body";
  dialog.append(header, content);
  close.onclick = () => dialog.close();
  dialog.onclose = () => {
    clearPreviews(content);
    dialog.remove();
  };
  document.body.append(dialog);
  dialog.showModal();
  try {
    const artifact = await context.read(ref);
    if (!dialog.isConnected) return;
    if (artifact.type === "document-pages") documentPages(content, artifact);
    else if (artifact.type === "spreadsheet")
      spreadsheet(content, artifact, ref, context.read);
    else if (artifact.type === "text/html")
      content.replaceChildren(htmlFrame(artifact));
    else if (artifact.type === "text/markdown") {
      content.classList.add("answer");
      content.innerHTML = markdown.render(artifact.text ?? "");
      enhancePreviews(content, undefined, markdown);
    } else if (artifact.type === "text/x-tex") {
      const source = element("pre", artifact.text);
      content.replaceChildren(source);
      if (artifact.pages?.length) {
        const pages = element("div");
        content.classList.add("tex-preview");
        content.append(pages);
        documentPages(pages, artifact);
      }
    } else content.replaceChildren(media(artifact, artifact.name));
  } catch (error) {
    if (dialog.isConnected) failure(content, error);
  }
}

export function viewedThumbnail(
  id: string,
  name: string,
  context: PreviewContext | undefined,
  markdown: Markdown,
  compact = false,
): HTMLButtonElement {
  const button = element("button");
  const thumb = element("span", compact ? undefined : name);
  thumb.className = "viewed-preview-image";
  button.append(thumb);
  if (compact) button.append(element("span", name));
  button.type = "button";
  button.className = compact ? "details-source-image" : "viewed-thumbnail";
  button.setAttribute("aria-label", `Open ${name}`);
  button.title = name;
  button.disabled = !context;
  if (!context) return button;
  button.onclick = () => void openFile("viewed/" + id, context, markdown, name);
  const observer = new IntersectionObserver((entries) => {
    if (!entries.some((entry) => entry.isIntersecting)) return;
    observer.disconnect();
    void context
      .read("viewed-thumbnail/" + id)
      .then((artifact) => {
        if (button.isConnected) thumb.replaceChildren(media(artifact, ""));
      })
      .catch(() => {
        button.dataset.unavailable = "";
      });
  });
  observer.observe(button);
  return button;
}

export function enhancePreviews(
  node: HTMLElement,
  context: PreviewContext | undefined,
  markdown: Markdown,
): void {
  if (context) {
    for (const link of Array.from(
      node.querySelectorAll<HTMLAnchorElement>("a[data-artifact]"),
    )) {
      link.onclick = (event) => {
        event.preventDefault();
        void openFile(link.dataset.artifact!, context, markdown);
      };
    }
    for (const holder of Array.from(
      node.querySelectorAll<HTMLElement>(".inline-preview"),
    )) {
      const start = () => {
        const caption =
          holder.dataset.caption || holder.dataset.artifact!.split("/").at(-1)!;
        holder.textContent = "Loading preview…";
        void context
          .read(holder.dataset.artifact!)
          .then((artifact) => {
            if (holder.isConnected)
              holder.replaceChildren(media(artifact, caption));
          })
          .catch((error: unknown) => failure(holder, error));
      };
      // Loading media lazily keeps multiple-viewer catch-up inexpensive.
      const observer = new IntersectionObserver((entries) => {
        if (entries.some((entry) => entry.isIntersecting)) {
          observer.disconnect();
          start();
        }
      });
      observer.observe(holder);
    }
    for (const button of Array.from(
      node.querySelectorAll<HTMLButtonElement>("button[data-widget]"),
    )) {
      button.onclick = () => {
        button.disabled = true;
        void context
          .read(button.dataset.widget!)
          .then((artifact) => {
            const holder = button.parentElement;
            if (!holder) return;
            const frame = htmlFrame(artifact);
            holder.replaceChildren(frame);
            if (holder.dataset.width === "wide") {
              const resize = element("button", "Expand preview");
              resize.setAttribute("aria-expanded", "false");
              resize.onclick = () => {
                const expanded = holder.classList.toggle("widget-expanded");
                resize.setAttribute("aria-expanded", String(expanded));
                resize.textContent = expanded
                  ? "Return to thread"
                  : "Expand preview";
              };
              holder.prepend(resize);
            }
          })
          .catch((error: unknown) => {
            button.disabled = false;
            button.title =
              error instanceof Error ? error.message : "Preview unavailable";
            button.textContent = button.title;
          });
      };
    }
  }

  const blocks = node.querySelectorAll<HTMLElement>(
    "[data-math], .code-block code[class*='language-']",
  );
  if (!blocks.length) return;
  void loadScript("rich")
    .then(async () => {
      const { rich } = libs.slzThreadRich!;
      for (const block of Array.from(blocks)) {
        if (!block.isConnected) continue;
        const source = block.textContent ?? "";
        if (source.length > 6000) continue;
        try {
          if (block.hasAttribute("data-math")) {
            const formula = element("div");
            formula.className = "preview-math";
            formula.innerHTML = rich.math(source);
            block.replaceWith(formula);
          } else {
            const language =
              Array.from(block.classList)
                .find((name) => name.startsWith("language-"))
                ?.slice(9) ?? "";
            if (language === "mermaid") {
              await loadScript("diagram");
              const svg = await libs.slzThreadDiagram!.diagram(source);
              if (!block.isConnected) continue;
              const image = element("img");
              image.alt = "Mermaid diagram";
              image.className = "preview-diagram";
              image.src = blob(
                image,
                new Blob([svg], { type: "image/svg+xml" }),
              );
              block.closest(".code-block")?.replaceWith(image);
            } else {
              const highlighted = rich.highlight(source, language);
              if (highlighted) block.innerHTML = highlighted;
            }
          }
        } catch {
          /* Keep source visible if a renderer rejects it. */
        }
      }
    })
    .catch(() => {});
}
