import assert from "node:assert/strict";
import test from "node:test";
import { dictationHints } from "../src/dictation-context.js";

test("speech hints favor the selected model, branch, title, visible symbols and recent terminology", () => {
  const terms = dictationHints({
    model: "gpt-6.3-astra",
    repository: "sragss/slopzooka",
    branch: "feat/voice-overlays",
    title: "Dictation Lab",
    visible: [
      "WindowGateway.swift and SpeechCaptureController",
      "SwiftUI SwiftUI",
    ],
    recent: ["Codex uses WebKit"],
  });
  assert.equal(terms[0], "GPT-6.3 Astra");
  for (const word of [
    "SlopZooka",
    "feat/voice-overlays",
    "Dictation Lab",
    "WindowGateway.swift",
    "SpeechCaptureController",
    "SwiftUI",
    "WebKit",
  ])
    assert.ok(terms.includes(word), word);
  assert.equal(terms.filter((w) => w === "SwiftUI").length, 1);
  assert.deepEqual(dictationHints({}), []);
});
test("ignore credentials, addresses, tool-like assignments and noisy IDs, and bound the result", () => {
  const terms = dictationHints({
    branch: "feature/key-123456789",
    visible: [
      "Authorization: Bearer ExampleSensitiveValue",
      "API_KEY=ExampleApiKey",
      "dev@ExamplePrivate.org https://ExampleSecretHost.com/x",
      "OtherField=CustomValue",
      "sk-NotARealKey",
      "GitHub",
    ],
  });
  assert.deepEqual(
    terms.filter((t) => /Example|CustomValue|NotAReal|123456789/.test(t)),
    [],
  );
  assert.ok(terms.includes("GitHub"));
  assert.equal(
    dictationHints({
      visible: [
        Array.from({ length: 80 }, (_, i) => "ExampleClass" + i).join(" "),
      ],
    }).length,
    40,
  );
});
