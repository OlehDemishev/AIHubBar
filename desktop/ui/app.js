// Shared by the panel and the settings window: texts in the interface language, calls into the Rust side.
// Texts are keyed by the Mac app's Russian source text (docs/specs/SPEC-windows.md §2); `data-t` marks an element whose
// text is one such key, `data-t-title` its hover hint, `data-t-placeholder` an input's placeholder.

// A page shown inside «Пульт» (`main.html`) is a frame: Tauri puts its bridge into the window's own page only, so the
// frame uses that one, and the main window's colours.
const framed = window.parent !== window;
if (framed) {
  window.__TAURI__ ??= window.parent.__TAURI__;
  document.head.append(Object.assign(document.createElement("link"), { rel: "stylesheet", href: "tokens.css" }));
  document.documentElement.classList.add("framed");
}

const invoke = window.__TAURI__.core.invoke;

let strings = {};

export function t(key, ...args) {
  let text = strings[key] || key;
  let next = 0;
  // `%%` is a percent sign, as in the Mac's catalog.
  return text.replace(/%%|%(?:(\d+)\$)?(@|lld|ld|d)/g, (match, position) => {
    if (match === "%%") return "%";
    const index = position ? Number(position) - 1 : next++;
    return args[index] ?? "";
  });
}

export async function loadTexts() {
  const ui = await invoke("ui_texts");
  strings = ui.strings;
  document.documentElement.lang = ui.lang;
  document.documentElement.dir = ui.rtl ? "rtl" : "ltr";
  // «Размер текста»: the whole page, as the Mac scales its panel's fonts.
  // A frame is scaled with the page around it.
  if (!framed) document.documentElement.style.zoom = ui.textScale ?? 1;
  // «Плотность строк»: the panel's own spacing reads it; other windows have none of those rules.
  document.documentElement.style.setProperty("--density", ui.density ?? 1);
  for (const element of document.querySelectorAll("[data-t]")) element.textContent = t(element.dataset.t);
  for (const element of document.querySelectorAll("[data-t-title]")) element.title = t(element.dataset.tTitle);
  for (const element of document.querySelectorAll("[data-t-placeholder]")) element.placeholder = t(element.dataset.tPlaceholder);
  return ui;
}

export { invoke };

function element(tag, className, text) {
  const item = document.createElement(tag);
  if (className) item.className = className;
  if (text !== undefined) item.textContent = text;
  return item;
}

// A question with options the agent asks (`AskUserQuestion` / Codex's `requestUserInput` in a session AI Hub Bar runs),
// as the Mac's QuestionCard: an option per question, several where the question allows it, or the person's own words —
// then «Ответить». «Отклонить» tells the agent the person chose not to answer. Shown in the panel and in «Переписка».
export function buildQuestionCard(view, machine = null) {
  const box = element("div", "request question-card");
  box.title = view.title;
  const chosen = view.questions.map(() => new Set());
  const own = view.questions.map(() => "");
  const answers = () => {
    const list = view.questions.map((question, index) => {
      const typed = own[index].trim();
      const answer = typed || question.options.filter((_, option) => chosen[index].has(option)).map((o) => o.label).join(", ");
      return answer ? [...answer].slice(0, 1000).join("") : null;
    });
    return list.includes(null) ? null : list;
  };
  const send = element("button", "allow", t("Ответить"));
  const decline = element("button", "deny", t("Отклонить"));
  decline.title = t("Не отвечать: агент продолжит без ответа или спросит текстом");
  const updates = [];
  const update = () => { updates.forEach((u) => u()); send.disabled = answers() === null; };
  view.questions.forEach((question, index) => {
    const part = element("div", "question");
    if (question.header) part.append(element("div", "secondary question-header", question.header.toUpperCase()));
    part.append(element("div", "question-text", question.question));
    if (question.multi) part.append(element("div", "secondary question-hint", t("Можно выбрать несколько")));
    const buttons = question.options.map((option, number) => {
      const button = element("button", "option");
      const mark = element("span", "mark");
      mark.setAttribute("aria-hidden", "true");
      const words = element("span", "words");
      words.append(element("span", "label", option.label));
      if (option.description) words.append(element("span", "secondary description", option.description));
      button.append(mark, words);
      button.onclick = () => {
        const picked = chosen[index];
        if (question.multi) { if (picked.has(number)) picked.delete(number); else picked.add(number); }
        else { const on = picked.has(number); picked.clear(); if (!on) picked.add(number); }
        own[index] = "";
        field.value = "";
        update();
      };
      part.append(button);
      return button;
    });
    const field = element("textarea", "own");
    field.rows = 1;
    field.placeholder = t("Свой ответ");
    field.hidden = true;
    field.oninput = () => { own[index] = field.value; update(); };
    const write = element("button", "link own-open", t("Свой ответ…"));
    write.onclick = () => { write.hidden = true; field.hidden = false; field.focus(); };
    part.append(write, field);
    updates.push(() => {
      const typed = own[index].trim() !== "";
      buttons.forEach((button, number) => {
        const on = chosen[index].has(number);
        button.classList.toggle("on", on);
        button.classList.toggle("dimmed", typed);
        button.setAttribute("aria-pressed", String(on));
        button.querySelector(".mark").textContent = question.multi ? (on ? "☑" : "☐") : (on ? "◉" : "○");
      });
    });
    box.append(part);
  });
  const error = element("p", "error");
  error.hidden = true;
  const row = element("div", "question-buttons");
  row.append(decline, send);
  box.append(row, error);
  const act = async (call) => {
    send.disabled = decline.disabled = true;
    try { await call(); } catch (problem) {
      error.textContent = String(problem);
      error.hidden = false;
      decline.disabled = false;
      update();
    }
  };
  send.onclick = () => { const list = answers(); if (list) act(() => invoke("answer_request", { id: view.id, answers: list, machine })); };
  decline.onclick = () => act(() => invoke("decide_request", { id: view.id, allow: false, machine }));
  update();
  return box;
}

// A permission an agent asks for: what it wants to do and «Разрешить» / «Отклонить», the same for every agent, in the
// panel and in «Переписка». The agent's own dialog is on screen too; the first answer applies. `machine` — a request on
// another computer.
export function buildPermissionCard(view, machine = null) {
  const box = element("div", "request");
  box.title = `${view.title}: ${view.text}`;
  const error = element("p", "error");
  error.hidden = true;
  const button = (className, title, allow) => {
    const node = element("button", className, title);
    node.onclick = async () => {
      buttons.forEach((b) => (b.disabled = true));
      try {
        await invoke("decide_request", { id: view.id, allow, machine });
      } catch (problem) {
        error.textContent = String(problem);
        error.hidden = false;
        buttons.forEach((b) => (b.disabled = false));
      }
    };
    return node;
  };
  const buttons = [button("allow", t("Разрешить"), true), button("deny", t("Отклонить"), false)];
  box.append(element("span", "secondary text", view.text), ...buttons, error);
  return box;
}
