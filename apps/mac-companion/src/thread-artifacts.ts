import { execFile } from "node:child_process";
import { constants, type Stats } from "node:fs";
import {
  access,
  mkdtemp,
  open,
  readFile,
  realpath,
  rm,
  stat,
  writeFile,
} from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";
import MarkdownIt from "markdown-it";
import { ServiceError } from "./errors.js";
import { imageExtension } from "./thread-images.js";
import {
  isWorkspaceImagePath,
  workspaceImagePrefix,
  workspaceImageReference,
} from "./thread-image-reference.js";
import {
  isWorkspaceVisualizationPath,
  workspaceVisualizationPrefix,
} from "./thread-visualization.js";
import {
  validThreadImageId,
  type ThreadArtifact,
  type ThreadItem,
  type ThreadSummary,
} from "../../../packages/protocol/src/threads.js";

const execute = promisify(execFile);
const maxBytes = 10 * 1024 * 1024;
const maxTextBytes = 512 * 1024;
const types: Record<string, string> = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".mp4": "video/mp4",
  ".webm": "video/webm",
  ".mp3": "audio/mpeg",
  ".wav": "audio/wav",
  ".m4a": "audio/mp4",
  ".pdf": "application/pdf",
  ".md": "text/markdown",
  ".tex": "text/x-tex",
  ".html": "text/html",
  ".xlsx": "spreadsheet",
  ".docx": "office",
  ".pptx": "office",
};
const inside = (parent: string, child: string) =>
  child.startsWith(parent + path.sep);
const unavailable = () =>
  new ServiceError("This preview is unavailable on the Mac.", 404);

async function resolveArtifact(
  thread: ThreadSummary,
  reference: unknown,
  workspaceKind?: "visualization" | "image",
): Promise<{ file: string; info: Stats }> {
  if (
    thread.provider !== "codex" ||
    typeof reference !== "string" ||
    reference.length > 400
  )
    throw unavailable();
  const parts = reference.split("/");
  if (
    !parts.every(
      (part) =>
        part !== "." && part !== ".." && /^[\p{L}\p{N}_. -]+$/u.test(part),
    )
  )
    throw unavailable();
  const home = homedir();
  let base: string;
  let requested: string;
  if (parts[0] === "outputs" && parts.length >= 2 && parts.length <= 5) {
    base = path.join(home, "Documents", "Codex");
    if (!inside(base, thread.cwd)) throw unavailable();
    requested = path.join(thread.cwd, ...parts);
  } else if (
    path.isAbsolute(thread.cwd) &&
    ((workspaceKind === "visualization" &&
      reference.startsWith(workspaceVisualizationPrefix) &&
      isWorkspaceVisualizationPath(
        reference.slice(workspaceVisualizationPrefix.length),
      )) ||
      (workspaceKind === "image" &&
        reference.startsWith(workspaceImagePrefix) &&
        isWorkspaceImagePath(reference.slice(workspaceImagePrefix.length))))
  ) {
    base = path.resolve(thread.cwd);
    requested = path.join(base, ...parts.slice(1));
  } else if (
    parts[0] === "visualizations" &&
    parts.length === 5 &&
    /^\d{4}\/\d{2}\/\d{2}$/.test(parts.slice(1, 4).join("/")) &&
    path.extname(parts[4]!) === ".html"
  ) {
    base = path.join(home, ".codex", "visualizations");
    requested = path.join(base, ...parts.slice(1, 4), thread.id, parts[4]!);
  } else throw unavailable();

  // Reject an alias at any path component. A transcript cannot point a generated
  // filename at credentials, a different chat, a device, or an arbitrary repo.
  const [resolved, resolvedBase] = await Promise.all([
    realpath(requested),
    realpath(base),
  ]).catch(() => {
    throw unavailable();
  });
  if (
    resolved !== path.join(resolvedBase, path.relative(base, requested)) ||
    !inside(resolvedBase, resolved)
  )
    throw unavailable();
  const info = await stat(resolved);
  if (
    !info.isFile() ||
    info.size > maxBytes ||
    !Object.hasOwn(types, path.extname(resolved).toLowerCase())
  )
    throw unavailable();
  return { file: resolved, info };
}

function sameRevision(actual: Stats, expected: Stats): boolean {
  return (
    actual.isFile() &&
    actual.dev === expected.dev &&
    actual.ino === expected.ino &&
    actual.size === expected.size &&
    actual.mtimeMs === expected.mtimeMs
  );
}

