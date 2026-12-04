import {
  maxThreadImageBytes,
  maxThreadImages,
} from "../../../packages/protocol/src/threads.js";

export type DraftImage = { file: File; url: string };

export function threadDraftImages(
  form: HTMLFormElement,
  changed: () => void,
  report: (message: string) => void,
) {
  const input = form.querySelector<HTMLInputElement>("#image-picker")!;
  const button = form.querySelector<HTMLButtonElement>("#add-image")!;
  const strip = form.querySelector<HTMLElement>("#draft-images")!;
  const drafts = new Map<DraftImage, HTMLButtonElement>();
  let allowed = false;
  let editing = false;

  function refresh() {
    strip.hidden = drafts.size === 0;
    button.disabled = !allowed || !editing || drafts.size >= maxThreadImages;
    for (const remove of drafts.values()) remove.disabled = !editing;
  }

  function add(files: ArrayLike<File>) {
    if (!allowed || !editing) return;
    let error = "";
    for (const file of Array.from(files)) {
      if (!/^(image\/(png|jpeg|gif|webp))$/.test(file.type)) {
        error = "Choose a PNG, JPEG, GIF, or WebP image.";
        continue;
      }
      if (file.size > maxThreadImageBytes || file.size === 0) {
        error = "Choose an image up to 5 MB.";
        continue;
      }
      if (drafts.size >= maxThreadImages) {
        error = "Attach up to four images per message.";
        break;
      }

      const draft = { file, url: URL.createObjectURL(file) };
      const tile = document.createElement("div");
      tile.className = "draft-image";
      tile.tabIndex = 0;
      tile.setAttribute("aria-label", file.name || "Pasted image");
      tile.addEventListener("pointerup", (event) => {
        if (event.pointerType === "touch") tile.toggleAttribute("data-reveal");
      });
      const image = document.createElement("img");
      image.src = draft.url;
      image.alt = file.name || "Pasted image";
      const remove = document.createElement("button");
      remove.type = "button";
      remove.className = "remove-draft-image";
      remove.textContent = "×";
      remove.setAttribute("aria-label", `Remove ${image.alt}`);
      remove.onclick = () => {
        const next = tile.nextElementSibling ?? tile.previousElementSibling;
        removeDraft(draft);
        refresh();
        (next instanceof HTMLElement ? next : button).focus();
        changed();
      };
      tile.append(image, remove);
      drafts.set(draft, remove);
      strip.append(tile);
    }
    report(error);
    refresh();
    changed();
  }

  function removeDraft(draft: DraftImage) {
    const remove = drafts.get(draft);
    if (!remove) return;
    remove.parentElement?.remove();
    URL.revokeObjectURL(draft.url);
    drafts.delete(draft);
  }

  button.onclick = () => input.click();
  input.onchange = () => {
    add(input.files ?? []);
    input.value = "";
  };
  form.addEventListener("paste", (event) => {
    if (!allowed || !editing || !event.clipboardData?.files.length) return;
    event.preventDefault();
    add(event.clipboardData.files);
  });
  form.addEventListener("dragover", (event) => {
    if (allowed && editing && event.dataTransfer?.types.includes("Files"))
      event.preventDefault();
  });
  form.addEventListener("drop", (event) => {
    if (!allowed || !editing || !event.dataTransfer?.files.length) return;
    event.preventDefault();
    add(event.dataTransfer.files);
  });
  return {
    setEnabled(canAttach: boolean, canEdit: boolean) {
      allowed = canAttach;
      editing = canEdit;
      refresh();
    },
    list() {
      return [...drafts.keys()];
    },
    remove(images: Iterable<DraftImage>) {
      for (const image of images) removeDraft(image);
      refresh();
    },
  };
}

export async function imageBase64(file: File): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(new Error("Could not read the image."));
    reader.onload = () => resolve(String(reader.result).split(",", 2)[1] ?? "");
    reader.readAsDataURL(file);
  });
}
