import type {
  ThreadModel,
  ThreadSummary,
  ThreadTurnOptions,
} from "../../../packages/protocol/src/threads.js";

import { bindThreadDictation } from "./thread-dictation.js";

export function threadComposerControls({
  loadModels,
  browserDictation,
  input,
  report,
}: {
  loadModels: () => Promise<ThreadModel[]>;
  browserDictation: boolean;
  input: HTMLTextAreaElement;
  report: (message: string) => void;
}) {
  const elements = <T extends HTMLElement>(id: string) =>
    document.getElementById(id)! as T;
  const picker = elements<HTMLButtonElement>("model-picker");
  const panel = elements("model-options");
  const modelSelect = elements<HTMLSelectElement>("model-select");
  const effortSelect = elements<HTMLInputElement>("effort-select");
  const effortOptions = elements("effort-options");
  const effortValue = elements("effort-value");
  const mic = elements<HTMLButtonElement>("dictate");
  const notice = elements("model-notice");
  let models: ThreadModel[] = [];
  let catalogLoaded = false;
  let loadingModels = false;
  let thread: ThreadSummary | undefined;
  let selectedModel = "";
  let selectedEffort: string | undefined;

  function syncModel() {
    const id = selectedModel || thread?.model;
    const model = models.find((entry) => entry.id === id);
    const effort = selectedModel ? selectedEffort : thread?.effort;
    elements("model-title").textContent = model?.label ?? id ?? "Model";
    elements("effort-title").textContent = effort ? effortLabel(effort) : "";
  }

  function syncEffort() {
    const model = models.find((entry) => entry.id === selectedModel);
    const efforts = model?.efforts ?? [];
    effortOptions.hidden = efforts.length < 2;
    effortSelect.max = String(Math.max(0, efforts.length - 1));
    effortSelect.value = String(
      Math.max(0, efforts.indexOf(selectedEffort ?? "")),
    );
    effortValue.textContent = selectedEffort ? effortLabel(selectedEffort) : "";
    if (selectedEffort)
      effortSelect.setAttribute("aria-valuetext", effortLabel(selectedEffort));
    elements("effort-ticks").replaceChildren(
      ...efforts.map((effort) => {
        const tick = document.createElement("span");
        tick.textContent = effortLabel(effort);
        return tick;
      }),
    );
    syncModel();
  }

  panel.addEventListener("beforetoggle", (event) => {
    if (
      (event as ToggleEvent).newState !== "open" ||
      catalogLoaded ||
      loadingModels
    )
      return;
    loadingModels = true;
    notice.textContent = "Loading models…";
    modelSelect.disabled = true;
    void loadModels()
      .then((choices) => {
        models = choices;
        catalogLoaded = choices.length > 0;
        const options = models.map(
          (model) =>
            new Option(
              model.label + (model.isDefault ? " · Recommended" : ""),
              model.id,
            ),
        );
        modelSelect.replaceChildren(
          new Option("Keep thread settings", ""),
          ...options,
        );
        modelSelect.value = selectedModel;
        modelSelect.disabled = !choices.length;
        notice.textContent = choices.length
          ? ""
          : "Model selection is unavailable on this Mac.";
        syncModel();
      })
      .catch(() => {
        notice.textContent = "Could not load models. Reopen to retry.";
      })
      .finally(() => {
        loadingModels = false;
      });
  });

  modelSelect.onchange = () => {
    selectedModel = modelSelect.value;
    const model = models.find((entry) => entry.id === selectedModel);
    selectedEffort = model?.defaultEffort ?? model?.efforts[0];
    syncEffort();
  };
  effortSelect.oninput = () => {
    selectedEffort = models.find((model) => model.id === selectedModel)
      ?.efforts[Number(effortSelect.value)];
    syncEffort();
  };

  mic.hidden = !browserDictation;
  const voice = browserDictation
    ? bindThreadDictation({ input, mic, report })
    : undefined;

  return {
    setThread(next: ThreadSummary | undefined) {
      if (next?.id !== thread?.id) {
        selectedModel = "";
        selectedEffort = undefined;
        modelSelect.value = "";
        panel.hidePopover();
        voice?.reset();
      }
      thread = next;
      syncEffort();
    },
    setEnabled(enabled: boolean, canChooseModel = true) {
      picker.disabled = !enabled || !canChooseModel;
      voice?.setEnabled(enabled);
      if (picker.disabled) {
        if (panel.matches(":popover-open")) panel.hidePopover();
      }
    },
    selection(): ThreadTurnOptions {
      return selectedModel
        ? { model: selectedModel, effort: selectedEffort }
        : {};
    },
  };
}

function effortLabel(effort: string): string {
  const labels: Record<string, string> = {
    xhigh: "Extra high",
    minimal: "Minimal",
  };
  return labels[effort] ?? effort.charAt(0).toUpperCase() + effort.slice(1);
}
