import SwiftUI

/// The «Справка» window's topics (docs/specs/SPEC-help.md): what each part of AI Hub Bar does, how to set it up, and where.
/// Texts that were already in the old help and are still true keep their wording, so their translations stay.
enum HelpTopic: String, CaseIterable, Identifiable, Sendable {
    case start, menuBar, panel, modules
    case limits, sessions, computers, services
    case projects, calendar
    case notch, companion, layout, utilities
    case alerts, commandLine

    var id: String { rawValue }

    /// The sidebar sections, in order; only the topics shown.
    static let groups: [(title: String, topics: [HelpTopic])] = [
        (String(localized: "Основы"), [.start, .menuBar, .panel, .modules]),
        ("AI", [.limits, .sessions, .computers, .services]),
        (String(localized: "Работа"), [.projects, .calendar]),
        ("Mac", [.notch, .companion, .layout, .utilities]),
        (String(localized: "Ещё"), [.alerts, .commandLine]),
    ].map { ($0.0, $0.1.filter(\.isShown)) }

    /// «Раскладка» and «Утилиты Mac» go with what is not AI (`Availability.macTools`), quick commands included.
    var isShown: Bool { (self != .layout && self != .utilities) || Availability.macTools }

    static var shown: [HelpTopic] { allCases.filter(\.isShown) }

    var title: String {
        switch self {
        case .start: String(localized: "Начало")
        case .menuBar: String(localized: "Строка меню")
        case .panel: String(localized: "Панель")
        case .modules: String(localized: "Модули и профили")
        case .limits: ModuleKind.limits.title
        case .sessions: ModuleKind.sessions.title
        case .computers: String(localized: "Другие компьютеры")
        case .services: String(localized: "Сервисы AI")
        case .projects: String(localized: "Проекты")
        case .calendar: String(localized: "Ближайшее и календарь")
        case .notch: ModuleKind.notch.title
        case .companion: ModuleKind.companion.title
        case .layout: ModuleKind.layout.title
        case .utilities: String(localized: "Утилиты Mac")
        case .alerts: String(localized: "Уведомления и Telegram")
        case .commandLine: String(localized: "Для скриптов")
        }
    }

    var symbol: String {
        switch self {
        case .start: "sparkles"
        case .menuBar: "menubar.rectangle"
        case .panel: "rectangle.stack"
        case .modules: "square.grid.2x2"
        case .limits: ModuleKind.limits.symbol
        case .sessions: ModuleKind.sessions.symbol
        case .computers: "desktopcomputer"
        case .services: "cpu"
        case .projects: "folder"
        case .calendar: "calendar"
        case .notch: ModuleKind.notch.symbol
        case .companion: ModuleKind.companion.symbol
        case .layout: ModuleKind.layout.symbol
        case .utilities: "wrench.and.screwdriver"
        case .alerts: "bell.badge"
        case .commandLine: "chevron.left.forwardslash.chevron.right"
        }
    }

    var tint: Color {
        switch self {
        case .start, .menuBar, .panel, .modules: .activity
        case .limits, .sessions, .computers, .services: ModuleGroup.ai.tint
        case .projects, .calendar: ModuleGroup.work.tint
        case .notch, .companion, .layout, .utilities: ModuleGroup.mac.tint
        case .alerts, .commandLine: .gray
        }
    }

    var isBeta: Bool { self == .computers }

    /// One or two sentences under the title.
    var summary: String {
        switch self {
        case .start: String(localized: "AI Hub Bar держит под рукой лимиты AI, сессии агентов и ваши проекты — в строке меню Mac, в один клик.")
        case .menuBar: String(localized: "Значок и числа рядом с часами: лимиты, ждущие ответа сессии, проблемы проектов — всё, что вы туда поставите.")
        case .panel: String(localized: "Панель открывается по клику на ✦: блоки модулей текущего профиля сверху вниз и поиск.")
        case .modules: String(localized: "Модуль — одна возможность AI Hub Bar. Профиль решает, какие модули видны в панели и в каком порядке.")
        case .limits: String(localized: "Сколько осталось от 5-часовой сессии и недели подписки Claude — и от лимитов других AI.")
        case .sessions: String(localized: "Сессии Claude Code, Codex и Antigravity на этом Mac: что делают, кто ждёт ответа, фоновые задачи и очередь.")
        case .computers: String(localized: "Другой Mac или сервер по SSH: его сессии рядом с вашими, а задачи можно отправить туда — он работает, этот Mac свободен.")
        case .services: String(localized: "Агенты и модели, которые AI Hub Bar находит и запускает: Claude Code, Codex, Gemini, Copilot, Cursor и модели по API.")
        case .projects: String(localized: "Проекты профиля: git-репозитории или папки с работой — состояние, PR, этапы и команды для AI.")
        case .calendar: String(localized: "Дедлайны и публикации из карточек проектов и контент-плана — на неделю вперёд и в окне «Календарь».")
        case .notch: ModuleKind.notch.summary
        case .companion: ModuleKind.companion.summary
        case .layout: ModuleKind.layout.summary
        case .utilities: String(localized: "Ресурсы Mac, «Не спать», быстрые переключатели, история буфера, заметки и свои команды — каждое включается отдельно.")
        case .alerts: String(localized: "Что приходит уведомлением macOS и в Telegram, и как часто.")
        case .commandLine: String(localized: "AI Hub Bar отвечает и из Терминала — для скриптов и автоматизаций.")
        }
    }

