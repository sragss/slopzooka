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

export function bindThreadDictation({
  input,
  mic,
  nativeDictate,
  report,
  questionID,
}: {
  input: HTMLTextAreaElement;
  mic: HTMLButtonElement;
  nativeDictate?: (draft: string) => Promise<unknown>;
  report: (message: string) => void;
  questionID?: string;
}) {
  const idleLabel = mic.getAttribute("aria-label") ?? "Dictate message";
  let recognition: LocalRecognition | undefined;
  let voiceGeneration = 0;
  const replaceDraft = (text: string) => {
    input.value = text.slice(0, input.maxLength);
    input.dispatchEvent(new Event("input"));
    input.focus();
  };
  const onDictation = (event: Event) => {
    const detail: unknown = (event as CustomEvent<unknown>).detail;
    if (!nativeDictate) return;
    if (!questionID && typeof detail === "string") replaceDraft(detail);
    if (
      questionID &&
      detail &&
      typeof detail === "object" &&
      "questionId" in detail &&
      detail.questionId === questionID &&
      "text" in detail &&
      typeof detail.text === "string"
    )
      replaceDraft(detail.text);
  };
  window.addEventListener("slz-thread-dictation", onDictation);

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
    mic.setAttribute("aria-label", idleLabel);
  }

  mic.onclick = () => {
    if (mic.disabled) return;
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
    reset: resetVoice,
    setEnabled(enabled: boolean) {
      mic.disabled = !enabled;
      if (!enabled && recognition) resetVoice();
    },
    dispose() {
      resetVoice();
      window.removeEventListener("slz-thread-dictation", onDictation);
      mic.onclick = null;
    },
  };
}
