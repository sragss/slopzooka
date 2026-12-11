import type {
  ThreadQuestion,
  ThreadQuestionAnswer,
  ThreadQuestionRequest,
  ThreadTurn,
} from "../../../packages/protocol/src/threads.js";
import { entries, object, string } from "./codex-connection.js";

const replyTag = "send_user_message_question_reply";
const answerLimit = 1_000;
const questionLimit = 8;

export function asyncQuestions(
  itemID: string,
  value: unknown,
): ThreadQuestion[] {
  return entries(value)
    .slice(0, questionLimit)
    .flatMap((question, index) => {
      const title = string(question.title).trim().slice(0, 600);
      if (!title) return [];
      const options = (Array.isArray(question.options) ? question.options : [])
        .slice(0, 8)
        .map((option) => string(option).trim().slice(0, 200))
        .filter(Boolean)
        .map((label) => ({ label }));
      return [
        {
          id: JSON.stringify(["request_user_input_async", itemID, index]),
          title,
          options,
          allowOther: true,
        },
      ];
    });
}

export function blockingQuestions(value: unknown): ThreadQuestion[] {
  const rows = entries(value);
  if (rows.length > questionLimit) return [];
  const ids = new Set<string>();
  const result: ThreadQuestion[] = [];
  for (const row of rows) {
    const id = string(row.id);
    const title = string(row.question).trim().slice(0, 600);
    if (!id || id.length > 160 || !title || ids.has(id)) return [];
    ids.add(id);
    const options = entries(row.options)
      .slice(0, 8)
      .flatMap((option) => {
        const label = string(option.label);
        if (!label || label.length > 200) return [];
        return [
          { label, description: string(option.description).slice(0, 300) },
        ];
      });
    result.push({
      id,
      title,
      header: string(row.header).slice(0, 60),
      options,
      allowOther: row.isOther === true || options.length === 0,
      ...(row.isSecret === true ? { secret: true } : {}),
    });
  }
  return result;
}

export function questionReply(
  text: string,
): { text: string; ids: string[] } | undefined {
  const payload = text.trim();
  const open = `<${replyTag}>`;
  const close = `</${replyTag}>`;
  if (
    payload.length > 24_000 ||
    !payload.startsWith(open) ||
    !payload.endsWith(close)
  )
    return;
  try {
    const rows = entries(JSON.parse(payload.slice(open.length, -close.length)));
    if (!rows.length || rows.length > questionLimit) return;
    const ids: string[] = [];
    for (const row of rows) {
      const id = string(row.questionItemId);
      if (
        !id ||
        id.length > 512 ||
        typeof row.question !== "string" ||
        typeof row.answer !== "string"
      )
        return;
      const identity: unknown = JSON.parse(id);
      if (
        !Array.isArray(identity) ||
        identity.length !== 3 ||
        identity[0] !== "request_user_input_async" ||
        typeof identity[1] !== "string" ||
        !identity[1] ||
        !Number.isInteger(identity[2]) ||
        identity[2] < 0 ||
        identity[2] >= questionLimit
      )
        return;
      ids.push(id);
    }
    return {
      ids,
      text: rows.map((row) => string(row.answer) || "Skipped").join("\n"),
    };
  } catch {
    return;
  }
}

export function pendingAsyncQuestions(
  turns: ThreadTurn[],
  answered = new Set<string>(),
): ThreadQuestionRequest[] {
  const resolved = new Set(answered);
  for (const turn of turns)
    for (const item of turn.items)
      for (const id of item.answeredQuestionIds ?? []) resolved.add(id);
  return turns.flatMap((turn) =>
    turn.items.flatMap((item) => {
      const questions = item.questions?.filter(
        (question) => !resolved.has(question.id),
      );
      return questions?.length ? [{ id: item.id, questions }] : [];
    }),
  );
}

export function validAnswers(value: unknown): value is ThreadQuestionAnswer[] {
  return (
    Array.isArray(value) &&
    value.length <= questionLimit &&
    value.every((row: unknown) => {
      const answer = object(row);
      return (
        typeof answer.id === "string" &&
        answer.id.length > 0 &&
        answer.id.length <= 512 &&
        typeof answer.answer === "string" &&
        answer.answer.length <= answerLimit
      );
    })
  );
}

export function encodeAsyncReply(
  questions: ThreadQuestion[],
  answers: Map<string, string>,
): string {
  const payload = questions.map((question) => ({
    questionItemId: question.id,
    question: question.title,
    answer: answers.get(question.id) ?? "",
  }));
  return `<${replyTag}>\n${JSON.stringify(payload).replaceAll("<", "\\u003c")}\n</${replyTag}>`;
}