async function readStableFile(file: string, expected: Stats): Promise<Buffer> {
  const handle = await open(
    file,
    constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK,
  ).catch(() => {
    throw unavailable();
  });
  try {
    if (!sameRevision(await handle.stat(), expected)) throw unavailable();
    const bytes = Buffer.alloc(expected.size);
    for (let offset = 0; offset < bytes.length; ) {
      const { bytesRead } = await handle.read(
        bytes,
        offset,
        bytes.length - offset,
        offset,
      );
      if (!bytesRead) throw unavailable();
      offset += bytesRead;
    }
    if (!sameRevision(await handle.stat(), expected)) throw unavailable();
    return bytes;
  } finally {
    await handle.close();
  }
}

const imageMarkdown = new MarkdownIt({ html: false });

export async function workspaceThreadImage(
  thread: ThreadSummary,
  reference: string,
  items: ThreadItem[],
): Promise<ThreadArtifact> {
  // Only a Markdown image token in assistant output grants access. Links, code
  // samples, tool output and user messages must never grant file permissions.
  const mentioned = items.some(
    (item) =>
      (item.kind === "answer" || item.kind === "commentary") &&
      item.text.includes("![") &&
      imageMarkdown
        .parse(item.text, {})
        .some((block) =>
          block.children?.some(
            (token) =>
              token.type === "image" &&
              workspaceImageReference(
                thread,
                String(token.attrGet("src") ?? ""),
              ) === reference,
          ),
        ),
  );
  if (!mentioned) throw unavailable();
  const { file, info } = await resolveArtifact(thread, reference, "image");
  const bytes = await readStableFile(file, info);
  const type = types[path.extname(file).toLowerCase()]!;
  const extension = imageExtension(bytes);
  if (!extension || types["." + extension] !== type) throw unavailable();
  return { name: path.basename(file), type, base64: bytes.toString("base64") };
}

const pendingThumbnails = new Map<string, Promise<ThreadArtifact>>();
let thumbnailTail = Promise.resolve();

export async function viewedThreadImage(
  thread: ThreadSummary,
  source: string,
  thumbnail: boolean,
  uploadedImageRoot?: string,
): Promise<ThreadArtifact> {
  // The route supplies a path from an observed imageView item, never a path
  // from client input. Limit it to the workspace or the Mac's temp directory.
  const file = path.resolve(source);
  const type = types[path.extname(file).toLowerCase()];
  if (!type?.startsWith("image/")) throw unavailable();
  const resolved = await realpath(file).catch(() => {
    throw unavailable();
  });
  const allowed = await Promise.all(
    [
      thread.cwd,
      tmpdir(),
      "/tmp",
      ...(uploadedImageRoot ? [uploadedImageRoot] : []),
    ].map(async (root) => {
      const canonical = await realpath(root).catch(() => undefined);
      if (!canonical) return false;
      const spelledRoot = inside(root, file) ? root : canonical;
      return (
        inside(spelledRoot, file) &&
        resolved === path.join(canonical, path.relative(spelledRoot, file))
      );
    }),
  );
  if (!allowed.some(Boolean)) throw unavailable();
  const info = await stat(resolved);
  if (!info.isFile() || info.size > maxBytes) throw unavailable();
  const filename = path.basename(resolved);
  const name =
    uploadedImageRoot &&
    inside(uploadedImageRoot, file) &&
    validThreadImageId(filename)
      ? filename.slice(66)
      : filename;
  if (!thumbnail) {
    const bytes = await readStableFile(resolved, info);
    return { name, type, base64: bytes.toString("base64") };
  }
  const key = JSON.stringify([resolved, info.ino, info.mtimeMs, info.size]);
  const pending = pendingThumbnails.get(key);
  if (pending) return pending;
  if (pendingThumbnails.size >= 10)
    throw new ServiceError("The Mac is preparing other thumbnails.", 503);

  // Reconnecting viewers can request the same strip at once. Coalesce matching
  // source revisions and keep native image decoding out of unbounded fan-out.
  const thumbnailWork = thumbnailTail.then(() =>
    resizeViewedImage(resolved, name, info),
  );
  pendingThumbnails.set(key, thumbnailWork);
  thumbnailTail = thumbnailWork.then(
    () => undefined,
    () => undefined,
  );
  try {
    return await thumbnailWork;
  } finally {
    pendingThumbnails.delete(key);
  }
}