    /// «Как начать»: numbered steps.
    var steps: [String] {
        switch self {
        case .start:
            [String(localized: "Нажмите ✦ в строке меню — откроется панель."),
             String(localized: "Создайте профиль: Настройки → «Профили» → «+» → «Помощник…»."),
             String(localized: "На странице «Что показывать» оставьте только нужное — остальное выключится вместе с фоновой работой."),
             String(localized: "Там же, в «Строке меню», соберите, что видно рядом со значком.")]
        case .menuBar:
            [String(localized: "Откройте Настройки → «Что показывать» → «Строка меню»."),
             String(localized: "Кликните элемент в «Порядке» — появятся его настройки: число, кольцо или полоска, порог."),
             String(localized: "Перетащите разделитель на элемент — он встанет сразу после него. Без мыши — «Левее» и «Правее».")]
        case .panel:
            [String(localized: "Откройте Настройки → «Что показывать»."),
             String(localized: "Перетащите блок на другой или нажмите ⌃ / ⌄."),
             String(localized: "Справа видно, как панель выглядит сейчас.")]
        case .modules:
            [String(localized: "Настройки → «Что показывать»: у каждого модуля два выключателя — блок в панели и элементы в строке меню. «Готовый набор» включает сразу несколько модулей."),
             String(localized: "Клик по названию модуля — его страница: выключатель и все его настройки.")]
        case .limits:
            [String(localized: "Пороги уведомлений — на странице «Лимиты AI»."),
             String(localized: "Другие AI подключаются в «Сервисы AI»: вход в их CLI или ключ API.")]
        case .sessions:
            [String(localized: "Включите отслеживание на странице «Сессии агентов»."),
             String(localized: "Отвечайте на запросы разрешений прямо из уведомления или строки сессии.")]
        case .computers:
            [String(localized: "На том Mac включите «Удалённый вход»: Системные настройки → «Основные» → «Общий доступ»."),
             String(localized: "Здесь: Настройки → «Сессии агентов» → «Добавить компьютер…» — мастер найдёт его в сети и подключит."),
             String(localized: "Для фоновых задач там нажмите «Разрешить фоновые задачи…» и вставьте токен, который покажет Claude."),
             String(localized: "Задачу туда — из «Быстрого запроса» («Где выполнить»), окна «Компьютеры» или из чата Claude через MCP.")]
        case .services:
            [String(localized: "Настройки → «Сервисы AI»: зелёная точка — сервис найден или настроен.")]
        case .projects:
            [String(localized: "Настройки → «Профили» → профиль → «Источник»: папка с проектами.")]
        case .calendar:
            [String(localized: "Включите календарь в профиле — или кнопкой «Включить в профиле» в строке «Ближайшее» на странице «Что показывать».")]
        case .notch:
            [String(localized: "Включите «Остров у чёлки» на его странице в Настройках.")]
        case .companion:
            [String(localized: "Включите «Компаньон» на странице «Что показывать»."),
             String(localized: "Нажмите на фигурку и напишите вопрос — или позовите по имени и спросите голосом."),
             String(localized: "Правый клик по фигурке — персонаж, поведение и настройки.")]
        case .layout:
            [String(localized: "Включите «Раскладку» на странице «Что показывать».")]
        case .utilities, .alerts, .commandLine:
            []
        }
    }

