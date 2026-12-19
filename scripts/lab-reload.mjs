import { createHash } from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";

const project = "prototypes/terminal-controls/TerminalLab.xcodeproj";
// Both surfaces use the same compiled LabSupport framework. Classify only
// editable view sources here. The host owns all other project inputs.
const sharedViews = [
  "AppCorners.swift",
  "LauncherRowSurface.swift",
  "LabWindowProbe.swift",
  "WindowLoadView.swift",
];
const launcherViews = new Set([
  "ContentView.swift",
  "RepoRowView.swift",
  "RepositoryAvatar.swift",
  "WorkspaceRowView.swift",
  "ThreadsLauncher.swift",
  "RunningLauncher.swift",
  "TerminalRowView.swift",
  "FrontendListView.swift",
  ...sharedViews,
]);
const terminalViews = new Set([
  "LabTerminalWindow.swift",
  "TerminalWindowSurface.swift",
  "TerminalNameHeader.swift",
  "NameEditorButton.swift",
  "WindowAttentionBorder.swift",
  "FixtureSurfaces.swift",
  "TerminalVoiceControls.swift",
  "VoiceMagicSpace.swift",
  "HandGuides.swift",
  "WristWorkspaceView.swift",
  "VoiceSolarAudio.swift",
  "VoiceFlow.swift",
  "VoiceFilaments.swift",
  "VoicePlasma.swift",
  "VoiceMagic.swift",
  "VoiceComet.swift",
  "VoiceFireflies.swift",
  "VoiceResonance.swift",
  "VoiceShowcase.swift",
  "WindowVoiceControlLayout.swift",
  "TerminalGlassControlStyle.swift",
  "TerminalZoomControls.swift",
  ...sharedViews,
]);
const maxReloads = 12;

// An installed or already compiled original factory works for any scenario.
// Worktrees needs its original types for SwiftUI's pinned lazy row geometry.
// A scene style change always requires a new process.
export function reloadPlan(lease, { sourceHash, hostHash }, { scenario, codex, baseline }, enabled) {
  if (!lease || !!lease.codex !== codex) return { kind: "launch" };
  const eraseTypes = scenario !== "launcher.worktrees" && !lease.factories?.[sourceHash];
  const factoryKey = eraseTypes ? `erased:${sourceHash}` : sourceHash;
  const canReload = enabled && !baseline;
  if (lease.factoryKey === factoryKey) return { kind: canReload || !lease.revision ? "replay" : "launch" };

  const reuse = lease.factories?.[factoryKey];
  if (canReload && lease.hostHash === hostHash && (reuse || lease.reloads < maxReloads))
    return { kind: "reload", factoryKey, eraseTypes, reuse };
  return { kind: "launch" };
}

// Hash actual project references, including shared production Swift files,
// resources and uncommitted changes. Unrelated app edits need no reinstall.
async function fingerprint(root, launcher, command, benchmark) {
  const pbx = path.join(root, project, "project.pbxproj");
  const [description, version] = await Promise.all([
    command("plutil", ["-convert", "json", "-o", "-", pbx]),
    command("xcodebuild", ["-version"]),
  ]);
  const { objects, rootObject } = JSON.parse(description);
  const host = createHash("sha256").update(version);
  if (benchmark) host.update("benchmark");
  const terminalHash = host.copy().update("terminal");
  const launcherHash = host.copy().update("launcher");
  async function include(file) {
    if ((await fs.stat(file)).isDirectory()) {
      for (const child of (await fs.readdir(file)).sort()) await include(path.join(file, child));
    } else {
      const name = path.relative(root, file);
      const data = await fs.readFile(file);
      const source = path.basename(file);
      const add = (hash) => hash.update(name).update("\0").update(data);
      if (terminalViews.has(source)) add(terminalHash);
      if (launcherViews.has(source)) add(launcherHash);
      if (!terminalViews.has(source) && !launcherViews.has(source)) add(host);
    }
  }
  async function visit(id, base) {
    const item = objects[id];
    if (item.sourceTree === "BUILT_PRODUCTS_DIR") return;
    const location = path.join(base, item.path ?? "");
    if (item.isa === "PBXFileReference") await include(location);
    for (const child of item.children ?? []) await visit(child, location);
  }
  await include(pbx);
  await include(path.join(root, project, "xcshareddata/xcschemes/TerminalLab.xcscheme"));
  // The build settings reference this separately from the source groups.
  await include(path.join(root, "prototypes/terminal-controls/TerminalLab/Info.plist"));
  await visit(objects[rootObject].mainGroup, path.dirname(path.dirname(pbx)));
  const hostHash = host.digest("hex");
  const terminalSource = terminalHash.update(hostHash).digest("hex");
  const launcherSource = launcherHash.update(hostHash).digest("hex");
  return {
    version,
    sourceHash: launcher ? launcherSource : terminalSource,
    hostHash,
    builtins: { [terminalSource]: "terminal", [launcherSource]: "launcher" },
  };
}

