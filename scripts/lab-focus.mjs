import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { imageSize, renderFocus } from "./lab-images.mjs";

// Named regions come from the captured view, including fixtures added after
// this tool. An explicit rectangle uses raw screenshot pixels, top left first.
function frames(row) {
  if (row.state) return row.state.frames;
  const m = row.measurements;
  const box = (name) => ({
    x: m[name + "Left"],
    y: m[name + "Top"],
    width: m[name + "Right"] - m[name + "Left"],
    height: m[name + "Bottom"] - m[name + "Top"],
  });
  return {
    window: { x: 0, y: 0, width: m.viewportWidth, height: m.viewportHeight },
    card: box("card"),
    send: box("send"),
  };
}

export function focusTargets(records) {
  return [...new Set(records.flatMap((r) => Object.keys(frames(r))))].sort();
}

function project(row, target, width, height) {
  const bounds = frames(row);
  if (!Object.hasOwn(bounds, target)) return;
  const frame = bounds[target];
  let sx = width / bounds.window.width,
    sy = height / bounds.window.height;
  let x = 0,
    y = 0;
  if (row.state) {
    // Visual aid for the dedicated simulator's default centered camera.
    // The window sits below the optical center. This observed projection is
    // never used for layout findings, gesture injection or pixel comparisons.
    if (Math.abs(width / height - 16 / 9) > 0.01)
      throw Error("Unexpected camera aspect ratio. Focus with x,y,width,height in screenshot pixels.");
    const scale = width / 3840;
    sx = sy = 1.3692 * scale;
    x = width / 2 - (bounds.window.width * sx) / 2;
    y = 1180.5 * scale - (bounds.window.height * sy) / 2;
  }
  return [x + frame.x * sx, y + frame.y * sy, frame.width * sx, frame.height * sy];
}

function panel(row, options, root) {
  if (!row || !fs.existsSync(row.image)) return;
  const source = fs.realpathSync(row.image);
  if (!source.startsWith(root + path.sep) || !source.endsWith(".png"))
    throw Error("Expected a saved lab image.");
  const [width, height] = imageSize(source);
  const raw = options.target.includes(",");
  const box = raw ? options.target.split(",").map(Number) : project(row, options.target, width, height);
  if (!box) return;
  const [x, y, w, h] = box;
  if (x >= width || y >= height || x + w <= 0 || y + h <= 0)
    throw Error("The requested region is outside the capture.");
  const pad = raw ? 0 : 24;
  const rect = [x - pad, y - pad, w + pad * 2, h + pad * 2];
  return { source, rect, ...(options.overlay && { overlay: box }) };
}

export function focusCapture(cache, dir, result, options) {
  const start = performance.now();
  const root = fs.realpathSync(dir);
  const output = fs.realpathSync(path.dirname(result.report));
  if (path.dirname(output) !== root) throw Error("Expected a saved run in this experiment.");
  const { target, zoom, corners } = options;
  const pending = [];
  const previews = [];
  const baseline = new Map(result.baseline?.records.map((row) => [row.name, row]));
  for (const row of result.records) {
    const current = panel(row, options, root);
    if (!current)
      throw Error(
        "Cannot focus " +
          target +
          " in " +
          row.name +
          ". Available elements include " +
          focusTargets([row]).join(", ") +
          ". You can also use x,y,width,height in screenshot pixels.",
      );
    const old = panel(baseline.get(row.name), options, root);
    const panels = old ? [old, current] : [current];
    const job = { panels, zoom, corners };
    const key = createHash("sha256").update(JSON.stringify(job)).digest("hex").slice(0, 20);
    const image = path.join(output, "focus-" + key + ".png");
    if (!fs.existsSync(image)) pending.push({ ...job, image });
    const side = old ? "reference → current" : "current";
    previews.push({
      image,
      label: [row.name, target, side, corners ? "four corners" : "crop", zoom + "×"].join(" · "),
    });
  }
  renderFocus(cache, pending);
  const ms = Math.round(performance.now() - start);
  const projected = result.records[0]?.state && !target.includes(",");
  const note = projected ? " · estimated simulator projection" : "";
  return {
    ...result,
    previews,
    focus: { ...options, ms, rendered: pending.length },
    summary: result.summary + "\nFocus " + ms + " ms" + (!pending.length ? " · cached" : "") + note,
  };
}