    /// What the topic explains, in groups.
    var sections: [HelpSection] {
        switch self {
        case .companion:
            // SPEC-companion-acts: what it does when asked, and what it never does.
            [HelpSection(facts: [
                HelpFact(String(localized: "Настроение"), String(localized: "Показывает, что происходит: зовёт на запрос разрешения, ждёт вместе с сессией, работает, радуется, когда готово.")),
                HelpFact(String(localized: "Разговор"), String(localized: "Отвечает на любой вопрос — текстом в пузыре или голосом. Отвечает Claude Code или сервис из «Сервисы AI».")),
                HelpFact(String(localized: "Команды голосом и текстом"), String(localized: "«Открой лимиты», «запусти тесты в проекте», «останови все задачи», «включи профиль». Окна открывает сразу; перед задачей, остановкой и сменой профиля спрашивает и ждёт «да».")),
                HelpFact(String(localized: "Поиск в интернете"), String(localized: "Погоду, новости и цены ищет поиском того сервиса, который отвечает, и называет сайты.")),
                HelpFact(String(localized: "Память компаньона"), String(localized: "«Запомни, что релизы по вторникам» — хранит это файлом на вашем Mac. «Что ты помнишь?» перечислит, «забудь…» уберёт после «да».")),
                HelpFact(String(localized: "Сообщение в сессию"), String(localized: "«Продолжи сессию Cantero: добавь тесты» — после «да» пишет в сессию, которую ведёт AI Hub Bar, или продолжает законченную. В сессию, открытую в терминале, не пишет.")),
                HelpFact(String(localized: "Что осталось"), String(localized: "«Что осталось?» — перечислит запросы разрешения, сессии, которые ждут и работают, фоновые задачи и очередь.")),
                HelpFact(String(localized: "Пока вас не было"), String(localized: "Вернулись через полчаса или больше — показывает, что закончилось, что ждёт и какой лимит сбросился.")),
                HelpFact(String(localized: "Чтение вслух"), String(localized: "Выделенный текст через меню «Службы», текст или файл, перетащенный на фигурку, или «прочитай, что в буфере». Файл — текст, PDF, Word, Pages (то, что в его предпросмотре), скан или фото страницы. Длинный текст платным голосом — только после «Читать». Esc — остановить.")),
            ]),
             HelpSection(title: String(localized: "Экран и дом"), facts: [
                HelpFact(String(localized: "Mac по просьбе"), Availability.macTools
                         ? String(localized: "«Включи тёмную тему», «заблокируй экран», «погаси экран», «не засыпай час», «начни сессию в проекте» — после вашего «да». «Открой проект в Finder» или «в терминале» — сразу. Корзину и диски голосом не трогает.")
                         : String(localized: "«Начни сессию в проекте» — после вашего «да». «Открой проект в Finder» или «в терминале» — сразу.")),
                HelpFact(String(localized: "Напоминания"), String(localized: "«Напомни через 20 минут проверить деплой» — скажет в это время, а если вас нет у Mac, то когда вернётесь. «Что осталось?» перечислит их, «убери напоминания» уберёт после «да». Ещё: «повтори», «говори быстрее» или «медленнее».")),
                HelpFact(String(localized: "Смотрит на экран, когда просят"), String(localized: "«Посмотри на экран», «что это за ошибка?» — делает один снимок переднего окна и отвечает по нему. Нужно разрешение macOS «Запись экрана». Снимок не сохраняется.")),
                HelpFact(String(localized: "Что не снимает"), String(localized: "Окна менеджеров паролей и частные окна браузера; ничего — при заблокированном экране и во время звонка.")),
                HelpFact(String(localized: "Быстрые команды"), String(localized: "«Запусти команду „Вечер“» — запускает вашу команду с таким названием из приложения «Команды», после «да».")),
                HelpFact(String(localized: "Умный дом"), String(localized: "Добавьте сцену или устройство из приложения «Дом» в быструю команду — и просите по её названию. Если команда заканчивается текстом (горит ли свет, температура), компаньон его покажет.")),
             ]),
             HelpSection(title: String(localized: "Чего не делает"), facts: [
                HelpFact(String(localized: "Запросы агентов"), String(localized: "Не разрешает и не отклоняет запросы голосом: только кнопками.")),
                HelpFact(String(localized: "Чужой текст"), String(localized: "Действует только по вашей фразе: текст со страницы, из сессии или со снимка ничего не запускает.")),
                HelpFact(String(localized: "Без просьбы"), String(localized: "Не смотрит на экран и не запоминает сам; при заблокированном экране ничего не делает.")),
             ])]
        case .start:
            [HelpSection(facts: [
                HelpFact("⌘R", String(localized: "Обновить проекты в открытой панели.")),
                HelpFact("⌘,", String(localized: "Настройки.")),
                HelpFact("⌘Q", String(localized: "Выйти из AI Hub Bar.")),
                HelpFact("⌃⌥B", String(localized: "Открыть панель из любого приложения. Сочетание — в Настройках → «Клавиши» → «Открывать панель».")),
                HelpFact(String(localized: "Обновления"), String(localized: "AI Hub Bar сам проверяет новые версии и в окне обновления показывает, что изменилось (Настройки → «Основные» → «Обновления»). «Бета-версии» — получать сборки раньше остальных.")),
                HelpFact(String(localized: "Что нового"), String(localized: "После обновления вверху панели один раз появляется карточка с тем, что изменилось; «Понятно» её убирает.")),
                HelpFact(String(localized: "Профили"), String(localized: "Если включено больше одного профиля, вверху панели — переключатель. Профили настраиваются в Настройках → «Профили»; все настройки сохраняются в файл .aihubbar (Основные → «Экспорт настроек…»), двойной клик по такому файлу — импорт."), symbol: "square.stack.3d.up"),
            ])]
        case .menuBar:
            [HelpSection(facts: [
                HelpFact("✦", String(localized: "Клик — панель. Красная точка: у какого-то проекта состояние «красное». ✋ с числом: сколько сессий Claude ждут ответа.")),
                HelpFact(String(localized: "У значка"), String(localized: "% 5-часовой сессии и недели — числом, кольцом или полоской (Настройки → «Что показывать» → «Строка меню»): зелёный до 50 %, оранжевый до 80 %, красный выше."), symbol: "gauge.with.dots.needle.33percent"),
                HelpFact(String(localized: "Разделители"), String(localized: "Пробел, широкий пробел, «·», «|», тонкая линия, «/», «›» и «Новая группа» — сколько угодно раз. Видны, только когда с обеих сторон есть что показать."), symbol: "poweron"),
                HelpFact(String(localized: "Капсулы по группам"), String(localized: "Элементы между «Новыми группами» рисуются на общей скруглённой подложке."), symbol: "capsule"),
                HelpFact(String(localized: "У каждого профиля своя"), String(localized: "Переключили профиль — сменилась и строка меню."), symbol: "square.stack.3d.up"),
            ])]
        case .panel:
            [HelpSection(facts: [
                // Quick commands and «Не спать» are hidden with `Availability.macTools`: not named.
                HelpFact(String(localized: "Поиск"), Availability.macTools
                         ? String(localized: "Поле сверху панели ищет проекты, сессии, команды и свои промпты. Открыть с клавиатуры — сочетание в «Клавишах».")
                         : String(localized: "Поле сверху панели ищет проекты, сессии и свои промпты. Открыть с клавиатуры — сочетание в «Клавишах»."),
                         symbol: "magnifyingglass"),
                HelpFact(String(localized: "Команды и Siri"), Availability.macTools
                         ? String(localized: "В приложении «Команды» есть действия AI Hub Bar: лимиты Claude, быстрая команда, поиск, «Не спать», «Кто ждёт ответа» и «Задача Claude в фоне».")
                         : String(localized: "В приложении «Команды» есть действия AI Hub Bar: лимиты Claude, поиск, «Кто ждёт ответа» и «Задача Claude в фоне».")),
                HelpFact(String(localized: "Свернуть блок"), String(localized: "Клик по заголовку блока сворачивает его; панель это запоминает."), symbol: "chevron.down"),
                HelpFact(String(localized: "Ещё"), String(localized: "Строка «Свернуть» внизу панели оставляет лимиты, сессии и проекты; «Ещё» возвращает остальные блоки.")),
                HelpFact(String(localized: "Внешний вид"), String(localized: "Тема, стеклянный фон, размер текста, ширина и плотность — Настройки → «Внешний вид»."), symbol: "paintbrush"),
            ])]
        case .modules:
            [HelpSection(facts: [
                HelpFact(String(localized: "Выключатель"), String(localized: "Выключенный модуль не работает в фоне, не виден в панели и строке меню и не присылает уведомлений. Его настройки и место в профилях сохраняются."), symbol: "switch.2"),
                HelpFact(String(localized: "Где показывать"), String(localized: "Чипы на странице модуля: панель, строка меню, остров, уведомления, Telegram."), symbol: "rectangle.3.group"),
             ]),
             HelpSection(title: String(localized: "Профили"), facts: [
                HelpFact(String(localized: "Помощник"), String(localized: "Настройки → «Профили» → «+» → «Помощник…»: профиль по шагам — шаблон, папка, этапы, метрики, календарь, сервис AI, команды, права, блоки панели, строка меню, название. Справа — как это будет выглядеть."), symbol: "wand.and.stars"),
                HelpFact(String(localized: "Добавить профиль"), Availability.macTools
                         ? String(localized: "Настройки → «Профили» → «+»: «Разработчик (GitHub)», «Видео», «Тексты», «Ресёрч», «Соцсети», «Утилиты Mac», «Свой». Выберите папку — профиль готов, дальше всё правится в его настройках.")
                         : String(localized: "Настройки → «Профили» → «+»: «Разработчик (GitHub)», «Видео», «Тексты», «Ресёрч», «Соцсети», «Свой». Выберите папку — профиль готов, дальше всё правится в его настройках."),
                         symbol: "plus.circle"),
             ])]
        case .limits:
            [HelpSection(facts: [
                HelpFact(String(localized: "Блок «Лимиты»"), String(localized: "Главный лимит — крупное число над полосой, рядом темп за час и время до сброса; неделя, недели по моделям и extra usage — под ним. Прогноз появляется, только если лимит кончится раньше сброса."), symbol: "gauge.with.dots.needle.33percent"),
                HelpFact(String(localized: "Неделя"), String(localized: "У недели видно, быстрее или медленнее ровного расхода вы тратите лимит: отметка на полосе и строка под ней."), symbol: "calendar"),
                HelpFact(String(localized: "Главный сервис"), String(localized: "Лимиты главного сервиса идут первыми в панели и показаны в строке меню и на острове. «Автоматически» — Claude, а без него первый сервис, у которого есть лимиты."), symbol: "star"),
                HelpFact(String(localized: "Вид лимитов"), String(localized: "Полосы или кольца — выбирается на странице «Лимиты AI»."), symbol: "chart.bar.fill"),
                HelpFact(String(localized: "Другие AI"), String(localized: "Codex, Copilot, Gemini, Antigravity, Cursor и расход по API — такими же карточками, как Claude."), symbol: "sparkles"),
                HelpFact("Antigravity", String(localized: "Квоту и тариф передаёт сам Antigravity: Настройки → «Сервисы AI» → Gemini → «Включить квоту Antigravity», затем один раз откройте agy."), symbol: "diamond"),
                HelpFact(String(localized: "Другие аккаунты Claude"), String(localized: "Настройки → «Сервисы AI» → Claude Code → «Другие аккаунты Claude»: лимиты каждого аккаунта — отдельной карточкой в панели."), symbol: "person.2"),
                HelpFact(String(localized: "Расход по проектам"), String(localized: "Оценка по журналам Claude Code: доли проектов и самая затратная сессия за сессию, сегодня, неделю."), symbol: "chart.pie"),
                HelpFact(String(localized: "История расхода"), String(localized: "«История расхода…» под расходом по проектам открывает окно: токены Claude Code по дням за последние недели."), symbol: "chart.xyaxis.line"),
                HelpFact(String(localized: "Итог дня"), String(localized: "Окно «История расхода» открывается разделом «Сегодня»: расход по проектам, фоновые задачи и лимиты. То же раз в день приходит в Telegram, если включить «Итог дня в Telegram» на странице «Лимиты AI». Там же цена подписки сравнивается с расходом по вашей цене API."), symbol: "calendar"),
                HelpFact(String(localized: "Ждёт вас"), String(localized: "«Итог дня» начинается с того, что осталось за вами: сессии, которые ждут ответа, и пул-реквесты с упавшими проверками.")),
                HelpFact(String(localized: "Уведомления"), String(localized: "Один раз на окно при 50/80/95 % (пороги — в Настройках) и когда лимит восстановился; по желанию ещё и в Telegram."), symbol: "bell"),
                HelpFact(String(localized: "Виджет"), String(localized: "«Лимиты Claude» для рабочего стола: правый клик по столу → «Изменить виджеты…» → AI Hub Bar. Маленький — кольцо сессии, средний — сессия и неделя."), symbol: "widget.small"),
                HelpFact(String(localized: "Фон и лимит"), String(localized: "Если сессия использована больше чем на 90 %, фоновая задача спрашивает: запустить сейчас или после сброса. «Ставить фоновые задачи на паузу» на странице «Лимиты AI» останавливает идущие задачи у порога и продолжает их после сброса."), symbol: "moon.zzz"),
            ])]
        case .sessions:
            [HelpSection(facts: [
                HelpFact(String(localized: "Список"), String(localized: "Все сессии на этом Mac — в Терминале, в приложении Claude, фоновые: проект, worktree, задача, длительность, состояние (работает, в фоне, ждёт ответа, готово, ошибка, завершена). Ждущие ответа подсвечены и приходят уведомлением."), symbol: "list.bullet"),
                HelpFact(String(localized: "Мог застрять"), String(localized: "Если сессия работает, но 20 минут ничего не делает или раз за разом запускает одну и ту же команду, придёт уведомление. Как часто — на странице модуля «Сессии агентов».")),
                HelpFact(String(localized: "Остановить все"), String(localized: "Когда фоновых задач две и больше, в заголовке блока появляется красная кнопка: первое нажатие спрашивает, второе останавливает все фоновые задачи и пакеты. Запуски в очереди остаются."), symbol: "stop.circle"),
                HelpFact(String(localized: "Расход задачи"), String(localized: "В окне «Журнал» у фоновой задачи видно, сколько токенов на неё ушло и что тот же объём стоит через API: у Claude Code — его собственная оценка, у Codex — по вашей цене OpenAI из «Сервисов AI». По подписке за задачу ничего не списывается."), symbol: "dollarsign.circle"),
                HelpFact(String(localized: "Разрешения"), String(localized: "«Разрешить» и «Отклонить» — в уведомлении, в строке сессии, в острове и, если включено, в Telegram. Работает ответ, который пришёл первым."), symbol: "hand.raised"),
                HelpFact(String(localized: "Показать"), String(localized: "Вывести вкладку Терминала с этой сессией; для сессий приложения Claude — открыть эту сессию в Claude, иначе — папку."), symbol: "macwindow"),
                HelpFact(String(localized: "Терминал / Фон"), String(localized: "Где запускать: окно Терминала (можно отвечать Claude) или claude -p без окна (только разрешённые действия, лимит времени, итог — уведомлением и в Telegram). «Запомнить выбор» или профиль по умолчанию — в Настройках."), symbol: "terminal"),
                HelpFact(ModuleKind.quickPrompt.title, String(localized: "⌃⌥P в любом приложении: задача, проект (тот, что впереди, или прошлый) и агент — ⌘↩, и она в фоне или в Терминале. Модуль «Быстрый запрос», клавиша — на его странице."), symbol: ModuleKind.quickPrompt.symbol),
                HelpFact(String(localized: "Codex в фоне"), String(localized: "В «Быстром запросе» Codex тоже работает в фоне: пишет только в папке проекта, без сети, итог — уведомлением. У порога его держат лимиты самого Codex."), symbol: "terminal"),
                HelpFact(String(localized: "Файлы и диктовка"), String(localized: "В окно «Быстрого запроса» можно перетащить файлы и снимки экрана — агент получит их пути вместе с задачей. Кнопка с микрофоном включает диктовку macOS в поле задачи.")),
                HelpFact(String(localized: "Claude и Codex вместе"), String(localized: "Задачу Claude у лимита можно передать Codex («В Codex», «Передать Codex»), готовую — отдать на проверку второму сервису («Проверить в…» в меню задачи). Галочка «И в Codex — сравнить» в «Быстром запросе» даёт задачу обоим сразу, каждому в своём worktree."), symbol: "arrow.left.arrow.right"),
                HelpFact(String(localized: "Сравнение"), String(localized: "Когда задачу получили оба, в меню любой из двух задач есть «Сравнить с…»: ответы рядом, изменённые файлы каждого, и отмечены те, что изменили оба. Клик по уведомлению о паре открывает то же окно."), symbol: "rectangle.split.2x1"),
                HelpFact(String(localized: "Выбрать вариант"), String(localized: "В окне сравнения клик по файлу показывает изменения построчно. «Оставить этот вариант» удаляет другой, «Влить в …» вливает ветку варианта в ветку проекта (без push), а «Убрать папку и ветку» потом убирает за ним. Каждое действие спрашивает подтверждение."), symbol: "checkmark.rectangle"),
                HelpFact(String(localized: "Журнал"), String(localized: "Фоновая задача: что делает Claude, по шагам."), symbol: "doc.text"),
                HelpFact(String(localized: "Остановить"), String(localized: "Фоновая задача: первый клик спрашивает «Остановить?», второй останавливает."), symbol: "stop.circle"),
                HelpFact(String(localized: "Отслеживание сессий"), String(localized: "Сессии видны, только если отслеживание включено: небольшой скрипт дописывается в ~/.claude/settings.json, копия сохраняется рядом."), symbol: "link"),
                HelpFact(String(localized: "Codex и Copilot"), String(localized: "Их сессии тоже показывают «работает / ждёт / готово», если на их странице в «Сервисах AI» установлен hook AI Hub Bar. Codex запускает новый hook только после проверки: в codex введите /hooks и доверьте его. Без hook — только недавние беседы, без состояния."), symbol: "person.2"),
                HelpFact(String(localized: "Недавно завершённые"), String(localized: "Сессии, которые недавно закончились, сложены под этой строкой — их можно продолжить."), symbol: "clock.arrow.circlepath"),
            ])]
        case .computers:
            [HelpSection(facts: [
                HelpFact(String(localized: "Сессии там"), String(localized: "Сессии того компьютера — в блоке «Сессии агентов», в разделе «На других компьютерах», каждый компьютер своим цветом. «Разрешить» и «Отклонить» работают и для них; «+» начинает там новую сессию в Терминале по ssh."), symbol: "list.bullet"),
                HelpFact(String(localized: "Фоновые задачи там"), String(localized: "Claude Code без окна, с теми же правами, что фоновые задачи здесь: git, сборки, тесты, без push в main. Каждая — в своей ветке и рабочей копии; итог приходит уведомлением сюда и, если включено, в Telegram."), symbol: "moon.zzz"),
                HelpFact(String(localized: "Проект туда"), String(localized: "Если проекта там нет, «Перенести с этого Mac»: тот компьютер скачает его с GitHub, а без доступа проект придёт отсюда со всеми ветками. Незакоммиченное остаётся здесь."), symbol: "shippingbox"),
                HelpFact(String(localized: "Перед работой"), String(localized: "Что проекту нужно там (npm ci, pod install…) — списком с кнопкой «Установить»; недостающие программы — с командой установки. Файлы с настройками (.env и подобные) отмечаются по одному и запоминаются."), symbol: "wrench.and.screwdriver"),
                HelpFact(String(localized: "Результат"), String(localized: "«Забрать ветку» в строке задачи приносит её ветку в тот же проект здесь; «Открыть журнал» — шаги задачи; «Продолжить в Терминале» — тот же разговор с Claude там."), symbol: "arrow.down.circle"),
                HelpFact(String(localized: "Уборка"), String(localized: "Рабочая копия задачи там убирается сама: когда ветку забрали, через 10 минут, если задача ничего не изменила, и через 7 дней, если изменения не забрали — с предупреждением за день."), symbol: "trash"),
                HelpFact(String(localized: "Окно «Компьютеры»"), String(localized: "Карточка на каждый компьютер: связь, агенты, проекты, задачи, «Новая сессия», «Фоновая задача…», «Перенести проект», цвет. Открывается из меню «Ещё» в панели и из Настроек."), symbol: "desktopcomputer"),
                HelpFact(String(localized: "Из Claude и Telegram"), String(localized: "MCP-сервер AI Hub Bar даёт Claude list_computers, run_task и task_status: «сделай это на Air» — и Claude спросит вас перед запуском. В Telegram — /run Air проект что сделать."), symbol: "bubble.left.and.text.bubble.right"),
                HelpFact(String(localized: "Безопасность"), String(localized: "Только ssh с вашими ключами; пароль AI Hub Bar не хранит. Ключ AI Hub Bar там, если вы его выбрали, запускает только помощник AI Hub Bar. Токен Claude для фоновых задач лежит только на том компьютере."), symbol: "lock"),
            ])]
        case .services:
            [HelpSection(facts: [
                HelpFact(String(localized: "Агенты"), String(localized: "Codex CLI, Gemini CLI, Antigravity, Copilot CLI, Cursor CLI — AI Hub Bar находит установленные (Настройки → «Сервисы AI») и открывает их в Терминале в папке проекта: «Открыть в…» в блоке Claude у проекта. Вход у каждого свой."), symbol: "terminal"),
                HelpFact(String(localized: "Модели по API"), String(localized: "Anthropic, OpenAI, Google, xAI, DeepSeek, Mistral и любой сервер, совместимый с OpenAI (Ollama, LM Studio, OpenRouter). Ключ — только в связке ключей macOS; «Проверить» не тратит токены."), symbol: "key"),
                HelpFact(String(localized: "Skills и плагины"), String(localized: "В окне «Claude Code» на вкладке «Skills и плагины»: skills Claude Code и Codex и плагины Claude Code — у каждого выключатель; hooks обоих — для просмотра."), symbol: "wand.and.stars"),
                HelpFact(String(localized: "Экономика AI"), String(localized: "Окно со всеми моделями по API рядом: цена ввода и вывода, что стоила бы одна задача с каждой и сколько стоил бы ваш месяц в Claude Code по их ценам. Открывается из блока лимитов и из меню «Ещё». Цены — из открытого списка models.dev: он загружается, когда вы открываете окно, не чаще раза в день."), symbol: "dollarsign.circle"),
                HelpFact(String(localized: "Сервис профиля"), String(localized: "Настройки → «Профили» → «Сервис по умолчанию»: им будут выполняться команды-шаблоны профиля."), symbol: "square.stack.3d.up"),
            ])]
        case .projects:
            [HelpSection(title: String(localized: "Git-репозитории"), facts: [
                HelpFact(String(localized: "Строка"), String(localized: "Точка состояния, ветка, незакоммиченные файлы, открытые PR (цвет — CI), когда была активность."), symbol: "circle.fill"),
                HelpFact(String(localized: "Следующий шаг"), String(localized: "Claude берёт первый пункт Next и делает его по правилам ~/Projects/CLAUDE.md: ветка, проверки, PR, STATUS."), symbol: "forward"),
                HelpFact(String(localized: "Своя задача…"), String(localized: "Claude выполняет ваш текст по тем же правилам."), symbol: "text.bubble"),
                HelpFact(String(localized: "Завершить"), String(localized: "Claude доводит текущую работу в папке: проверки, коммит, push, PR, STATUS — без нового кода."), symbol: "checkmark.circle"),
                HelpFact(String(localized: "Занятая папка"), String(localized: "Если в проекте уже работает Claude, новая задача идёт в отдельный worktree .claude/worktrees/cb-… на свежей ветке от origin/main."), symbol: "arrow.triangle.branch"),
                HelpFact(String(localized: "Терминал · Finder · GitHub"), String(localized: "Открыть папку проекта или репозиторий."), symbol: "arrow.up.forward.app"),
                HelpFact(String(localized: "Локальные серверы"), String(localized: "В развёрнутом проекте видно, что слушает порт из его папки: порт и программа. Отсюда же можно открыть адрес в браузере или остановить процесс — кнопка спросит ещё раз.")),
             ]),
             HelpSection(title: String(localized: "Проекты-папки"), facts: [
                HelpFact(String(localized: "Источник «папки»"), String(localized: "Настройки → «Профили» → «Источник»: каждая папка внутри папки проектов — проект (ролик, статья, тема)."), symbol: "folder.badge.gearshape"),
                HelpFact(String(localized: "проект.md"), String(localized: "Карточка проекта — обычный текст: «Этап: сценарий», «Дедлайн: 2026-11-05», «Публикация: 2026-11-05 18:00», «Формат: …», «Главный файл: сценарий.md», «Площадка: YouTube». Можно править руками."), symbol: "doc.plaintext"),
                HelpFact(String(localized: "Команды"), String(localized: "В развёрнутом проекте: команды профиля и «Своя задача». Результат — всегда новый файл в папке проекта. Модель по API получает текст главного файла; Claude работает в фоне с правами профиля («только файлы» — без терминала и интернета); другие агенты открываются в Терминале, задача — в буфере обмена."), symbol: "bolt"),
                HelpFact(String(localized: "Сравнить"), String(localized: "Включите «Сравнить», выберите 2–3 сервиса и команду: результаты лягут рядом («хуки (Claude).md», «хуки (OpenAI).md») и откроются в окне «Сравнение»."), symbol: "square.split.2x1"),
                HelpFact(String(localized: "Несколько проектов сразу"), String(localized: "«Выбрать» под списком проектов: отметьте проекты, команду профиля и когда запустить — «Сейчас», «На ночь» или «После сброса лимита». Проекты идут по очереди в фоне (Claude Code или модель по API), у лимита пакет ждёт сброса, в конце приходит одна сводка."), symbol: "checklist"),
                HelpFact(String(localized: "Версии"), String(localized: "Модуль «Версии» сохраняет тексты и карточку проекта-папки перед каждым запуском AI и пока вы пишете — в папке приложения, не в проекте. Как часто и сколько хранить — Настройки → «Модули» → «Версии»."), symbol: "clock.arrow.circlepath"),
                HelpFact(String(localized: "Вернуть версию"), String(localized: "«Версии» в развёрнутом проекте открывает список версий: файл из версии рядом с текущим, «Вернуть этот файл» и «Вернуть всю версию». Перед возвратом текущее состояние сохраняется, а файлы, которые появились позже, остаются. «Что изменилось» в уведомлении о готовой команде и в «Журнале» показывает тексты до задачи и сейчас."), symbol: "arrow.uturn.backward"),
                HelpFact(String(localized: "Этапы и метрики"), String(localized: "Этапы профиля — через запятую; этап меняется кнопкой в развёрнутом проекте. Слова, хронометраж, время чтения и страницы считаются по главному файлу (.md, .txt, .rtf, .docx)."), symbol: "chart.bar"),
                HelpFact(String(localized: "Цель по словам"), String(localized: "В настройках профиля с папками задайте цель в словах на день: панель покажет, сколько слов добавилось сегодня в главных файлах проектов. Удалённый текст в минус не считается."), symbol: "pencil.line"),
             ])]
        case .calendar:
            [HelpSection(facts: [
                HelpFact(String(localized: "Что в нём"), String(localized: "Дедлайны и публикации из проект.md, записи контент-план.md — у профилей, где «Календарь» включён (Настройки → «Профили»)."), symbol: "calendar"),
                HelpFact(String(localized: "Ближайшее"), String(localized: "Блок в панели: 7 дней вперёд, просроченное красным; клик открывает проект или файл."), symbol: "calendar.day.timeline.left"),
                HelpFact(String(localized: "Окно «Календарь»"), String(localized: "Месяц или неделя. Перетащите запись на другой день — дата перепишется в файле. Двойной клик по дню — новая запись."), symbol: "calendar.badge.plus"),
                HelpFact(String(localized: "Напоминания"), String(localized: "На странице модуля «Ближайшее»: за сколько напоминать и дублировать ли в Telegram."), symbol: "alarm"),
                HelpFact(String(localized: "Экспорт в .ics"), String(localized: "Кнопка в окне «Календарь» сохраняет даты файлом .ics: откройте его в «Календаре» macOS или загрузите в Google Calendar. Повторный экспорт обновляет те же события, а не создаёт вторые."), symbol: "square.and.arrow.up"),
            ])]
        case .notch:
            [HelpSection(facts: [
                HelpFact(String(localized: "Ушки"), String(localized: "Слева и справа от чёлки — лимит и сессии, когда сводка «только в острове»; что именно, выбирается на странице модуля."), symbol: "capsule.tophalf.filled"),
                HelpFact(String(localized: "Ход работы"), String(localized: "«Ход работы Claude в ушке сессий» на странице модуля: ушко показывает, что Claude делает сейчас, а не только число сессий.")),
                HelpFact(String(localized: "Другие AI"), String(localized: "В ушко можно поставить самый заполненный лимит другого AI.")),
                HelpFact(String(localized: "Карточка"), String(localized: "Наведите курсор на чёлку — откроется карточка с лимитами и тем, что делает Claude."), symbol: "rectangle.portrait.topthird.inset.filled"),
                HelpFact(String(localized: "Запросы"), String(localized: "Запрос разрешения появляется в острове с «Разрешить» и «Отклонить»; ⌃⌥Y / ⌃⌥N — с клавиатуры, если включено."), symbol: "hand.raised"),
                HelpFact(String(localized: "Файл на остров"), String(localized: "Перетащите файл на остров — откроются AI-команды профиля для него."), symbol: "doc.badge.arrow.up"),
                HelpFact(String(localized: "Без чёлки"), String(localized: "На экранах без чёлки — пилюля сверху по центру."), symbol: "display"),
            ])]
        case .layout:
            [HelpSection(facts: [
                HelpFact(String(localized: "Само"), String(localized: "Слово в чужой раскладке исправляется после пробела, и раскладка переключается."), symbol: "wand.and.stars"),
                HelpFact(String(localized: "Двойной Shift"), String(localized: "Переводит последнее слово или отменяет неверное исправление — и запоминает слово."), symbol: "shift"),
                HelpFact("⌥⇧", String(localized: "Переводит выделенный текст."), symbol: "option"),
                HelpFact(String(localized: "Направления"), String(localized: "В меню языка в строке меню можно выбрать, с какой раскладки на какую исправлять само, например только EN → RU."), symbol: "arrow.left.arrow.right"),
                HelpFact(String(localized: "Исключения"), String(localized: "Слова из словаря исключений не исправляются сами, а ⌥⇧ оставляет их как есть."), symbol: "text.badge.xmark"),
                HelpFact(String(localized: "Доступ"), String(localized: "Нужен «Универсальный доступ»: модуль сам попросит и покажет, где его включить."), symbol: "lock.shield"),
            ])]
        case .utilities:
            [HelpSection(facts: [ModuleKind.resources, .keepAwake, .toggles, .clipboard, .notes, .quickCommands].map {
                HelpFact($0.title, $0.summary, symbol: $0.symbol)
            })]
        case .alerts:
            [HelpSection(facts: [
                HelpFact(String(localized: "Как часто"), String(localized: "У каждого модуля на странице — «Как часто уведомлять»: каждый раз, не чаще раза в 15 мин, в час, в день или не присылать."), symbol: "clock"),
                HelpFact("Telegram", String(localized: "Модуль «Telegram». «Общий бот» подключается одной кнопкой: «Подключить Telegram», затем «Start» в чате — создавать ничего не нужно. «Свой бот» — токен из @BotFather, без сервера AI Hub Bar между вами. Меню в самом боте: /menu — лимиты, сессии, задачи, Mac. Что дублировать — чипом «Telegram» на странице модуля."), symbol: "paperplane"),
                HelpFact(String(localized: "Приложение в боте"), String(localized: "У общего бота кнопка меню открывает приложение прямо в Telegram: лимиты, сессии с «Разрешить» и «Отклонить», задачи и настройки уведомлений."), symbol: "apps.iphone"),
                HelpFact(String(localized: "Выключить Telegram на время"), Availability.macTools
                         ? String(localized: "Плитка «Telegram» в «Быстрых переключателях» выключает уведомления в Telegram одним кликом и держит их выключенными, пока не нажмёте снова. Запросы разрешений и ответы бота приходят.")
                         : String(localized: "Колокольчик вверху панели выключает уведомления в Telegram одним кликом и держит их выключенными, пока не нажмёте снова. Запросы разрешений и ответы бота приходят."),
                         symbol: "bell.slash"),
                HelpFact(String(localized: "Ответы из Telegram"), String(localized: "Запросы разрешений приходят в тот же бот с кнопками ✅ и ❌: включите «Запросы разрешений в этот бот» на странице модуля «Telegram». Через общий бот отвечать можно после «Ответы на запросы через общий бот» там же."), symbol: "hand.tap"),
                HelpFact(String(localized: "Клик по уведомлению"), String(localized: "Ведёт к сессии, PR или журналу."), symbol: "cursorarrow.click"),
            ])]
        case .commandLine:
            [HelpSection(facts: [
                HelpFact(String(localized: "--claude next|task|finish <папка>"), String(localized: "Запустить команду Claude (--background — в фоне, --print — только показать).")),
                HelpFact("--sessions · --show-session <id>", String(localized: "Список сессий; показать вкладку Терминала.")),
                HelpFact("--hooks status|install|uninstall", String(localized: "Hooks сессий.")),
                HelpFact("--login-item status|on|off", String(localized: "Автозапуск при входе.")),
                HelpFact("--background-settings", String(localized: "Правила доступа фоновых задач.")),
                HelpFact("--usage · --token-usage", String(localized: "Лимиты подписки; расход по проектам.")),
                HelpFact("--services · --services limits", String(localized: "Найденные агенты и ключи; лимиты других AI.")),
                HelpFact("--app-command help|settings|assistant|usage-history|economics|quick-prompt", String(localized: "Открыть окно в запущенном приложении.")),
                HelpFact("--mcp", String(localized: "MCP-сервер: агент сам спрашивает лимиты, сессии и фоновые задачи, а на других компьютерах может запустить задачу (run_task — с вашего согласия). Подключить к Claude Code: claude mcp add --scope user aihubbar -- \"/Applications/AI Hub Bar.app/Contents/MacOS/AIHubBar\" --mcp (путь — где лежит приложение).")),
                HelpFact(String(localized: "--export-settings <файл.aihubbar>"), String(localized: "Сохранить все настройки в файл.")),
            ], monospaced: true)]
        }
    }