// These inputs mirror the Debug target. The project test checks both
// surfaces against Xcode without querying build settings on each edit.
export function reloadInputs(launcher) {
  const views = launcher ? launcherViews : terminalViews;
  const entry = launcher ? "LauncherLabWindow.swift" : "LabControlView.swift";
  // prettier-ignore
  const flags = [
    "-target", "arm64-apple-xros26.2-simulator",
    "-DDEBUG", "-DTERMINAL_LAB", "-DTERMINAL_LAB_RELOAD",
    ...(launcher ? ["-DLAUNCHER_LAB"] : []),
    "-Xfrontend", "-testable-import-module", "-Xfrontend", "LabSupport",
    "-swift-version", "6", "-strict-concurrency=complete", "-warnings-as-errors",
  ];
  return { sources: new Set([...views, entry]), flags };
}

// Rebuild the active SwiftUI graph under a unique module name. Use Xcode's
// inputs verbatim (including escaped paths) and link to the installed host’s
// fixture framework. No model, service or controller needs recompilation.
async function buildSurface(command, derived, nonce, library, launcher, eraseTypes) {
  const list = path.join(
    derived,
    "Build/Intermediates.noindex/TerminalLab.build/Debug-xrsimulator",
    "TerminalLab.build/Objects-normal/arm64/TerminalLab.SwiftFileList",
  );
  const { sources, flags } = reloadInputs(launcher);
  const files = (await fs.readFile(list, "utf8")).split(/\r?\n/).filter((line) => {
    const name = path.basename(line.replaceAll('"', ""));
    return sources.has(name) || name === "GeneratedAssetSymbols.swift";
  });
  const inputs = library + ".SwiftFileList";
  try {
    await fs.writeFile(inputs, files.join("\n") + "\n");
    // prettier-ignore
    const args = [
      "--sdk", "xrsimulator", "swiftc",
      ...flags,
      "-parse-as-library", "-module-name", "TerminalLab_" + nonce.replaceAll("-", ""),
      ...(eraseTypes ? ["-Xfrontend", "-enable-experimental-opaque-type-erasure"] : []),
      "-F", path.join(derived, "Build/Products/Debug-xrsimulator"),
      "-framework", "LabSupport",
      "-j", "12", "-emit-library", "@" + inputs, "-o", library,
    ];
    await command("xcrun", args, 60_000);
  } finally {
    await fs.rm(inputs, { force: true });
  }
}

// Both the full app and the reload module must match the original inputs at
// handoff. Keep source changes distinct from recoverable compiler failures.
export async function nativeBuild({ root, cache, launcher, baseline, benchmark }, command, timed) {
  const derived = path.join(
    cache,
    benchmark ? "bench/derived" : baseline ? "baseline-derived" : "native-derived",
  );
  const inspect = () => fingerprint(root, launcher, command, benchmark);
  const sources = await timed("fingerprintMs", inspect);
  async function verify() {
    const { builtins } = await timed("verifyMs", inspect);
    if (!Object.keys(sources.builtins).every((hash) => builtins[hash] === sources.builtins[hash]))
      throw new Error("Terminal Lab changed during build. Rerun the scenario.");
  }

  async function app(udid) {
    // prettier-ignore
    const args = [
      "-quiet", "-project", path.join(root, project),
      "-scheme", "TerminalLab", "-sdk", "xrsimulator", "-configuration", "Debug",
      "-destination", "id=" + udid, "-derivedDataPath", derived,
      "CODE_SIGNING_ALLOWED=NO", "build",
    ];
    await timed("buildMs", () => command("xcodebuild", args, 180_000));
    await verify();
    return path.join(derived, "Build/Products/Debug-xrsimulator/TerminalLab.app");
  }

  async function stage(nonce, eraseTypes, documents) {
    const library = path.join(cache, `lab-${nonce}.dylib`);
    let staged;
    try {
      // Resolve the app container while swiftc runs. Wait for both before
      // cleanup, including when a container lookup fails immediately.
      const [container, build] = await Promise.allSettled([
        documents(),
        timed("moduleBuildMs", () => buildSurface(command, derived, nonce, library, launcher, eraseTypes)),
      ]);
      if (container.status === "rejected") throw container.reason;
      if (build.status === "rejected") throw build.reason;
      staged = path.join(container.value, path.basename(library));
      await fs.copyFile(library, staged);
      return { dir: container.value, staged };
    } catch (error) {
      if (staged) await fs.rm(staged, { force: true });
      throw error;
    } finally {
      await fs.rm(library, { force: true });
    }
  }

  return { ...sources, app, stage, verify };
}
