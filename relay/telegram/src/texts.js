// What the relay says itself: to strangers, about pairing and about which Mac answers. Russian and Ukrainian speakers
// get Russian, everyone else English; the Macs' own screens come in the app's language.

const TEXTS = {
  en: {
    welcome: "This is the AI Hub Bar bot: a menu for your Mac in Telegram — limits, sessions, background tasks. Install AI Hub Bar ({site}), then press “Connect Telegram” in it.",
    badCode: "This link has expired. Press “Connect Telegram” in AI Hub Bar again.",
    noMac: "No Mac answers this chat right now. On the Mac: Settings → Modules → Telegram → “This Mac answers the bot”.",
    asleep: "💤 {mac} is offline — it will answer when it wakes up (commands older than 30 minutes are skipped).",
    macs: "Macs of this chat — the one marked ✅ answers:",
    confirmAdd: "Add the Mac “{mac}” to this chat? It would read everything you write here and answer it.\n\nPress “Add” only if you pressed “Connect Telegram” on that Mac yourself just now.",
    add: "✅ Add",
    dontAdd: "Don't add",
    added: "✅ “{mac}” is added and answers this chat now. /macs switches.",
    notAdded: "“{mac}” is not added.",
    description: "A menu for your Mac in Telegram: Claude limits, sessions, background tasks, tasks for Claude, alerts. Works with the AI Hub Bar app.",
    short: "Your Mac's AI work in Telegram — with AI Hub Bar.",
    commands: [
      { command: "menu", description: "Home: limits, sessions, background tasks" },
      { command: "run", description: "A task on another computer: /run Air project what to do" },
      { command: "journal", description: "What was done through AI Hub Bar: the latest «Journal» records (or /journal 30)" },
      { command: "macs", description: "Which Mac answers" },
      { command: "help", description: "Bot commands" },
    ],
  },
  ru: {
    welcome: "Это бот AI Hub Bar: меню вашего Мака в Telegram — лимиты, сессии, фоновые задачи. Установите AI Hub Bar ({site}) и нажмите в нём «Подключить Telegram».",
    badCode: "Ссылка устарела. Нажмите «Подключить Telegram» в AI Hub Bar ещё раз.",
    noMac: "Сейчас этому чату не отвечает ни один Мак. На Маке: Настройки → Модули → Telegram → «Этот Мак отвечает боту».",
    asleep: "💤 {mac} не на связи — ответит, когда проснётся (команды старше 30 минут пропускаются).",
    macs: "Маки этого чата — отвечает отмеченный ✅:",
    confirmAdd: "Добавить Мак «{mac}» в этот чат? Он будет читать всё, что вы здесь пишете, и отвечать.\n\nНажимайте «Добавить», только если сами сейчас нажали «Подключить Telegram» на этом Маке.",
    add: "✅ Добавить",
    dontAdd: "Не добавлять",
    added: "✅ «{mac}» добавлен и теперь отвечает этому чату. Переключить: /macs.",
    notAdded: "«{mac}» не добавлен.",
    description: "Меню вашего Мака в Telegram: лимиты Claude, сессии, фоновые задачи, задачи для Claude, уведомления. Работает с приложением AI Hub Bar.",
    short: "AI-работа вашего Мака в Telegram — с AI Hub Bar.",
    commands: [
      { command: "menu", description: "Главная: лимиты, сессии, фоновые задачи" },
      { command: "run", description: "Задача на другом компьютере: /run Air проект что сделать" },
      { command: "journal", description: "Что сделано через AI Hub Bar: последние записи «Журнала» (или /journal 30)" },
      { command: "macs", description: "Какой Мак отвечает" },
      { command: "help", description: "Команды бота" },
    ],
  },
};

export function language(code) {
  return ["ru", "uk", "be"].includes(String(code || "").slice(0, 2)) ? "ru" : "en";
}

export function text(code, key, values = {}) {
  const value = TEXTS[language(code)][key];
  return typeof value === "string" ? value.replace(/\{(\w+)\}/g, (_, name) => values[name] ?? "") : value;
}
