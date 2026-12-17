import { swiftSources } from "./swift-sources.mjs";
import { execFileSync } from "node:child_process";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const sharedSources = await swiftSources(path.join(root, "apps/shared"));
process.chdir(root);
if (process.platform !== "darwin")
  throw new Error("Build the companion app on macOS with Xcode installed.");
if (Number(process.versions.node.split(".")[0]) < 22)
  throw new Error("Node.js 22+ is required.");
const run = (command, args) =>
  execFileSync(command, args, { stdio: "inherit" });
// Ad-hoc signatures identify a specific binary hash, invalidating privacy grants on updates.
// Prefer a certificate-backed identity; allow an explicit override for CI or a specific team.
let signingIdentity = process.env.SLOPZOOKA_SIGN_IDENTITY;
if (!signingIdentity) {
  const identities = execFileSync(
    "security",
    ["find-identity", "-v", "-p", "codesigning"],
    { encoding: "utf8" },
  );
  signingIdentity = [
    ...identities.matchAll(
      /\b([A-F0-9]{40}) "((?:Apple Development|Developer ID Application|Mac Developer):[^"\n]+)"/g,
    ),
  ][0]?.[1];
}
if (!signingIdentity) {
  throw new Error(
    "No Mac signing identity found. Add an Apple development account in Xcode, or explicitly use SLOPZOOKA_SIGN_IDENTITY=- for an ad-hoc test build (privacy permissions may reset on every update).",
  );
}
console.log(
  `Signing companion with ${signingIdentity === "-" ? "ad-hoc identity (permissions may reset)" : signingIdentity}`,
);
const devBuild = process.env.SLOPZOOKA_BUILD_ID;
if (devBuild && !/^[0-9a-f-]{36}$/.test(devBuild))
  throw new Error("Invalid Dev build ID");
