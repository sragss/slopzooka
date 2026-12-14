import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";
import test from "node:test";
import { parseCommand, scenarios, usage } from "./lab-commands.mjs";

// Exercise the actual MCP stdio transport with an isolated CLI. It records
// arguments instead of running a lab or touching the developer's experiments.
async function fixture(t) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "slz-lab-mcp-")));
  const lab = path.join(root, ".build/lab");
  const scripts = path.join(root, "scripts");
  const companion = "apps/mac-companion/node_modules";
  fs.mkdirSync(lab, { recursive: true });
  fs.mkdirSync(path.dirname(path.join(root, companion)), { recursive: true });
  fs.symlinkSync(path.resolve(import.meta.dirname, "..", companion), path.join(root, companion));
  fs.mkdirSync(scripts);
  fs.symlinkSync(path.join(import.meta.dirname, "lab-commands.mjs"), path.join(scripts, "lab-commands.mjs"));
  const mcp = path.join(scripts, "lab-mcp.mjs");
  fs.copyFileSync(path.join(import.meta.dirname, "lab-mcp.mjs"), mcp);
  fs.writeFileSync(
    path.join(scripts, "lab.mjs"),
    `
    import fs from "node:fs";
    fs.appendFileSync("calls", JSON.stringify(process.argv.slice(2)) + "\\n");
    const { out, error } = JSON.parse(fs.readFileSync("response", "utf8"));
    if (error) { console.error(JSON.stringify({ error })); process.exitCode = 1; }
    else console.log(out);
  `,
  );
  const server = spawn(process.execPath, [mcp], { cwd: scripts, stdio: ["pipe", "pipe", "inherit"] });
  t.after(() => {
    server.stdin.end();
    fs.rmSync(root, { recursive: true, force: true });
  });
  const lines = createInterface({ input: server.stdout })[Symbol.asyncIterator]();
  let id = 0;
  async function request(method, params) {
    server.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: ++id, method, params }) + "\n");
    const reply = JSON.parse((await lines.next()).value);
    assert.equal(reply.id, id);
    assert.equal(reply.jsonrpc, "2.0");
    assert.equal(reply.error, undefined);
    return reply.result;
  }
  const init = await request("initialize", {
    protocolVersion: "2025-06-18",
    capabilities: {},
    clientInfo: { name: "lab-test", version: "1" },
  });
  assert.equal(init.protocolVersion, "2025-06-18");
  assert.equal(init.serverInfo.name, "slopzooka-lab");
  server.stdin.write(JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) + "\n");
  return {
    root,
    lab,
    list: () => request("tools/list", {}),
    call: (name, args = {}) => request("tools/call", { name, arguments: args }),
    respond: (reply) => fs.writeFileSync(path.join(root, "response"), JSON.stringify(reply)),
    calls: () => fs.readFileSync(path.join(root, "calls"), "utf8").trim().split("\n").map(JSON.parse),
  };
}