async function resizeViewedImage(
  resolved: string,
  name: string,
  revision: Stats,
): Promise<ThreadArtifact> {
  const folder = await mkdtemp(path.join(tmpdir(), "slz-viewed-image-"));
  try {
    const input = path.join(folder, `source${path.extname(name)}`);
    await writeFile(input, await readStableFile(resolved, revision));
    const output = path.join(folder, "thumbnail.png");
    await execute(
      "/usr/bin/sips",
      ["-Z", "320", "-s", "format", "png", input, "--out", output],
      { timeout: 4000, maxBuffer: 16_000 },
    );
    const bytes = await readFile(output);
    if (bytes.length > 512_000) throw unavailable();
    return { name, type: "image/png", base64: bytes.toString("base64") };
  } catch {
    throw unavailable();
  } finally {
    await rm(folder, { recursive: true, force: true }).catch(() => {});
  }
}

function checkOfficeArchive(data: Buffer): void {
  // Office viewers read ZIP containers. Bound expansion using the central
  // directory before sending the file to a parser.
  const invalid = () =>
    new ServiceError("This Office file exceeds the preview limits.", 413);
  const eocd = data.lastIndexOf(Buffer.from([0x50, 0x4b, 0x05, 0x06]));
  if (eocd < 0 || eocd + 22 > data.length) throw invalid();
  const count = data.readUInt16LE(eocd + 10);
  if (
    count > 2000 ||
    data.readUInt16LE(eocd + 4) !== 0 ||
    data.readUInt16LE(eocd + 6) !== 0
  )
    throw invalid();
  let offset = data.readUInt32LE(eocd + 16);
  let total = 0;
  for (let i = 0; i < count; i++) {
    if (offset + 46 > eocd || data.readUInt32LE(offset) !== 0x02014b50)
      throw invalid();
    total += data.readUInt32LE(offset + 24);
    if (total > 40 * 1024 * 1024) throw invalid();
    offset +=
      46 +
      data.readUInt16LE(offset + 28) +
      data.readUInt16LE(offset + 30) +
      data.readUInt16LE(offset + 32);
  }
  if (offset > eocd) throw invalid();
}

async function officeCommand(): Promise<string> {
  const configured = process.env.SLOPZOOKA_SOFFICE;
  const candidates = configured
    ? path.isAbsolute(configured)
      ? [configured]
      : []
    : [
        "/Applications/LibreOffice.app/Contents/MacOS/soffice",
        "/opt/homebrew/bin/soffice",
        "/usr/local/bin/soffice",
      ];
  const commandName = configured ?? "soffice";
  if (!commandName.includes("/")) {
    candidates.push(
      ...(process.env.PATH ?? "")
        .split(path.delimiter)
        .filter((directory) => path.isAbsolute(directory))
        .map((directory) => path.join(directory, commandName)),
    );
  }
  for (const candidate of candidates) {
    try {
      await access(candidate, constants.X_OK);
      return candidate;
    } catch {
      /* Check the next installation. */
    }
  }
  throw new ServiceError(
    "Word and slide previews require LibreOffice on the Mac. Install it or set SLOPZOOKA_SOFFICE to its executable.",
    503,
  );
}

let converting = 0;
async function officePDF(file: string, bytes: Buffer): Promise<Buffer> {
  if (converting >= 2)
    throw new ServiceError(
      "The Mac is preparing other previews. Try again shortly.",
      503,
    );
  converting++;
  let dir: string | undefined;
  try {
    const command = await officeCommand();
    dir = await mkdtemp(path.join(tmpdir(), "slz-thread-preview-"));
    const input = path.join(dir, path.basename(file));
    await writeFile(input, bytes);
    await execute(
      command,
      [
        `-env:UserInstallation=${pathToFileURL(path.join(dir, "profile")).href}`,
        "--headless",
        "--norestore",
        "--convert-to",
        "pdf",
        "--outdir",
        dir,
        input,
      ],
      { timeout: 25_000, maxBuffer: 64_000 },
    );
    const output = path.join(
      dir,
      path.basename(file, path.extname(file)) + ".pdf",
    );
    if ((await stat(output)).size > maxBytes) throw unavailable();
    return await readFile(output);
  } catch (error) {
    if (error instanceof ServiceError) throw error;
    throw new ServiceError(
      "LibreOffice couldn't convert this file on the Mac.",
      422,
    );
  } finally {
    converting--;
    if (dir) await rm(dir, { recursive: true, force: true }).catch(() => {});
  }
}