const destination = path.resolve(
  process.env.SLOPZOOKA_BUILD_DIR ?? path.join(root, "build/mac-app"),
);
function requireStopped() {
  const bundle = path.join(destination, "SlopZooka.app");
  const processes = execFileSync("ps", ["-axo", "command="], {
    encoding: "utf8",
  }).split("\n");
  if (
    processes.some(
      (line) =>
        line.trim() === `${bundle}/Contents/MacOS/SlopZooka` ||
        line.trim().startsWith(`${bundle}/Contents/Resources/runtime/node `),
    )
  ) {
    throw new Error(
      "Quit the app running from build/mac-app before rebuilding it. Active sessions will not be interrupted by this build.",
    );
  }
}
requireStopped();
await fs.mkdir(path.dirname(destination), { recursive: true });
const build = await fs.mkdtemp(path.join(path.dirname(destination), ".slz-mac-app-staging-"));
const app = path.join(build, "SlopZooka.app");
const resources = path.join(app, "Contents/Resources");
const source = path.join(root, "apps/mac-menu");
try {
  await fs.mkdir(path.join(app, "Contents/MacOS"), { recursive: true });
  await fs.mkdir(path.join(resources, "runtime"), { recursive: true });
  run("pnpm", ["build:harness"]);
  run("pnpm", ["--filter", "@slz/mac-companion", "build:transport"]);
  run("pnpm", ["--filter", "@slz/mac-companion", "build:windows"]);
  run("pnpm", [
    "--filter",
    "@slz/mac-companion",
    "deploy",
    "--prod",
    "--legacy",
    path.join(resources, "host"),
  ]);
  await fs.mkdir(path.join(resources, "host/native"), { recursive: true });
  await fs.copyFile(path.join(root, "apps/mac-companion/native/transport-host"), path.join(resources, "host/native/transport-host"));
  await fs.chmod(path.join(resources, "host/native/transport-host"), 0o755);
  run("codesign", ["--force", "--sign", signingIdentity, path.join(resources, "host/native/transport-host")]);
  for (const binary of ["window-host", "pdf-raster"]) {
    const destination = path.join(resources, "host/native", binary);
    await fs.copyFile(path.join(root, "apps/mac-companion/native", binary), destination);
    await fs.chmod(destination, 0o755);
    run("codesign", ["--force", "--sign", signingIdentity, "--identifier", "com.slopzooka." + binary, destination]);
  }
  // Legacy deploy leaves a workspace self-link pointing back to the checkout.
  await fs.rm(
    path.join(
      resources,
      "host/node_modules/.pnpm/node_modules/@slz/mac-companion",
    ),
    { force: true },
  );
  run("pnpm", [
    "--filter",
    "@slz/mac-companion",
    "exec",
    "esbuild",
    "src/server.ts",
    "--bundle",
    "--platform=node",
    "--format=esm",
    "--packages=external",
    `--outfile=${resources}/host/src/server.mjs`,
  ]);
  run("pnpm", ["--filter", "@slz/mac-companion", "exec", "esbuild", "src/preview-mcp.ts",
    "--bundle", "--platform=node", "--format=esm", "--packages=external",
    `--outfile=${resources}/host/src/preview-mcp.mjs`]);
  run("node", [
    path.join(root, "apps/mac-companion/scripts/build-session-runtime.mjs"),
    path.join(resources, "session-runtime"),
  ]);
  await fs.copyFile(process.execPath, path.join(resources, "runtime/node"));
  await fs.chmod(path.join(resources, "runtime/node"), 0o755);
  // node-pty ships its helper without an executable bit in some package versions.
  async function fixHelpers(directory) {
    for (const entry of await fs.readdir(directory, { withFileTypes: true })) {
      const file = path.join(directory, entry.name);
      if (entry.isDirectory()) await fixHelpers(file);
      else if (entry.name === "spawn-helper") await fs.chmod(file, 0o755);
    }
  }
  await fixHelpers(path.join(resources, "host/node_modules"));
  await fs.copyFile(
    path.join(source, "Info.plist"),
    path.join(app, "Contents/Info.plist"),
  );
  if (devBuild) {
    const plist = path.join(app, "Contents/Info.plist");
    for (const [key, value] of Object.entries({
      CFBundleIdentifier: "com.slopzooka.companion.dev",
      CFBundleName: "SlopZooka Dev",
      CFBundleDisplayName: "SlopZooka Dev",
    })) run("plutil", ["-replace", key, "-string", value, plist]);
    run("plutil", ["-replace", "NSBonjourServices", "-json", '["_slopzooka-dev._tcp"]', plist]);
    run("plutil", ["-insert", "SlopZookaDevBuild", "-string", devBuild, plist]);

    // Use the page's own stylesheet so the Threads CSP stays intact.
    const web = path.join(resources, "host/public");
    const badge = `
body::after {
  content: "DEV"; position: fixed; left: 10px; bottom: 8px;
  z-index: 2147483647; pointer-events: none;
  background: #ffb14a; color: #201508; border-radius: 9px;
  padding: 3px 7px; font: 800 10px system-ui; letter-spacing: 1px;
}
`;
    for (const [page, style] of Object.entries({
      index: "harness", terminal: "terminal", "bug-report": "bug-report", "thread/index": "thread/ui",
    })) {
      const html = path.join(web, page + ".html");
      const text = await fs.readFile(html, "utf8");
      await fs.writeFile(html, text.replace("<title>", "<title>DEV · "));
      await fs.appendFile(path.join(web, style + ".css"), badge);
    }
  }
  const sources = await swiftSources(path.join(source, "Sources"));
  sources.push(...sharedSources);
  const target = `${process.arch === "arm64" ? "arm64" : "x86_64"}-apple-macosx13.0`;
  run("xcrun", [
    "swiftc",
    "-swift-version",
    "5",
    "-strict-concurrency=complete",
    "-warnings-as-errors",
    "-O",
    "-target",
    target,
    ...sources,
    "-o",
    path.join(app, "Contents/MacOS/SlopZooka"),
  ]);
  run("xcrun", [
    "swiftc",
    ...(devBuild ? ["-D", "SLOPZOOKA_DEV"] : []),
    path.join(source, "Sources/CompanionIcon.swift"),
    path.join(source, "render-icon.swift"),
    "-o",
    path.join(build, "render-icon"),
  ]);
  run(path.join(build, "render-icon"), [path.join(build, "AppIcon.iconset")]);
  run("iconutil", [
    "-c",
    "icns",
    path.join(build, "AppIcon.iconset"),
    "-o",
    path.join(resources, "AppIcon.icns"),
  ]);
  run("codesign", ["--force", "--deep", "--sign", signingIdentity, app]);
  run("codesign", ["--verify", "--deep", "--strict", app]);
  // Publish only a complete, signed bundle; failures preserve the previous build.
  requireStopped();
  const previous = `${build}.previous`;
  let hadPrevious = false;
  try {
    await fs.rename(destination, previous);
    hadPrevious = true;
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
  try {
    await fs.rename(build, destination);
  } catch (error) {
    if (hadPrevious) await fs.rename(previous, destination);
    throw error;
  }
  if (hadPrevious) await fs.rm(previous, { recursive: true, force: true });
  console.log(
    `Built ${path.join(destination, "SlopZooka.app")}`,
  );
  if (!devBuild) console.log("Move it to Applications, then open it. No Node/pnpm installation is needed to run the app.");
} finally {
  await fs.rm(build, { recursive: true, force: true });
}
