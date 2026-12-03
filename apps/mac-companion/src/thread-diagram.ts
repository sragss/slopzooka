import mermaid from "mermaid";

let diagramNumber = 0;
export async function diagram(source: string): Promise<string> {
  const dark = matchMedia("(prefers-color-scheme: dark)").matches;
  mermaid.initialize({
    startOnLoad: false,
    securityLevel: "strict",
    theme: dark ? "dark" : "neutral",
    htmlLabels: false,
    maxTextSize: 6000,
    maxEdges: 100,
    suppressErrorRendering: true,
  });
  const { svg } = await mermaid.render(
    `thread-diagram-${++diagramNumber}`,
    source,
  );
  return svg;
}
