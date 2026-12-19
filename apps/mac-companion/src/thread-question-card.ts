import type {
  ThreadQuestionAnswer,
  ThreadQuestionRequest,
} from "../../../packages/protocol/src/threads.js";

type BindDictation = (
  input: HTMLTextAreaElement,
  button: HTMLButtonElement,
  questionID: string,
) => (() => void) | undefined;
type Submit = (id: string, answers: ThreadQuestionAnswer[]) => Promise<void>;

export function threadQuestionCard(
  container: HTMLElement,
  bindDictation: BindDictation,
) {
  let request: ThreadQuestionRequest | undefined;
  let index = 0;
  let enabled = false;
  let advanceOnChoice = false;
  let sending = false;
  let submit: Submit | undefined;
  let disposeVoice: (() => void) | undefined;
  const answers = new Map<string, string>();
  const submitted = new Set<string>();
  let syncEnabled = () => {};

  function draw() {
    disposeVoice?.();
    disposeVoice = undefined;
    container.replaceChildren();
    const group = request;
    const question = group?.questions[index];
    if (!group || !question) {
      syncEnabled = () => {};
      return;
    }
    const card = document.createElement("form");
    card.className = "thread-question";
    card.setAttribute("aria-label", "Question");

    const header = document.createElement("div");
    header.className = "question-heading";
    const heading = document.createElement("span");
    heading.textContent = question.header || "Question";
    if (group.questions.length > 1)
      heading.textContent += ` · ${index + 1} of ${group.questions.length}`;
    const close = button("×", "Skip remaining questions");
    header.append(heading, close);

    const title = document.createElement("p");
    title.className = "question-title";
    title.textContent = question.title;
    const options = document.createElement("div");
    options.className = "question-options";
    let selected = "";
    const choices = question.options.map((option, i) => {
      const choice = button("");
      choice.className = "question-option";
      choice.setAttribute("aria-pressed", "false");
      const number = document.createElement("span");
      number.className = "question-number";
      number.textContent = String(i + 1);
      const words = document.createElement("span");
      words.textContent = option.label;
      if (option.description) {
        const description = document.createElement("small");
        description.textContent = option.description;
        words.append(description);
      }
      choice.append(number, words);
      choice.onclick = () => {
        if (
          !enabled ||
          sending ||
          request !== group ||
          group.questions[index] !== question
        )
          return;
        selected = option.label;
        input.value = "";
        if (advanceOnChoice) {
          secret.value = "";
          void advance(selected);
        } else syncEnabled();
      };
      return choice;
    });
    options.append(...choices);

    const footer = document.createElement("div");
    footer.className = "question-footer";
    const input = document.createElement("textarea");
    input.rows = 1;
    input.maxLength = 1_000;
    input.placeholder = question.options.length
      ? "Or write your own response"
      : "Write a response";
    input.setAttribute("aria-label", "Your response");
    input.hidden = !question.allowOther || !!question.secret;
    const secret = document.createElement("input");
    secret.type = "password";
    secret.hidden = !question.secret || !question.allowOther;
    secret.maxLength = 1_000;
    secret.placeholder = "Write a private response";
    secret.setAttribute("aria-label", "Your response");
    const mic = button("", "Dictate response");
    mic.className = "question-mic";
    const composerMic = document.querySelector("#dictate svg");
    if (composerMic) mic.append(composerMic.cloneNode(true));
    if (!input.hidden) disposeVoice = bindDictation(input, mic, question.id);
    mic.hidden = !disposeVoice;
    const skip = button("Skip");
    const send = button(index + 1 === group.questions.length ? "Send" : "Next");
    send.type = "submit";
    send.className = "question-send";
    const error = document.createElement("p");
    error.className = "notice";
    error.setAttribute("role", "status");
    error.hidden = true;
    footer.append(input, secret, mic, skip, send);
    card.append(header, title, options, footer, error);
    container.append(card);

    const response = () =>
      (question.secret ? secret.value : input.value).trim() || selected;
    syncEnabled = () => {
      const locked = !enabled || sending;
      close.disabled =
        skip.disabled =
        input.disabled =
        secret.disabled =
        mic.disabled =
          locked;
      send.disabled = locked || !response();
      choices.forEach((choice, i) => {
        choice.disabled = locked;
        choice.setAttribute(
          "aria-pressed",
          String(question.options[i]?.label === selected),
        );
      });
    };
    const edited = () => {
      selected = "";
      syncEnabled();
    };
    input.oninput = secret.oninput = edited;

    const advance = async (answer: string, finish = false) => {
      if (!enabled || sending || !submit) return;
      answers.set(question.id, answer);
      if (!finish && index + 1 < group.questions.length) {
        index++;
        draw();
        return;
      }
      sending = true;
      syncEnabled();
      error.hidden = true;
      try {
        await submit(
          group.id,
          [...answers].map(([id, value]) => ({ id, answer: value })),
        );
        if (request !== group) return;
        submitted.add(group.id);
        request = undefined;
        draw();
      } catch (reason) {
        if (request !== group) return;
        error.textContent =
          reason instanceof Error
            ? reason.message
            : "Could not send your answer.";
        error.hidden = false;
      } finally {
        if (request === group) {
          sending = false;
          syncEnabled();
        }
      }
    };
    card.onsubmit = (event) => {
      event.preventDefault();
      if (!send.disabled) void advance(response());
    };
    skip.onclick = () => void advance("");
    close.onclick = () => void advance("", true);
    syncEnabled();
  }

  return {
    update(
      requests: ThreadQuestionRequest[],
      options: { canAnswer: boolean; advanceOnChoice: boolean },
      send: Submit,
    ) {
      submit = send;
      enabled = options.canAnswer;
      advanceOnChoice = options.advanceOnChoice;
      const next = requests.find((entry) => !submitted.has(entry.id));
      if (next?.id !== request?.id) {
        request = next;
        answers.clear();
        index = 0;
        sending = false;
        draw();
      } else syncEnabled();
    },
    reset() {
      request = undefined;
      submitted.clear();
      answers.clear();
      draw();
    },
  };
}

function button(text: string, label?: string): HTMLButtonElement {
  const node = document.createElement("button");
  node.type = "button";
  node.textContent = text;
  if (label) node.setAttribute("aria-label", label);
  return node;
}
