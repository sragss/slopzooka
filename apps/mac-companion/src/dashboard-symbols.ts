// Local line icons for dashboard controls. Text supplies the accessible names.
const paths = {
  chat: "M7 4h10a4 4 0 0 1 4 4v5a4 4 0 0 1-4 4h-5l-5.5 3.5V17A4 4 0 0 1 3 13V8a4 4 0 0 1 4-4Z M8 9h8 M8 12.5h5",
  branch:
    "M7 8v8m0-2h7a3 3 0 0 0 3-3V8 M5 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0 M5 18a2 2 0 1 0 4 0 2 2 0 1 0-4 0 M15 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0",
  folder:
    "M2.5 8V6.5A2.5 2.5 0 0 1 5 4h4l2.5 2.5H19A2.5 2.5 0 0 1 21.5 9v8a2.5 2.5 0 0 1-2.5 2.5H5A2.5 2.5 0 0 1 2.5 17V8Z M2.5 9.5h19",
  terminal:
    "M5 4.5h14a2.5 2.5 0 0 1 2.5 2.5v10a2.5 2.5 0 0 1-2.5 2.5H5A2.5 2.5 0 0 1 2.5 17V7A2.5 2.5 0 0 1 5 4.5Z M7 9l3 3-3 3m6 0h4",
  globe:
    "M3 12a9 9 0 1 0 18 0 9 9 0 1 0-18 0 M3 12h18 M8 12a4 9 0 1 0 8 0 4 9 0 1 0-8 0",
  report: "M12 3a9 9 0 1 0 0 18 9 9 0 1 0 0-18 M12 7.5v5.8m0 3.2v.1",
  external: "M6 18 18 6 M7 6h11v11",
  plus: "M5 12h14M12 5v14",
  search: "M3 10a7 7 0 1 0 14 0 7 7 0 1 0-14 0 M15 15l6 6",
};

export function symbol(name: keyof typeof paths) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(svg.namespaceURI, "path");
  path.setAttribute("d", paths[name]);
  svg.append(path);
  return svg;
}