let rasterizing = 0;
async function pdfPages(
  bytes: Buffer,
): Promise<{ pages: string[]; pageCount: number }> {
  if (rasterizing >= 2)
    throw new ServiceError(
      "The Mac is preparing other previews. Try again shortly.",
      503,
    );
  rasterizing++;
  let dir: string | undefined;
  try {
    dir = await mkdtemp(path.join(tmpdir(), "slz-thread-pages-"));
    const input = path.join(dir, "preview.pdf");
    await writeFile(input, bytes);
    const command = path.join(
      import.meta.dirname,
      "..",
      "native",
      "pdf-raster",
    );
    const { stdout } = await execute(command, [input, dir], {
      timeout: 22_000,
      maxBuffer: 4000,
    });
    const pageCount = Number(stdout.trim());
    const pages: string[] = [];
    let remaining = maxBytes;
    for (let i = 1; i <= Math.min(pageCount, 24); i++) {
      const file = path.join(dir, `${i}.jpg`);
      const size = (await stat(file)).size;
      if (size > remaining) break;
      pages.push((await readFile(file)).toString("base64"));
      remaining -= size;
    }
    if (!pages.length || !Number.isSafeInteger(pageCount)) throw unavailable();
    return { pages, pageCount };
  } catch {
    throw new ServiceError("The Mac couldn't render this PDF.", 422);
  } finally {
    rasterizing--;
    if (dir) await rm(dir, { recursive: true, force: true }).catch(() => {});
  }
}

async function spreadsheet(bytes: Buffer, edits: unknown) {
  const { default: ExcelJS } = await import("exceljs");
  const workbook = new ExcelJS.Workbook();
  const { default: JSZip } = await import("jszip");
  const archive = await JSZip.loadAsync(bytes);
  // Some workbook exporters qualify every SpreadsheetML element. ExcelJS
  // expects unprefixed element names. Normalize a private parser input only.
  for (const [filename, entry] of Object.entries(archive.files)) {
    if (!filename.startsWith("xl/") || !filename.endsWith(".xml") || entry.dir)
      continue;
    const xml = await entry.async("string");
    const prefix =
      /xmlns:([A-Za-z][A-Za-z0-9_-]*)="http:\/\/schemas\.openxmlformats\.org\/spreadsheetml\/2006\/main"/.exec(
        xml,
      )?.[1];
    if (!prefix) continue;
    archive.file(
      filename,
      xml.replace(new RegExp(`(</?)${prefix}:`, "g"), "$1"),
    );
  }
  await workbook.xlsx.load(
    await archive.generateAsync({ type: "arraybuffer" }),
  );
  const sheets = workbook.worksheets.slice(0, 8);
  const changes =
    typeof edits === "object" && edits !== null && !Array.isArray(edits)
      ? Object.entries(edits)
      : [];
  if (changes.length > 100)
    throw new ServiceError("Too many spreadsheet changes.", 400);
  for (const [key, value] of changes) {
    const match = /^([0-7]):([A-P][1-9]\d?)$/.exec(key);
    const sheet = match && sheets[Number(match[1])];
    if (
      !sheet ||
      (typeof value !== "string" && typeof value !== "number") ||
      (typeof value === "string" && value.length > 2000)
    )
      continue;
    const cell = sheet.getCell(match[2]!);
    if (!cell.formula && cell.type !== ExcelJS.ValueType.Merge)
      cell.value = value;
  }
  function rows(sheet: (typeof sheets)[number]) {
    const evaluating = new Set<string>();
    const cache = new Map<string, unknown>();
    const valueAt = (row: number, col: number): unknown => {
      if (row < 1 || row > 80 || col < 1 || col > 16) return 0;
      const cell = sheet.getCell(row, col);
      if (!cell.formula) {
        return typeof cell.value === "number" || typeof cell.value === "boolean"
          ? cell.value
          : cell.text || 0;
      }
      if (cache.has(cell.address)) return cache.get(cell.address);
      if (evaluating.has(cell.address) || evaluating.size >= 24) return 0;
      evaluating.add(cell.address);
      let result: unknown = cell.result;
      // Keep the draft engine small and bounded; uncommon formulas retain
      // their stored result. This covers the gallery's arithmetic and SUM.
      const binary = /^([A-P][1-9]\d?)([+*/-])([A-P][1-9]\d?)$/i.exec(
        cell.formula,
      );
      const sum = /^SUM\(([A-P][1-9]\d?):([A-P][1-9]\d?)\)$/i.exec(
        cell.formula,
      );
      const readCell = (address: string) => {
        const entry = sheet.getCell(address.toUpperCase());
        return Number(valueAt(Number(entry.row), Number(entry.col))) || 0;
      };
      if (binary) {
        const left = readCell(binary[1]!);
        const right = readCell(binary[3]!);
        switch (binary[2]!) {
          case "+":
            result = left + right;
            break;
          case "-":
            result = left - right;
            break;
          case "*":
            result = left * right;
            break;
          case "/":
            result = right === 0 ? "#DIV/0!" : left / right;
            break;
        }
      } else if (sum) {
        const first = sheet.getCell(sum[1]!.toUpperCase());
        const last = sheet.getCell(sum[2]!.toUpperCase());
        let total = 0;
        for (
          let r = Number(first.row);
          r <= Math.min(Number(last.row), 80);
          r++
        )
          for (
            let c = Number(first.col);
            c <= Math.min(Number(last.col), 16);
            c++
          )
            total += Number(valueAt(r, c)) || 0;
        result = total;
      }
      evaluating.delete(cell.address);
      cache.set(cell.address, result);
      return result;
    };
    return Array.from({ length: Math.min(sheet.rowCount, 80) }, (_, y) =>
      Array.from({ length: Math.min(sheet.columnCount, 16) }, (_, x) => {
        const cell = sheet.getCell(y + 1, x + 1);
        const value = cell.formula ? valueAt(y + 1, x + 1) : cell.text;
        return {
          address: cell.address,
          text: String(value ?? "").slice(0, 2000),
          editable: !cell.formula && cell.type !== ExcelJS.ValueType.Merge,
        };
      }),
    );
  }
  return sheets.map((sheet) => ({ name: sheet.name, rows: rows(sheet) }));
}