test(
  "lab MCP advertises local tools and passes only validated CLI arguments",
  { timeout: 15_000 },
  async (t) => {
    const { list, call, respond, calls, root } = await fixture(t);
    const { tools } = await list();
    assert.deepEqual(tools.map((item) => item.name).sort(), [
      "lab_cancel",
      "lab_finish",
      "lab_inspect",
      "lab_list",
      "lab_probe",
      "lab_review",
      "lab_start",
      "lab_stop",
    ]);
    assert.ok(tools.every((item) => item.inputSchema.additionalProperties === false));
    const start = tools.find((item) => item.name === "lab_start");
    assert.deepEqual(start.inputSchema.properties.scenario.enum, scenarios);
    for (const item of tools) assert.ok(usage.includes(item.description.split(".")[0]));
    const terminal = { experiment: "voice-1", scenario: "terminal.voice-long" };
    const launcher = { experiment: "list", scenario: "launcher.threads" };
    const thread = { experiment: "small", scenario: "threads.pending-question" };
    for (const bad of [
      { experiment: "../outside" },
      { experiment: "A" },
      { experiment: "a".repeat(49) },
      { scenario: "--against" },
      { path: "/tmp" },
      { revision: "HEAD" },
      { size: "tiny" },
      { sizes: ["compact", "compact"] },
      { widths: [480] },
      { progress: 0.5 },
      { focus: "../outside.png" },
      { scenario: "launcher", width: 850, sweep: true },
      { ...thread, text: "draft" },
      { ...launcher, widths: [480] },
      { ...launcher, appearance: "light" },
      { ...launcher, sweep: true, min: 320 },
      { ...launcher, scenario: "launcher.unknown" },
      { ...thread, widths: [420, 420] },
      { ...thread, widths: [319] },
      { ...thread, width: 480, widths: [480] },
      { ...thread, width: 480, sweep: true },
      { ...thread, step: 20 },
      { ...thread, sweep: true, step: 0 },
      { ...thread, sweep: true, min: 320, max: 2400, step: 1 },
    ])
      assert.equal((await call("lab_start", { ...terminal, ...bad })).isError, true);
    assert.equal((await call("lab_review", { experiment: "a", previous: "true" })).isError, true);
    assert.equal((await call("lab_review", { experiment: "a", size: "all" })).isError, true);
    assert.equal((await call("lab_inspect", { experiment: "a", run: "../report" })).isError, true);
    assert.equal((await call("lab_stop", { device: "booted" })).isError, true);
    assert.equal((await call("lab_finish", { experiment: "--all" })).isError, true);
    const probe = { experiment: "voice-1", target: "cancel" };
    for (const invalid of [{ target: "end" }, { point: "12,13" }, { x: 42 }, { experiment: "" }])
      assert.equal((await call("lab_probe", { ...probe, ...invalid })).isError, true);
    assert.ok(!fs.existsSync(path.join(root, "calls")));

    respond({ out: JSON.stringify({ summary: "Saved" }) });
    const named = { experiment: "voice-1" };
    for (const [tool, input] of [
      ["lab_start", { ...terminal, sizes: ["compact", "production"] }],
      ["lab_start", { ...launcher, sweep: true }],
      ["lab_start", { experiment: "names", scenario: "launcher.long-names", size: "production" }],
      ["lab_start", { ...thread, widths: [420, 620], appearance: "light" }],
      ["lab_start", { ...thread, sweep: true, min: 320, max: 600, step: 20 }],
      ["lab_review", { ...named, previous: true }],
      ["lab_review", { ...named, size: "compact" }],
      ["lab_cancel", named],
      ["lab_probe", probe],
      ["lab_probe", { ...named, target: "actions", point: "outside" }],
      ["lab_inspect", named],
      ["lab_inspect", { ...named, run: "review", size: "compact" }],
      ["lab_inspect", { ...named, run: "tap-actions.edge" }],
      ["lab_list"],
      ["lab_finish", named],
      ["lab_stop"],
    ])
      assert.equal((await call(tool, input)).content[0].text, "Saved");
    assert.deepEqual(calls(), [
      ["start", "voice-1", "terminal.voice-long", "--sizes", "compact,production", "--json"],
      ["start", "list", "launcher.threads", "--sweep", "--json"],
      ["start", "names", "launcher.long-names", "--size", "production", "--json"],
      [
        "start",
        "small",
        "threads.pending-question",
        "--widths",
        "420,620",
        "--appearance",
        "light",
        "--json",
      ],
      [
        "start",
        "small",
        "threads.pending-question",
        "--sweep",
        "--min",
        "320",
        "--max",
        "600",
        "--step",
        "20",
        "--json",
      ],
      ["review", "voice-1", "--previous", "--json"],
      ["review", "voice-1", "--size", "compact", "--json"],
      ["act", "cancel", "--experiment", "voice-1", "--json"],
      ["probe", "cancel", "--experiment", "voice-1", "--json"],
      ["probe", "actions", "--experiment", "voice-1", "--point", "outside", "--json"],
      ["inspect", "voice-1", "--json"],
      ["inspect", "voice-1", "--run", "review", "--size", "compact", "--json"],
      ["inspect", "voice-1", "--run", "tap-actions.edge", "--json"],
      ["experiments", "--json"],
      ["finish", "voice-1", "--json"],
      ["stop", "--json"],
    ]);

    // Transport defaults come from the CLI. An omitted flag and explicit
    // false are equivalent. The scalar width is shared with the CLI as well.
    for (const [input, args] of [
      [terminal, []],
      [thread, []],
      [{ ...thread, width: 540, sweep: false }, ["--width", "540"]],
      [{ ...thread, sweep: true }, ["--sweep"]],
      [{ ...launcher, scenario: "launcher", repos: 0, width: 850 }, ["--repos", "0", "--width", "850"]],
      [
        {
          ...terminal,
          scenario: "terminal",
          voice: "countdown",
          text: "--sample",
          progress: 0,
          focus: "countdown",
          corners: true,
        },
        ["--voice", "countdown", "--text=--sample", "--progress", "0", "--focus", "countdown", "--corners"],
      ],
    ]) {
      assert.equal((await call("lab_start", input)).content[0].text, "Saved");
      const cli = ["start", input.experiment, input.scenario, ...args, "--json"];
      assert.deepEqual(parseCommand(calls().at(-1)), parseCommand(cli));
    }
  },
);

