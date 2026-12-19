import { runningTurn } from "./thread-timeline.js";
import type {
  ThreadContext,
  ThreadImage,
  ThreadIconReference,
  ThreadSnapshot,
} from "../../../packages/protocol/src/threads.js";
import { threadSiteIcon } from "../../../packages/protocol/src/threads.js";

type Row = {
  id: string;
  name: string;
  symbol?: string;
  ref?: string;
  image?: ThreadImage;
  href?: string;
  glyph?: string;
  icon?: ThreadIconReference;
};

export function threadDetails(
  panel: HTMLElement,
  transcript: HTMLElement,
  open: (reference: string) => void,
  thumbnail: (image: ThreadImage) => HTMLButtonElement,
  clearPreviews: (container: HTMLElement) => void,
  renderIcon: (kind: string, reference?: ThreadIconReference) => HTMLElement,
) {
  let previous = "";
  const images = new Map<string, HTMLButtonElement>();
  const expanded = new Set<string>();

  function reset(): void {
    previous = "";
    expanded.clear();
    for (const image of images.values()) clearPreviews(image);
    images.clear();
    panel.replaceChildren();
  }

  function section(title: string): HTMLElement {
    const box = document.createElement("section");
    const heading = document.createElement("h3");
    heading.textContent = title;
    box.append(heading);
    return box;
  }

  function renderRow(row: Row): HTMLElement {
    if (row.image) {
      const existing = images.get(row.id);
      if (existing) return existing;
      const button = thumbnail(row.image);
      images.set(row.id, button);
      return button;
    }
    const line = document.createElement(
      row.href ? "a" : row.ref ? "button" : "div",
    );
    if (line instanceof HTMLAnchorElement && row.href) line.href = row.href;
    line.className = "details-row";
    if (line instanceof HTMLButtonElement) {
      line.type = "button";
      line.onclick = () => open(row.ref!);
    }
    const icon = row.glyph
      ? renderIcon(row.glyph, row.icon)
      : document.createElement("span");
    if (!row.glyph) {
      icon.setAttribute("aria-hidden", "true");
      icon.className = "details-icon";
      icon.textContent = row.symbol ?? "";
    }
    const text = document.createElement("span");
    text.textContent = row.name;
    text.title = row.name;
    line.append(icon, text);
    return line;
  }

  function renderRows(
    title: string,
    rows: Row[],
    first: number,
  ): HTMLElement[] {
    if (!rows.length) return [];
    const box = section(title);
    box.append(...rows.slice(0, first).map(renderRow));
    if (rows.length > first) {
      const more = document.createElement("details");
      more.open = expanded.has(title);
      more.ontoggle = () => {
        if (!more.isConnected) return;
        if (more.open) expanded.add(title);
        else expanded.delete(title);
      };
      const summary = document.createElement("summary");
      summary.textContent = `View all (${rows.length})`;
      more.append(summary, ...rows.slice(first).map(renderRow));
      box.append(more);
    }
    return [box];
  }

  function render(snapshot: ThreadSnapshot, context?: ThreadContext): void {
    const outputs = new Map<string, Row>();
    const sources = new Map<string, Row>();
    for (const element of Array.from(
      transcript.querySelectorAll<HTMLElement>(
        "a[data-artifact], .inline-preview[data-artifact], [data-output], .answer a[href^='http']",
      ),
    )) {
      const ref = element.dataset.artifact ?? element.dataset.output;
      if (ref) {
        const name =
          (element.matches("a") && element.textContent?.trim()) ||
          ref.split("/").at(-1) ||
          ref;
        outputs.set(ref, {
          id: ref,
          name,
          ref,
          ...(/\.html$/i.test(ref) ? { symbol: "◫" } : {}),
        });
      } else if (
        element instanceof HTMLAnchorElement &&
        /^https?:\/\//i.test(element.href)
      ) {
        const { href } = element;
        sources.set(href, {
          id: href,
          name: element.textContent?.trim() || new URL(href).hostname,
          href,
          glyph: "Web",
          icon: threadSiteIcon(href),
        });
      }
    }

    const live = runningTurn(snapshot.turns);
    const activity: Row[] = [];
    for (const turn of snapshot.turns) {
      for (const item of turn.items) {
        if (turn === live && item.activeLabel)
          activity.push({
            id: item.id,
            name: item.activeLabel,
            glyph: item.label ?? "Tool",
            icon: item.icon,
          });
        if (
          item.href &&
          item.icon?.kind === "site" &&
          !sources.has(item.href)
        ) {
          sources.set(item.href, {
            id: item.href,
            name: item.icon.id,
            href: item.href,
            glyph: "Web",
            icon: item.icon,
          });
        }
        for (const image of item.sources ?? []) {
          sources.set(image.id, { id: image.id, name: image.name, image });
        }
      }
    }

    const outputRows = [...outputs.values()].reverse().slice(0, 32);
    const sourceRows = [...sources.values()].reverse().slice(0, 32);
    const next = JSON.stringify([context, outputRows, activity, sourceRows]);
    if (next === previous) return;
    previous = next;
    for (const [id, image] of images) {
      if (!sourceRows.some((row) => row.id === id)) {
        clearPreviews(image);
        images.delete(id);
      }
    }

    const sections: HTMLElement[] = [];
    if (context?.repository) {
      const { name, branch, changes } = context.repository;
      const box = section("Changes");
      const row = renderRow({
        id: name,
        name: `${name} · ${branch}`,
        symbol: "⑂",
      });
      if (changes) {
        const stats = document.createElement("span");
        stats.className = "details-stats";
        stats.title = `Tracked changes against HEAD · ${changes.files} files`;
        const added = document.createElement("span");
        const removed = document.createElement("span");
        added.textContent = `+${changes.added.toLocaleString()}`;
        removed.textContent = `−${changes.removed.toLocaleString()}`;
        stats.append(added, removed);
        row.append(stats);
      }
      box.append(row);
      sections.push(box);
    }
    sections.push(...renderRows("Outputs", outputRows, 4));
    sections.push(...renderRows("Active work", activity, 3));
    sections.push(...renderRows("Sources", sourceRows, 3));
    if (!sections.length) {
      const message = document.createElement("p");
      message.className = "notice";
      message.textContent = context
        ? "No details for this thread yet."
        : "Loading details…";
      sections.push(message);
    }
    panel.replaceChildren(...sections);
  }

  return { render, reset };
}
