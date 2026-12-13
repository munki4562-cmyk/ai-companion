// 창이 앞으로 오면 채팅 입력칸에 커서를 둔다.
// 이미 다른 입력칸(검색창, 수정 중인 메시지 등)에 커서가 있으면 건드리지 않는다.

const SELECTORS = [
  "#prompt-textarea", // ChatGPT
  'div.ProseMirror[contenteditable="true"]', // Claude
  'rich-textarea [contenteditable="true"]', // Gemini
  '[contenteditable="true"]', // 예비: 화면에 보이는 입력 영역
  "textarea",
];

function isVisible(el) {
  const r = el.getBoundingClientRect();
  const st = getComputedStyle(el);
  return r.width > 0 && r.height > 0 && st.visibility !== "hidden" && st.display !== "none";
}

function findInput() {
  for (const sel of SELECTORS) {
    const els = [...document.querySelectorAll(sel)].filter(isVisible);
    if (els.length) {
      // 여러 개면 화면에서 가장 아래쪽(채팅 입력칸 위치)을 고른다
      return els.sort((a, b) => b.getBoundingClientRect().bottom - a.getBoundingClientRect().bottom)[0];
    }
  }
  return null;
}

function isEditable(el) {
  return !!el && (el.isContentEditable || el.tagName === "TEXTAREA" || el.tagName === "INPUT");
}

function focusInput() {
  if (isEditable(document.activeElement)) return;
  const el = findInput();
  if (!el) return;
  el.focus();
  if (el.isContentEditable) {
    // 커서를 글 끝으로
    const range = document.createRange();
    range.selectNodeContents(el);
    range.collapse(false);
    const sel = window.getSelection();
    sel.removeAllRanges();
    sel.addRange(range);
  } else if (typeof el.value === "string") {
    el.selectionStart = el.selectionEnd = el.value.length;
  }
}

function later() {
  setTimeout(focusInput, 60);
}

window.addEventListener("focus", later);
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") later();
});
later();
