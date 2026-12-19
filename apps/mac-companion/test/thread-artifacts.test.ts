import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import {
  mkdtemp,
  mkdir,
  readFile,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import ExcelJS from "exceljs";
import {
  threadArtifact,
  workspaceThreadImage,
} from "../src/thread-artifacts.js";
import { threadContext } from "../src/thread-context.js";

test("thread files stay in the owning chat and spreadsheet drafts recalculate", async () => {
  const home = await mkdtemp(path.join(tmpdir(), "slz-artifact-test-"));
  const savedHome = process.env.HOME;
  const savedOfficeCommand = process.env.SLOPZOOKA_SOFFICE;
  process.env.HOME = home;
  try {
    const chats = path.join(home, "Documents", "Codex");
    const cwd = path.join(chats, "project");
    const out = path.join(cwd, "outputs");
    const thread = {
      id: "00000000-0000-4000-8000-000000000001",
      provider: "codex" as const,
      title: "Fixture",
      updatedAt: 1,
      canResumeTerminal: false,
      cwd,
    };
    await mkdir(out, { recursive: true });
    await writeFile(
      path.join(cwd, "private.md"),
      "within cwd, outside the output scope",
    );
    await symlink(path.join(cwd, "private.md"), path.join(out, "alias.md"));
    await writeFile(path.join(out, "preview.md"), "# Approved output");
    assert.equal(
      (await threadArtifact(thread, "outputs/preview.md", {})).text,
      "# Approved output",
    );
    await assert.rejects(threadArtifact(thread, "outputs/../private.md", {}));
    await assert.rejects(threadArtifact(thread, "outputs/alias.md", {}));
    await assert.rejects(
      threadArtifact({ ...thread, cwd: home }, "outputs/preview.md", {}),
    );
    const widget = path.join(out, "preview.html");
    await writeFile(widget, "<button>Gallery</button>");
    const previewHTML = (
      await threadArtifact(thread, "outputs/preview.html", {})
    ).text;
    assert.match(previewHTML ?? "", /Content-Security-Policy/);
    assert.match(previewHTML ?? "", /<button>Gallery<\/button>/);
    const workbook = new ExcelJS.Workbook();
    const sheet = workbook.addWorksheet("Draft");
    sheet.addRows([
      [12, 8, { formula: "A1*B1", result: 96 }],
      [2, 3, { formula: "A2*B2", result: 6 }],
      [null, null, { formula: "SUM(C1:C2)", result: 102 }],
    ]);
    const file = path.join(out, "draft.xlsx");
    await workbook.xlsx.writeFile(file);
    const original = await readFile(file);
    const preview = await threadArtifact(thread, "outputs/draft.xlsx", {
      "0:A1": 16,
    });
    assert.equal(preview.sheets?.[0]?.rows[2]?.[2]?.text, "134");
    assert.deepEqual(await readFile(file), original);
    process.env.SLOPZOOKA_SOFFICE = path.join(home, "missing-soffice");
    await writeFile(path.join(out, "preview.pptx"), original);
    await assert.rejects(
      threadArtifact(thread, "outputs/preview.pptx", {}),
      /Word and slide previews require LibreOffice/,
    );
    const otherChat = path.join(
      home,
      ".codex",
      "visualizations",
      "2026",
      "11",
      "30",
      "not-the-thread",
    );
    await mkdir(otherChat, { recursive: true });
    await writeFile(path.join(otherChat, "preview.html"), "<p>Other chat</p>");
    await assert.rejects(
      threadArtifact(thread, "visualizations/2026/11/30/preview.html", {}),
    );
  } finally {
    if (savedHome === undefined) delete process.env.HOME;
    else process.env.HOME = savedHome;
    if (savedOfficeCommand === undefined) delete process.env.SLOPZOOKA_SOFFICE;
    else process.env.SLOPZOOKA_SOFFICE = savedOfficeCommand;
    await rm(home, { recursive: true, force: true });
  }
});

test("thread context reports tracked changes against the active branch", async () => {
  const cwd = await mkdtemp(path.join(tmpdir(), "slz-thread-context-"));
  const git = (...args: string[]) =>
    promisify(execFile)("git", ["-C", cwd, ...args]);
  try {
    assert.deepEqual(await threadContext(cwd), {});
    await git("init", "--quiet", "--initial-branch=fixture");
    const file = path.join(cwd, "notes.md");
    await writeFile(file, "old\n");
    await git("add", "notes.md");
    await git(
      "-c",
      "user.name=Fixture",
      "-c",
      "user.email=fixture@example.test",
      "-c",
      "commit.gpgsign=false",
      "-c",
      "core.hooksPath=/dev/null",
      "commit",
      "--quiet",
      "-m",
      "fixture",
    );
    await writeFile(file, "new\nline\n");
    await writeFile(
      path.join(cwd, "untracked.txt"),
      "ignored by tracked stats",
    );
    assert.deepEqual(await threadContext(cwd), {
      repository: {
        name: path.basename(cwd),
        branch: "fixture",
        changes: { added: 2, removed: 1, files: 1 },
      },
    });
    const linked = path.join(cwd, "linked");
    await git("worktree", "add", "--quiet", "-b", "linked", linked);
    assert.equal(
      (await threadContext(linked)).repository?.name,
      path.basename(cwd),
    );
    assert.equal((await threadContext(linked)).repository?.branch, "linked");
  } finally {
    await rm(cwd, { recursive: true, force: true });
  }
});

test("workspace image permissions require a real assistant image in the current workspace", async () => {
  const cwd = await mkdtemp(path.join(tmpdir(), "slz-workspace-images-"));
  const thread = {
    id: "00000000-0000-4000-8000-000000000001",
    provider: "codex" as const,
    title: "Fixture",
    updatedAt: 1,
    canResumeTerminal: true,
    cwd,
  };
  const png =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII=";
  const read = (
    relative: string,
    text: string,
    kind: "answer" | "commentary" | "prompt" | "activity" = "answer",
  ) =>
    workspaceThreadImage(thread, "workspace-image/" + relative, [
      { id: "item", kind, text },
    ]);
  const name = ".build/launcher-review/compare threads.png";
  const target = path.join(cwd, name);
  const image = "![Launcher](<" + target + ">)";
  try {
    await mkdir(path.dirname(target), { recursive: true });
    await mkdir(path.join(cwd, "outputs"));
    await writeFile(target, Buffer.from(png, "base64"));
    await writeFile(
      path.join(cwd, "outputs/review.png"),
      Buffer.from(png, "base64"),
    );
    assert.deepEqual(await read(name, image), {
      name: "compare threads.png",
      type: "image/png",
      base64: png,
    });
    assert.equal(
      (
        await read(
          "outputs/review.png",
          "![Test](./outputs/review.png)",
          "commentary",
        )
      ).base64,
      png,
    );
    for (const kind of ["prompt", "activity"] as const)
      await assert.rejects(read(name, image, kind));
    for (const text of [
      "",
      target,
      image.slice(1),
      "`" + image + "`",
      "```\n" + image + "\n```",
      "![Other](outputs/review.png)",
    ]) {
      await assert.rejects(read(name, text));
    }
    await symlink(target, path.join(cwd, "outputs/alias.png"));
    await symlink(path.dirname(target), path.join(cwd, "outputs/directory"));
    await writeFile(path.join(cwd, "outputs/spoof.png"), "not an image");
    await writeFile(path.join(cwd, "outside.png"), Buffer.from(png, "base64"));
    for (const file of [
      "outputs/alias.png",
      "outputs/directory/compare threads.png",
      "outputs/spoof.png",
      "outputs/../outside.png",
      "outside.png",
    ]) {
      await assert.rejects(read(file, "![Image](<" + file + ">)"));
    }
    await assert.rejects(
      read("outputs/review.png", "![Image](/different/outputs/review.png)"),
    );
    await assert.rejects(threadArtifact(thread, "workspace-image/" + name, {}));
  } finally {
    await rm(cwd, { recursive: true, force: true });
  }
});
