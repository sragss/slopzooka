import fs from "node:fs/promises";
import path from "node:path";

// Build a throwaway Swift binary. Each replay must detect its own fault.
// A missing or ambiguous edit is a broken check, never a passing regression.
const faults = {
  WindowPersistence: [
    "(id, change) in changes where pending[hostID]?[id] == change",
    "(id, _) in changes",
  ],
  CompanionClient: [
    "lhs.revision == rhs.revision",
    "lhs.endpoint == rhs.endpoint",
  ],
  TerminalVoiceController: [
    "pendingCommand ?? TerminalVoiceCommand(",
    "TerminalVoiceCommand(",
  ],
  WindowGateway: [
    "pendingLaunches[intent] = pending",
    "pendingLaunches = pendingLaunches.filter { $0.value.workspace != nil }\n        pendingLaunches[intent] = pending",
  ],
};

export async function regressionSources(inputs, temporary) {
  const files = [...inputs];
  for (const [name, [match, replacement]] of Object.entries(faults)) {
    const index = files.findIndex(
      (file) => path.basename(file) === name + ".swift",
    );
    const source = await fs.readFile(files[index], "utf8");
    const parts = source.split(match);
    if (parts.length !== 2)
      throw new Error("Update regression edit for " + name);
    files[index] = path.join(temporary, name + ".swift");
    await fs.writeFile(files[index], parts.join(replacement));
  }
  return files;
}
