import assert from "node:assert/strict";
import test from "node:test";
import { workspaceImageReference } from "../src/thread-image-reference.js";

test("image URLs resolve once inside the Codex workspace and fit the native bridge", () => {
  const thread = { provider: "codex", cwd: "/Code/App One/" } as const;
  for (const prefix of ["/Code/App%20One/", "./", ""]) {
    assert.equal(
      workspaceImageReference(thread, prefix + ".build/Review%201/Headset.PNG"),
      "workspace-image/.build/Review 1/Headset.PNG",
    );
  }
  for (const url of [
    "/Code/App%20One2/.build/frame.png",
    "//host/outputs/frame.png",
    "file:///Code/App%20One/outputs/frame.png",
    ".build/%2E%2E/secrets.png",
    "outputs/%252E%252E/frame.png",
    "outputs//frame.png",
    "outputs/%xx.png",
    "outputs/frame.svg",
    "outputs/frame.png?other=true",
    "outputs/" + "a".repeat(380) + ".jpg",
  ])
    assert.equal(workspaceImageReference(thread, url), undefined, url);
  for (const cwd of ["/", "", "relative"])
    assert.equal(
      workspaceImageReference({ ...thread, cwd }, "outputs/frame.png"),
      undefined,
    );
  assert.equal(
    workspaceImageReference(
      { ...thread, provider: "claude" },
      "outputs/frame.png",
    ),
    undefined,
  );
});