test(
  "lab MCP embeds bounded local PNGs and reports CLI errors without breaking the session",
  { timeout: 15_000 },
  async (t) => {
    const { call, respond, lab, root } = await fixture(t);
    const inspect = () => call("lab_inspect", { experiment: "sample" });
    respond({ error: "Experiment is missing" });
    assert.deepEqual(await inspect(), {
      isError: true,
      content: [{ type: "text", text: "Experiment is missing" }],
    });
    respond({ out: "unexpected output" });
    assert.equal((await inspect()).isError, true);
    const png =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII=";
    const image = path.join(lab, "sample.png");
    const report = path.join(lab, "result.json");
    fs.writeFileSync(report, "{}");
    fs.writeFileSync(image, png, "base64");
    const setImages = (...images) =>
      respond({
        out: JSON.stringify({
          summary: "420 px fits",
          report,
          previews: images.map((image) => ({ label: "420 px", image })),
        }),
      });
    setImages(image, image, image, image);
    const { content } = await inspect();
    assert.ok(content[0].text.includes("420 px fits") && content[0].text.includes(report));
    const images = content.filter((item) => item.type === "image");
    assert.equal(images.length, 3);
    assert.deepEqual(images[0], { type: "image", mimeType: "image/png", data: png });

    const pairs = ["compact", "production", "expanded"].flatMap((size) =>
      ["rest → hover", "after tap"].map((action) => ({
        image,
        label: size + " · " + action,
        // Support both pre-grouping experiments and current captures.
        group: size === "production" ? undefined : size,
      })),
    );
    const showPairs = async (previews) => {
      respond({ out: JSON.stringify({ summary: "Probe", report, previews }) });
      return (await inspect()).content;
    };
    const all = await showPairs(pairs);
    assert.equal(all.filter((item) => item.type === "image").length, 6);
    assert.deepEqual(
      all
        .filter((item) => item.text)
        .slice(1)
        .map((item) => item.text),
      pairs.map((p) => p.label),
    );
    const big = path.join(lab, "big.png");
    fs.writeFileSync(big, png, "base64");
    fs.truncateSync(big, 4 * 1024 * 1024);
    const partial = await showPairs(pairs.map((item, i) => (i === 3 ? { ...item, image: big } : item)));
    assert.equal(partial.filter((item) => item.type === "image").length, 4);
    assert.ok(!partial.some((item) => item.text?.includes("production")));
    assert.match(partial.at(-1).text, /Showing 4 of 6/);
    assert.match((await showPairs(pairs.slice(0, 1))).at(-1).text, /Showing 0 of 1/);
    const outside = path.join(root, "outside.png");
    fs.writeFileSync(outside, png, "base64");
    fs.symlinkSync(outside, path.join(lab, "escape.png"));
    for (const file of [outside, path.join(lab, "escape.png")]) {
      setImages(file);
      assert.equal((await inspect()).isError, true);
    }
    setImages(image);
    fs.writeFileSync(image, "garbage");
    assert.equal((await inspect()).isError, true);
    fs.truncateSync(image, 4 * 1024 * 1024 + 1);
    assert.ok(!(await inspect()).content.some((item) => item.type === "image"));
  },
);