export const threadPreviewCSP =
  "sandbox allow-scripts; default-src 'none'; base-uri 'none'; style-src 'unsafe-inline'; img-src data: blob:; script-src 'unsafe-inline' https://persistent.oaistatic.com/plugins/visualize/widgets/1.0.59/ https://persistent.oaistatic.com/plugins/visualize/charts/; form-action 'none'";

function previewDocument(text: string): string {
  return (
    `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <meta name="referrer" content="no-referrer">
    <meta http-equiv="Content-Security-Policy" content="${threadPreviewCSP.replace("sandbox allow-scripts; ", "")}">
    <style>
      :root { color-scheme: light dark; font: 15px system-ui; --font-size-base: 15px; --viz-series-1: light-dark(#315ab7,#79aeec); --viz-series-2: light-dark(#a45c27,#e3985d); --viz-series-3: light-dark(#29775c,#68be9a); --viz-series-4: light-dark(#9e4976,#d687b6); }
      body { margin: .9rem; color: light-dark(#252321,#f6f3ef); background: light-dark(#faf9f8,#1e1d1c); }
      h2 { margin: 0 0 .3rem; font-size: 1.18rem; }
      .form-range { width: 100%; margin: .5rem 0; accent-color: var(--viz-series-1); }
      .viz-row { display: flex; gap: .8rem; align-items: baseline; }
      .progress { background: light-dark(#e8e6e3,#393633); border-radius: 8px; height: .5rem; overflow: hidden; }
      .progress-bar { height: 100%; background: var(--viz-series-1); border-radius: inherit; }
    </style>
` + text
  );
}

export async function threadArtifact(
  thread: ThreadSummary,
  reference: unknown,
  edits: unknown,
  allowWorkspacePreview = false,
): Promise<ThreadArtifact> {
  const { file, info } = await resolveArtifact(
    thread,
    reference,
    allowWorkspacePreview ? "visualization" : undefined,
  );
  const type = types[path.extname(file).toLowerCase()]!;
  if (allowWorkspacePreview && info.size > maxTextBytes) throw unavailable();
  const bytes = allowWorkspacePreview
    ? await readStableFile(file, info)
    : await readFile(file);
  if (bytes.length > maxBytes) throw unavailable();
  const name = path.basename(file);
  if (type === "office" || type === "spreadsheet") checkOfficeArchive(bytes);
  if (type === "spreadsheet")
    return { name, type, sheets: await spreadsheet(bytes, edits) };
  if (type === "office" || type === "application/pdf") {
    const pdf = type === "office" ? await officePDF(file, bytes) : bytes;
    return { name, type: "document-pages", ...(await pdfPages(pdf)) };
  }
  if (type.startsWith("text/")) {
    if (bytes.length > maxTextBytes) throw unavailable();
    const text = bytes.toString("utf8");
    const compiled =
      type === "text/x-tex" && typeof reference === "string"
        ? await resolveArtifact(
            thread,
            reference.replace(/\.tex$/i, ".pdf"),
          ).catch(() => undefined)
        : undefined;
    const pages = compiled
      ? await pdfPages(await readFile(compiled.file)).catch(() => undefined)
      : undefined;
    return {
      ...pages,
      name,
      type,
      text: type === "text/html" ? previewDocument(text) : text,
    };
  }
  return { name, type, base64: bytes.toString("base64") };
}
