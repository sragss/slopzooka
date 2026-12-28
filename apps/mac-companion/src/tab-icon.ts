// Keep a recognizable shape at 16px, even when six tabs obscure their titles.
// Only static paths enter the data URL. Never include thread or terminal text.
const bubble =
  '<path d="M4 1h8a4 4 0 0 1 4 4v5a3 3 0 0 1-3 3H7l-4 3v-3a3 3 0 0 1-3-3V5a4 4 0 0 1 4-4"/>';
const icons = {
  working: `<g fill="#087ff5">${bubble}</g><path stroke="white" stroke-width="2.4" stroke-linecap="round" d="M4 7h.01M8 7h.01M12 7h.01"/>`,
  question: `<g fill="#ffab34">${bubble}</g><path fill="none" stroke="#311e00" stroke-linecap="round" stroke-width="2" d="M5.7 5.3C6 2.3 11 2.7 10.3 5.5 10 6.8 8 6.8 8 8M8 10.6h.01"/>`,
  alert:
    '<circle cx="8" cy="8" r="8" fill="#ffab34"/><path stroke="#311e00" stroke-width="2.4" stroke-linecap="round" d="M8 3.8v4.9M8 12.2h.01"/>',
  terminal:
    '<rect width="16" height="16" rx="4" fill="#323238"/><path fill="none" stroke="white" stroke-width="1.8" d="m3 4 4 4-4 4m5-1h5"/>',
};

export function setTabIcon(state: keyof typeof icons | "default") {
  const existing = document.querySelector<HTMLLinkElement>('link[rel="icon"]');
  if (existing?.dataset.state === state) return;
  const link = existing ?? document.createElement("link");
  link.rel = "icon";
  link.dataset.state = state;
  link.removeAttribute("sizes");
  link.type = state === "default" ? "image/png" : "image/svg+xml";
  link.href =
    state === "default"
      ? "/favicon.png"
      : "data:image/svg+xml," +
        encodeURIComponent(
          `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">${icons[state]}</svg>`,
        );
  if (!existing) document.head.append(link);
}
