import type {
  ThreadModel,
  ThreadSummary,
  ThreadTurnOptions,
} from "../../../packages/protocol/src/threads.js";

type SpeechResult = { isFinal: boolean; 0: { transcript: string } };
type LocalRecognition = EventTarget & {
  lang: string;
  processLocally: boolean;
  start(): void;
  abort(): void;
  stop(): void;
};
type RecognitionConstructor = {
  new (): LocalRecognition;
  available?: (options: {
    langs: string[];
    processLocally: true;
  }) => Promise<string>;
};

export function threadComposerControls({
  loadModels,
  nativeDictate,
  input,
  report,
}: {
  loadModels: () => Promise<ThreadModel[]>;
  nativeDictate?: (draft: string) => Promise<unknown>;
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
  let recognition: LocalRecognition | undefined;
  let voiceGeneration = 0;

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

  const replaceDraft = (text: string) => {
    input.value = text.slice(0, input.maxLength);
    input.dispatchEvent(new Event("input"));
    input.focus();
  };
  window.addEventListener("slz-thread-dictation", (event) => {
    const detail: unknown = (event as CustomEvent<unknown>).detail;
    if (nativeDictate && typeof detail === "string") replaceDraft(detail);
  });

  async function dictateInBrowser() {
    const generation = ++voiceGeneration;
    const browser = window as Window & {
      SpeechRecognition?: RecognitionConstructor;
      webkitSpeechRecognition?: RecognitionConstructor;
    };
    const Speech = browser.SpeechRecognition ?? browser.webkitSpeechRecognition;
    const lang = navigator.language;
    if (
      !Speech?.available ||
      (await Speech.available({ langs: [lang], processLocally: true })) !==
        "available"
    )
      throw new Error("On-device dictation is unavailable in this browser.");
    if (mic.disabled || generation !== voiceGeneration) return;
    const session = new Speech();
    session.lang = lang;
    session.processLocally = true;
    recognition = session;
    mic.setAttribute("aria-pressed", "true");
    mic.setAttribute("aria-label", "Stop dictation");
    session.addEventListener("result", (event) => {
      if (recognition !== session) return;
      const results = event as Event & {
        results: ArrayLike<SpeechResult>;
        resultIndex: number;
      };
      const text = Array.from(results.results)
        .slice(results.resultIndex)
        .filter((result) => result.isFinal)
        .map((result) => result[0].transcript)
        .join(" ")
        .trim();
      if (text)
        replaceDraft([input.value.trimEnd(), text].filter(Boolean).join(" "));
    });
    session.addEventListener("error", () => {
      if (recognition === session)
        report("Dictation could not start or was interrupted.");
    });
    session.addEventListener("end", () => {
      if (recognition === session) resetVoice(false);
    });
    try {
      session.start();
    } catch (error) {
      resetVoice();
      throw error;
    }
  }

  function resetVoice(abort = true) {
    const active = recognition;
    recognition = undefined;
    voiceGeneration++;
    if (abort) active?.abort();
    mic.setAttribute("aria-pressed", "false");
    mic.setAttribute("aria-label", "Dictate message");
  }

  mic.onclick = () => {
    if (recognition) {
      recognition.stop();
      return;
    }
    report("");
    void (
      nativeDictate ? nativeDictate(input.value) : dictateInBrowser()
    ).catch((error: unknown) =>
      report(error instanceof Error ? error.message : String(error)),
    );
  };

  return {
    setThread(next: ThreadSummary | undefined) {
      if (next?.id !== thread?.id) {
        selectedModel = "";
        selectedEffort = undefined;
        modelSelect.value = "";
        panel.hidePopover();
        resetVoice();
      }
      thread = next;
      syncEffort();
    },
    setEnabled(enabled: boolean) {
      picker.disabled = !enabled;
      mic.disabled = !enabled;
      if (!enabled) {
        if (panel.matches(":popover-open")) panel.hidePopover();
        if (recognition) resetVoice();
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
