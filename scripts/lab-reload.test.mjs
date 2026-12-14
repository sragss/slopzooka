import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import path from "node:path";
import test from "node:test";
import { reloadInputs } from "./lab-reload.mjs";

const mac = { skip: process.platform !== "darwin" };

function projectInputs() {
  const file = path.resolve(
    import.meta.dirname,
    "../prototypes/terminal-controls/TerminalLab.xcodeproj/project.pbxproj",
  );
  const { rootObject, objects } = JSON.parse(execFileSync("plutil", ["-convert", "json", "-o", "-", file]));
  const project = objects[rootObject];
  const target = (name) => project.targets.map((id) => objects[id]).find((item) => item.name === name);
  const app = target("TerminalLab");
  const sources = (item) =>
    item.buildPhases
      .map((id) => objects[id])
      .filter((phase) => phase.isa === "PBXSourcesBuildPhase")
      .flatMap((phase) => phase.files.map((id) => path.basename(objects[objects[id].fileRef].path)))
      .filter((name) => name.endsWith(".swift"));
  const debug = (item) =>
    objects[item.buildConfigurationList].buildConfigurations
      .map((id) => objects[id])
      .find((config) => config.name === "Debug").buildSettings;
  return {
    app: sources(app),
    support: sources(target("LabSupport")),
    settings: { ...debug(project), ...debug(app) },
  };
}

test("each app Swift source belongs to a reload surface or the installed scene host", mac, () => {
  const { app, support } = projectInputs();
  const names = [...app, ...support];
  assert.equal(new Set(names).size, names.length, "The reload planner matches Swift sources by basename");
  const classified = new Set([
    "TerminalLabApp.swift",
    ...reloadInputs(true).sources,
    ...reloadInputs(false).sources,
  ]);
  assert.deepEqual([...classified].sort(), app.sort(), "Update the surface lists in lab-reload.mjs");
});

test("both reload modules track the installed TerminalLab Debug compiler settings", mac, () => {
  const { settings } = projectInputs();
  const words = (value) => value.split(/\s+/).filter((word) => word && word !== "$(inherited)");
  assert.ok(words(settings.SUPPORTED_PLATFORMS).includes("xrsimulator"));
  assert.equal(settings.SWIFT_OPTIMIZATION_LEVEL, "-Onone");
  for (const launcher of [false, true]) {
    const { flags } = reloadInputs(launcher);
    // Terminal reloads omit the launcher-only bounds probe. Both modules
    // export their reload entry point instead of the application's @main.
    const defines = words(settings.SWIFT_ACTIVE_COMPILATION_CONDITIONS)
      .filter((key) => launcher || key !== "LAUNCHER_LAB")
      .concat("TERMINAL_LAB_RELOAD")
      .map((key) => "-D" + key);
    assert.deepEqual(flags.filter((flag) => flag.startsWith("-D")).sort(), defines.sort());
    assert.deepEqual(
      flags.filter((flag) => !flag.startsWith("-D")),
      [
        "-target",
        `arm64-apple-${settings.SDKROOT}${settings.XROS_DEPLOYMENT_TARGET}-simulator`,
        ...words(settings.OTHER_SWIFT_FLAGS),
        "-swift-version",
        settings.SWIFT_VERSION.replace(/\.0$/, ""),
        "-strict-concurrency=" + settings.SWIFT_STRICT_CONCURRENCY,
        ...(settings.SWIFT_TREAT_WARNINGS_AS_ERRORS === "YES" ? ["-warnings-as-errors"] : []),
      ],
    );
  }
});
