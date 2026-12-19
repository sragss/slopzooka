import type {
  ThreadIconImages,
  ThreadIconReference,
} from "../../../packages/protocol/src/threads.js";

const toolGlyphs: Record<string, string> = {
  Agents:
    "M14 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0Z M2 20c0-7 16-7 16 0 M17 5a3.3 3.3 0 0 1 0 6.5 M19 15q3 1 3 4",
  AgentStart:
    "M13 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0Z M2 20c0-7 14-7 14 0 M19 6v6 M16 9h6",
  AgentSend: "M4 4h16v12H9l-5 4z M8 10h8 M13 7l3 3-3 3",
  AgentWait:
    "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z M8 12h.1 M12 12h.1 M16 12h.1",
  AgentClose: "M13 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0Z M2 20c0-7 14-7 14 0 M16 9h6",
  AgentResume: "M4 10a8 8 0 1 1 2 8 M4 4v6h6 M11 9l4 3-4 3z",
  AgentDone: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z M8 12l3 3 5-6",
  AgentStop: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z M9 9h6v6H9z",
  AgentError: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z M12 7v6 M12 16h.1",
  Command: "M3 5h18v14H3z M7 9l3 3-3 3 M13 15h4",
  Files: "M6 3h8l4 4v14H6z M14 3v5h4 M9 12h6 M9 16h6",
  Folder: "M3 7V5h7l2 2h9v13H3z",
  Thread: "M4 4h16v12H9l-5 4z M8 9h8 M8 12h5",
  Images: "M6 6h15v14H6z M3 16V3h14 M7 17l4-4 3 3 3-4 4 5",
  Plan: "M9 5h11 M9 12h11 M9 19h11 M4 5h.01 M4 12h.01 M4 19h.01",
  Search: "M19 10a7 7 0 1 1-14 0 7 7 0 0 1 14 0Z M15 15l5 5",
  Elapsed: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z M12 7v5l3 2",
  MCP: "M8 3v5 M16 3v5 M6 8h12v3a6 6 0 0 1-6 6v4 M6 8v3a6 6 0 0 0 6 6",
  Tool: "M15 5l4 4 M5 19l2-5 9-9a2.8 2.8 0 0 1 4 4l-9 9-6 1Z",
  Activity: "M12 3l2.4 6.6L21 12l-6.6 2.4L12 21l-2.4-6.6L3 12l6.6-2.4Z",
  Web: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z M3 12h18 M12 3a14 14 0 0 1 0 18 14 14 0 0 1 0-18Z",
  Browser: "M3 5h18v14H3z M3 9h18 M6 7h.01 M9 7h.01",
};

export function threadIconRenderer(
  loadIcon: (reference: ThreadIconReference) => Promise<ThreadIconImages>,
) {
  const cache = new Map<string, Promise<ThreadIconImages>>();

  function lookup(reference: ThreadIconReference): Promise<ThreadIconImages> {
    const key = `${reference.kind}:${reference.id}`;
    const cached = cache.get(key);
    if (cached) return cached;
    if (cache.size >= 48) cache.delete(cache.keys().next().value!);
    const result = loadIcon(reference).catch((): ThreadIconImages => ({}));
    cache.set(key, result);
    return result;
  }

  return drawActivityIcon;

  function drawActivityIcon(
    slot: HTMLElement,
    kind: string,
    reference?: ThreadIconReference,
  ): void {
    const key = JSON.stringify([kind, reference?.kind, reference?.id]);
    if (slot.dataset.icon === key) return;
    slot.dataset.icon = key;
    const ns = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(ns, "svg");
    svg.setAttribute("viewBox", "0 0 24 24");
    const stroke = document.createElementNS(ns, "path");
    stroke.setAttribute("d", toolGlyphs[kind] ?? toolGlyphs.Tool!);
    svg.append(stroke);
    slot.replaceChildren(svg);
    if (!reference) return;

    void lookup(reference).then(({ light, dark }) => {
      const icon = light || dark;
      if (!icon || slot.dataset.icon !== key) return;
      const picture = document.createElement("picture");
      if (light && dark && light !== dark) {
        const source = document.createElement("source");
        source.media = "(prefers-color-scheme: dark)";
        source.srcset = dark;
        picture.append(source);
      }
      const image = document.createElement("img");
      image.alt = "";
      image.addEventListener(
        "load",
        () => {
          if (slot.dataset.icon === key) slot.replaceChildren(picture);
        },
        { once: true },
      );
      picture.append(image);
      image.src = icon;
    });
  }
}

export function activityIcon(): HTMLElement {
  const icon = document.createElement("span");
  icon.className = "activity-icon";
  icon.setAttribute("aria-hidden", "true");
  return icon;
}
