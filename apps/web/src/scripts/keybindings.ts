const isEditableTarget = (target: EventTarget | null): boolean =>
  target instanceof Element &&
  target.closest("input, textarea, select, [contenteditable]") !== null;

const selectOpenCodePreview = (): boolean => {
  const dialog = document.querySelector<HTMLDialogElement>(".assignment-file-dialog[open]");
  const code = dialog?.querySelector("pre code");
  if (!(dialog instanceof HTMLDialogElement) || !(code instanceof HTMLElement)) return false;

  const selection = window.getSelection();
  if (!selection) return false;

  const range = document.createRange();
  range.selectNodeContents(code);
  selection.removeAllRanges();
  selection.addRange(range);
  return true;
};

const handleKeydown = (event: KeyboardEvent) => {
  if (
    event.key.toLowerCase() !== "a" ||
    (!event.ctrlKey && !event.metaKey) ||
    event.altKey ||
    event.shiftKey ||
    isEditableTarget(event.target)
  ) {
    return;
  }

  if (selectOpenCodePreview()) event.preventDefault();
};

document.addEventListener("keydown", handleKeydown);