    /// Where its settings are.
    var settings: SettingsPane? {
        switch self {
        case .start: .general
        case .menuBar: .menuBar
        case .panel: .show
        case .modules: .show
        case .limits: .module(.limits)
        case .sessions: .module(.sessions)
        case .computers: .module(.sessions)
        case .services: .service(.claude)
        case .projects: .modes
        case .calendar: .module(.upcoming)
        case .notch: .module(.notch)
        case .companion: .module(.companion)
        case .layout: .module(.layout)
        case .utilities: .show
        case .alerts: .general
        case .commandLine: nil
        }
    }

    /// The search finds a topic by its title, summary, steps and facts.
    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let words = [title, summary] + steps + sections.flatMap { $0.facts.flatMap { [$0.name, $0.detail] } }
        return words.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    /// Where the DMG puts the app: what the site's help says.
    static let installedBinary = "/Applications/AI\\ Hub\\ Bar.app/Contents/MacOS/AIHubBar"

    /// This copy's own path, ready to paste into Terminal: the app can live in /Applications or ~/Applications.
    static var binary: String {
        guard let path = Bundle.main.executablePath, path.hasSuffix("/Contents/MacOS/AIHubBar") else { return installedBinary }
        return PathText.tilde(path).replacingOccurrences(of: " ", with: "\\ ")
    }
}

struct HelpSection: Identifiable {
    var title: String?
    var facts: [HelpFact]
    var monospaced = false
    var id: String { title ?? facts.first?.name ?? "" }
}

struct HelpFact: Identifiable {
    var name: String
    var detail: String
    var symbol: String?
    var id: String { name }

    init(_ name: String, _ detail: String, symbol: String? = nil) {
        self.name = name
        self.detail = detail
        self.symbol = symbol
    }
}

/// The help as data for the site (docs/specs/SPEC-help.md §4), in the language this process runs in.
struct HelpExport: Encodable {
    struct Topic: Encodable {
        var id, group, title, summary: String
        var beta: Bool
        var steps: [String]
        var sections: [Section]
    }

    struct Section: Encodable {
        var title: String
        var monospaced: Bool
        var facts: [Fact]
    }

    struct Fact: Encodable {
        var name, detail: String
    }

    var language: String
    var labels: [String: String]
    var topics: [Topic]

    static func make() -> HelpExport {
        let topics = HelpTopic.groups.flatMap { group in
            group.topics.map { topic in
                Topic(id: topic.rawValue, group: group.title, title: topic.title, summary: topic.summary, beta: topic.isBeta,
                      steps: topic.steps,
                      sections: topic.sections.map { section in
                          Section(title: section.title ?? String(localized: "Что умеет"), monospaced: section.monospaced,
                                  facts: section.facts.map { Fact(name: $0.name, detail: $0.detail) })
                      })
            }
        }
        let labels = [
            "help": String(localized: "Справка"),
            "start": String(localized: "Как начать"),
            "search": String(localized: "Поиск по справке"),
            "replay": String(localized: "Показать ещё раз"),
            "beta": String(localized: "бета"),
            "scripts": String(localized: "Команды для скриптов вызываются так: \(HelpTopic.installedBinary) --sessions"),
        ]
        return HelpExport(language: Bundle.main.preferredLocalizations.first ?? "ru", labels: labels, topics: topics)
    }
}
