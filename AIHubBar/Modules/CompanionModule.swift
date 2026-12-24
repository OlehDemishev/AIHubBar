import SwiftUI

// «Компаньон» (docs/specs/SPEC-companion.md): what the module is and its Settings section.

extension ModuleDefinition {
    static let companion = ModuleDefinition(
        kind: .companion,
        group: .mac,
        symbol: "sparkle",
        title: String(localized: "Компаньон"),
        summary: String(localized: "Люмен — маленький персонаж на рабочем столе: по его настроению видно, что делают агенты и лимиты; клик — что случилось, двойной клик — «Быстрый запрос»."),
        tagline: String(localized: "Люмен на рабочем столе"),
        // Stays in beta into 1.0, and says what it costs when switched on (Oleh, 2026-12-24). Not `isBeta`: people
        // already have it.
        hasBetaMark: true,
        isPanelBlock: false,
        places: [],
        keywords: [String(localized: "Люмен"), String(localized: "Сбросить место")]
    )
}

extension ModuleUI {
    static let companion = ModuleUI(
        settings: { AnyView(CompanionSection()) },
        sketch: nil
    )
}

/// «Компаньон» (SPEC-companion §8, stage 1): whether Lumen shows, how big, when it sleeps, its place.
struct CompanionSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(CompanionController.self) private var companion
    @Environment(AIServiceStore.self) private var services
    /// The system said no to the microphone or speech recognition.
    @State private var refused = CompanionVoice.refused
    @State private var permitted = CompanionVoice.permitted
    @State private var shortcuts: [String] = []

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle(CompanionWake.hideTitle(settings.companion.name, hidden: false), systemImage: "eye.slash", isOn: $settings.companion.hidden)
            Picker("Персонаж", systemImage: "face.smiling", selection: $settings.companion.figure) {
                ForEach(CompanionFigure.choices(current: settings.companion.figure), id: \.self) { Text($0.title).tag($0) }
            }
            .help("Кто стоит на столе: Глиф — стеклянная звёздочка, Робот — графитовый робот с экраном вместо лица, Капля — мягкая стеклянная капля. Имя, голос и настроения у всех одни.")
            Toggle("Свечение", systemImage: "sun.max", isOn: $settings.companion.glows)
                .help("Мягкий ореол цвета настроения вокруг компаньона. Выключите — на столе останется только он сам; настроение видно по цвету и движению.")
            Picker("Размер", systemImage: "arrow.up.left.and.arrow.down.right", selection: $settings.companion.size) {
                ForEach(CompanionSize.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Button("Сбросить место", systemImage: "arrow.down.right.square") { settings.companion.place = nil }
                .disabled(settings.companion.place == nil)
                .help("Вернуть компаньона в правый нижний угол главного экрана.")
            Toggle("Файл на компаньона — AI-команды", systemImage: "doc.badge.arrow.up", isOn: $settings.companion.fileDrop)
                .help("Перетащите файл или папку на компаньона: команды профиля и «Своя задача» для него, результат — новым файлом рядом.")
        } footer: {
            Footnote(text: String(localized: "Перетащите компаньона куда удобно — он запомнит экран и угол. Клик — что случилось и кнопки, двойной клик — «Быстрый запрос», правый клик — меню. Вокруг него клики проходят насквозь."))
        }
        Section {
            Toggle("Спит ночью", systemImage: "moon.zzz", isOn: $settings.companion.sleepsAtNight)
            Group {
                Picker("С", systemImage: "moon", selection: $settings.companion.nightFrom) { hours }
                Picker("До", systemImage: "sunrise", selection: $settings.companion.nightTo) { hours }
            }
            .disabled(!settings.companion.sleepsAtNight)
            Toggle("Учитывать другие компьютеры", systemImage: "desktopcomputer", isOn: $settings.companion.otherComputers)
                .help("Сессии, запросы и фоновые задачи других компьютеров тоже меняют настроение; в пузыре — имя компьютера.")
        } header: {
            Text("Настроение")
        } footer: {
            // Memory is «Ресурсы Mac»'s reading, hidden with the Mac's utilities (`Availability.macTools`).
            Footnote(text: Availability.macTools
                ? String(localized: "Настроение берётся из того, что происходит: зовёт на запрос, ждёт вместе с сессией, работает, радуется готовому, голодает у края лимита и ест после сброса, потеет при полном контексте или нехватке памяти. Без работы и без вас 10 минут — засыпает.")
                : String(localized: "Настроение берётся из того, что происходит: зовёт на запрос, ждёт вместе с сессией, работает, радуется готовому, голодает у края лимита и ест после сброса, потеет при полном контексте. Без работы и без вас 10 минут — засыпает."))
        }
        Section {
            Picker("Кто отвечает", systemImage: "sparkles", selection: $settings.companion.service) {
                ForEach(serviceChoices, id: \.self) { Text($0.title).tag($0) }
            }
            .help("«Автоматически» — Claude Code по вашей подписке, а без него — Anthropic API с вашим ключом. Другие сервисы — те, чей ключ есть в «Сервисы AI»; модель у них — оттуда же.")
            if settings.companion.service.choosesClaudeModel {
                Picker("Модель", systemImage: "cpu", selection: $settings.companion.model) {
                    ForEach(CompanionTalk.Model.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help("Для голоса важнее скорость, чем глубина. «Подробнее» в пузыре спросит модель на ступень умнее.")
            }
            Toggle("Рассказывать AI о сессиях", systemImage: "text.bubble", isOn: $settings.companion.tellsAboutWork)
                .help("С вопросом уходит короткая сводка: проекты, состояние сессий, их задачи первой строкой, фоновые задачи, лимиты и записи «Журнала» за неделю. Без файлов, переписок и ключей.")
            Toggle("Искать в интернете", systemImage: "globe", isOn: $settings.companion.searchesWeb)
                .help("Погоду, новости, цены и другое свежее \(settings.companion.displayName) ищет в интернете — поиском того сервиса, который отвечает: Claude Code, Anthropic API, OpenAI или Google Gemini (у API поиск оплачивается отдельно). В поиск уходит запрос по вашему вопросу, но не сводка о работе. Другие сервисы искать не умеют. Выключено — он не выдумывает, а говорит, что посмотреть негде.")
            Toggle("Смотреть на экран, когда прошу", systemImage: "eye", isOn: $settings.companion.seesScreen)
                .help("На «посмотри на экран» или «что это за ошибка?» \(settings.companion.displayName) делает один снимок переднего окна (всего экрана — если так сказать) и отправляет его с вопросом в Claude Code или Anthropic API. Только по вашей просьбе, никогда сам; снимок не сохраняется. Окна менеджеров паролей и частные окна браузера не снимаются. Нужно разрешение macOS «Запись экрана».")
            VStack(alignment: .leading, spacing: 4) {
                Label("Характер", systemImage: "theatermasks")
                TextField("Характер", text: $settings.companion.character, prompt: Text("Например: обращайся на «ты», шути чаще, отвечай короче"), axis: .vertical)
                    .lineLimit(2...5)
                    .labelsHidden()
            }
            .help("Как компаньону с вами разговаривать: тон, обращение, шутки. Добавляется к его инструкциям; правила (ничего не делать самому) остаются.")
        } header: {
            Text("Разговор")
        } footer: {
            Footnote(text: String(localized: "Кликните по компаньону и спросите что угодно — о работе или нет. Вопрос уходит в Claude Code по вашей подписке, а без него — в Anthropic API с вашим ключом, вместе со сводкой. Сам он ничего не запускает: если нужно что-то сделать, он предложит кнопку «Отправить как задачу…». Разговор помнится 10 минут и не сохраняется."))
        }
        CompanionMemorySection()
        CompanionRemindersSection()
        voice
        name
        behaviour
        EventPlacesSection()
    }

    /// «Поведение» (SPEC-companion-life §10): what it does by itself.
    @ViewBuilder private var behaviour: some View {
        @Bindable var settings = settings
        Section {
            Picker("Гуляет по экрану", systemImage: "figure.walk.motion", selection: $settings.companion.wander) {
                ForEach(CompanionWander.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("«Спокойно» — \(settings.companion.displayName) ходит, только когда что-то происходит: его позвали, лимит на исходе, вы много печатаете. «Живо» — ещё и сам время от времени прогуливается по низу экрана. Окна и курсор он не трогает.")
            Picker("Как часто", systemImage: "timer", selection: $settings.companion.pace) {
                ForEach(CompanionWalkPace.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(settings.companion.wander != .lively)
            .help("Как часто он гуляет сам: примерно раз в 15, 5 или 2 минуты. Прогулка длится несколько секунд.")
            Toggle("По окнам", systemImage: "macwindow.on.rectangle", isOn: $settings.companion.walksWindows)
                .disabled(settings.companion.wander == .off)
                .help("Он забирается на верхний край окон других программ, сидит там, висит под окном и выглядывает из-за края. Читаются только размеры и положение окон — не содержимое и не заголовки; разрешений для этого не нужно. Сами окна он не двигает.")
            Toggle("Ходит к окну, которое ждёт", systemImage: "hand.tap", isOn: $settings.companion.goesToWindows)
                .disabled(settings.companion.wander == .off || !settings.companion.walksWindows)
                .help("Сессия просит разрешение — он бежит к окну её терминала и стучит; ждёт ответа — сидит на этом окне; агент работает — сидит там и печатает. Если непонятно, чьё окно, он остаётся на месте.")
            Toggle("По значкам Dock и рабочего стола", systemImage: "dock.rectangle", isOn: Binding(
                get: { settings.companion.walksIcons && CompanionIconReader.isTrusted },
                set: { on in
                    settings.companion.walksIcons = on
                    if on, !CompanionIconReader.isTrusted { CompanionIconReader.ask() }
                }))
                .disabled(settings.companion.wander == .off)
                .help(Availability.macTools
                      ? String(localized: "Он прыгает по значкам в Dock и садится на них, стучит по значку программы, где сессия ждёт разрешения, сидит на папке проекта на рабочем столе, пока в ней работает агент. Для этого нужно разрешение «Универсальный доступ» — то же, что для «Раскладки»: при включении macOS спросит его. Читаются только положение значков и чьи они. Курсор подведёте к значкам — он отойдёт.")
                      : String(localized: "Он прыгает по значкам в Dock и садится на них, стучит по значку программы, где сессия ждёт разрешения, сидит на папке проекта на рабочем столе, пока в ней работает агент. Для этого нужно разрешение «Универсальный доступ»: при включении macOS спросит его. Читаются только положение значков и чьи они. Курсор подведёте к значкам — он отойдёт."))
            if companion.hasIsland {
                Toggle("В остров у чёлки", systemImage: "capsule.tophalf.filled", isOn: $settings.companion.divesIntoIsland)
                    .disabled(settings.companion.wander == .off)
                    .help("Когда остров показывает событие, он запрыгивает в остров и через несколько секунд выпрыгивает обратно.")
            }
            Toggle("Возвращаться на место", systemImage: "arrow.uturn.backward", isOn: $settings.companion.returnsHome)
                .disabled(settings.companion.wander == .off)
                .help("После прогулки он идёт обратно туда, куда вы его поставили. Выключите — останется там, где закончил.")
            Toggle("Не мешать, когда печатаю", systemImage: "keyboard", isOn: $settings.companion.quietWhileTyping)
                .disabled(settings.companion.wander == .off)
                .help("Пока вы много печатаете, он уходит в ближний нижний угол и не гуляет. Клавиши не читаются — только сколько секунд назад была нажата последняя.")
            if CompanionFocusReader.isAvailable {
                Toggle("Спокойно при фокусировании", systemImage: "moon", isOn: Binding(
                    get: { settings.companion.calmInFocus && CompanionFocusReader.isAllowed },
                    set: { on in
                        settings.companion.calmInFocus = on
                        guard on, !CompanionFocusReader.isAllowed else { return }
                        Task { @MainActor in
                            if await !CompanionFocusReader.ask() { settings.companion.calmInFocus = false }
                        }
                    }))
                    .disabled(settings.companion.wander != .lively)
                    .help("Пока в macOS включено фокусирование — «Не беспокоить», «Работа» и другие режимы, — он не гуляет сам, как со «Спокойно»; на запрос и на ждущую сессию по-прежнему приходит. При включении macOS спросит разрешение. Приложение видит только, включено фокусирование или нет, но не какое.")
            }
            Toggle("Стучит по экрану", systemImage: "hand.tap", isOn: $settings.companion.knocks)
            Toggle("Рисует на стекле", systemImage: "scribble", isOn: $settings.companion.drawsOnGlass)
            Toggle("Следит за курсором", systemImage: "eye", isOn: $settings.companion.followsPointer)
            Toggle("Даёт пять", systemImage: "hand.raised", isOn: $settings.companion.givesHighFive)
            Toggle("Машет, когда я вернулся", systemImage: "hand.wave", isOn: $settings.companion.wavesBack)
            Toggle("Рассказывает, что было без меня", systemImage: "clock.arrow.circlepath", isOn: $settings.companion.tellsAway)
                .help("После отсутствия от получаса и утром \(settings.companion.displayName) машет и предлагает рассказать, что произошло: какие задачи готовы или не удались, какие сессии закончились или ждут, обновился ли лимит; утром — ещё лимиты и что стоит в очереди. Рассказывает только по «Рассказать» или «да», сам вслух не говорит. Всё берётся из записей приложения, без обращения к ИИ.")
            Toggle("Жесты при разговоре", systemImage: "bubble.left.and.exclamationmark.bubble.right", isOn: $settings.companion.gestures)
            Picker("Напоминать о перерыве", systemImage: "figure.walk", selection: $settings.companion.breakEvery) {
                ForEach(CompanionSettings.breakChoices, id: \.self) { Text(CompanionBreakClock.title(every: $0)).tag($0) }
            }
            .help("Как фитнес-трекер: после стольких минут работы без перерыва \(settings.companion.displayName) предложит встать и пройтись. Перерыв — 5 минут без клавиатуры и мыши, после него отсчёт начинается заново.")
        } header: {
            Text("Поведение")
        } footer: {
            Footnote(text: String(localized: "Не гуляет и не напоминает ночью, во время звонка, поверх полноэкранного приложения и пока вы с ним разговариваете; с «Уменьшить движение» в настройках macOS стоит на месте. То же — в меню по правому клику на компаньоне."))
        }
    }

    /// «Голос» (SPEC-companion §5): all off until switched on; the key asks for the microphone and recognition once.
    @ViewBuilder private var voice: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Отвечать голосом", systemImage: "speaker.wave.2", isOn: $settings.companion.speaksAnswers)
                .help("Первые две-три фразы ответа \(settings.companion.displayName) читает вслух, остальное — в пузыре. Команды и пути не читаются.")
            Toggle("Озвучивать события", systemImage: "bell.and.waves.left.and.right", isOn: $settings.companion.speaksEvents)
                .help("События, которые показываются у компаньона, он ещё и произносит. Запрос — по имени инструмента, без команды. Ночью молчит.")
            Toggle("Звуки", systemImage: "speaker.wave.1", isOn: $settings.companion.sounds)
                .help("Короткий звук вместо слов: на запрос разрешения, на «ждёт ответа» и на «готово» — для тех событий, что показываются у компаньона. Ночью и во время звонка молчит, как и голос.")
            Toggle("Говорить, удерживая клавишу", systemImage: "mic", isOn: $settings.companion.talksByKey)
                .onChange(of: settings.companion.talksByKey) { _, on in askPermissions(on) }
            Picker("Клавиша", systemImage: "keyboard", selection: $settings.companion.talkKey) {
                ForEach(CompanionTalkKey.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(!settings.companion.talksByKey)
            if settings.companion.talksByKey, settings.companion.talkKey.clashes(with: settings.panelHotKey) {
                Footnote(text: String(localized: "Эта же клавиша открывает панель — выберите другую здесь или в «Клавишах»."))
            }
            Toggle("Продолжать разговор без имени", systemImage: "bubble.left.and.bubble.right", isOn: $settings.companion.followsUp)
                .disabled(!settings.companion.talksByKey && !settings.companion.answersToName)
                .help("Ответив голосом, \(settings.companion.displayName) ещё несколько секунд слушает следующий вопрос — без имени и без клавиши. «Спасибо», «хватит», «всё» или «стоп» заканчивают разговор, как и Esc или клик мимо.")
            Picker("Ждать продолжения", systemImage: "timer", selection: $settings.companion.followUpSeconds) {
                ForEach(CompanionSettings.followUpChoices, id: \.self) { Text("\($0) с").tag($0) }
            }
            .disabled(!settings.companion.followsUp || (!settings.companion.talksByKey && !settings.companion.answersToName))
            Picker("Выполнять команды", systemImage: "wand.and.stars", selection: $settings.companion.acts) {
                ForEach(CompanionActs.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("\(settings.companion.displayName) может открыть окно, запустить фоновую задачу в проекте, остановить все задачи или сменить профиль — когда вы об этом просите. Перед тем, что что-то меняет, он переспрашивает и ждёт «да». Запросы агентов на разрешение он не подтверждает никогда.")
            Menu("Без вопроса", systemImage: "checkmark.circle") {
                ForEach(CompanionAction.askable, id: \.self) { kind in
                    Toggle(CompanionAction.title(ofKind: kind), isOn: Binding(
                        get: { settings.companion.freeActs.contains(kind) },
                        set: { on in
                            if on { settings.companion.freeActs.insert(kind) } else { settings.companion.freeActs.remove(kind) }
                        }))
                }
            }
            .disabled(settings.companion.acts == .off)
            .help("Отмеченное \(settings.companion.displayName) делает сразу, не переспрашивая. Без отметки — ждёт «да».")
            Toggle("Запускать быстрые команды", systemImage: "square.2.layers.3d", isOn: $settings.companion.runsShortcuts)
                .disabled(settings.companion.acts == .off)
                .help("«Запусти команду „Вечер“», «включи свет в кабинете» — \(settings.companion.displayName) запускает вашу быструю команду с таким названием из приложения «Команды», после «да». Так он управляет и домом: сцены и устройства приложения «Дом» добавляются в быстрые команды. С вопросом в сервис AI уходят названия ваших команд. Состояние дома (горит ли свет) он узнаёт только от команды, которая возвращает текст.")
            Menu("Быстрые команды без вопроса", systemImage: "checkmark.circle") {
                if shortcuts.isEmpty { Text("Быстрых команд нет") }
                ForEach(shortcuts, id: \.self) { name in
                    Toggle(name, isOn: Binding(
                        get: { settings.companion.freeShortcuts.contains(name) },
                        set: { on in
                            if on { settings.companion.freeShortcuts.insert(name) } else { settings.companion.freeShortcuts.remove(name) }
                        }))
                }
            }
            .disabled(settings.companion.acts == .off || !settings.companion.runsShortcuts)
            .help("Отмеченные команды запускаются сразу, без «да».")
            .task { shortcuts = await CompanionShortcuts.read() }
            if settings.companion.talksByKey || settings.companion.answersToName, !refused, !permitted {
                Button("Разрешить микрофон и распознавание речи…", systemImage: "mic.badge.plus") { askPermissions(true) }
                    .help("macOS спросит доступ к микрофону и распознаванию речи: без них компаньон не слышит ни имени, ни клавиши.")
            }
            if settings.companion.talksByKey || settings.companion.answersToName, refused {
                Button("Открыть «Конфиденциальность»", systemImage: "hand.raised") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .help("Разрешите AI Hub Bar микрофон и распознавание речи, затем вернитесь сюда.")
            }
            Picker("Чей голос", systemImage: "waveform", selection: $settings.companion.voiceEngine) {
                ForEach(CompanionVoiceEngine.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("macOS — голос этого Mac, без интернета. Piper — бесплатный и тоже без интернета, живее macOS: русский голос скачивается один раз. Gemini и OpenAI — живее всех, но читаемый текст уходит в Google или OpenAI; нужен их ключ в «Сервисах AI». У Gemini есть бесплатный тариф, но на нём Google может использовать этот текст для улучшения своих продуктов; OpenAI оплачивается по их тарифу.")
            if settings.companion.voiceEngine == .system {
                Toggle("Говорить моим голосом", systemImage: "person.wave.2", isOn: Binding(
                    get: { settings.companion.personalVoice },
                    set: { on in
                        settings.companion.personalVoice = on
                        guard on else { return }
                        Task {
                            // macOS asks once; refused — the switch goes back.
                            if await !CompanionVoice.requestPersonalVoice() { settings.companion.personalVoice = false }
                        }
                    }))
                    .help("Личный голос macOS: создаётся в Системных настройках → «Универсальный доступ» → «Личный голос». Говорит только на языке, на котором записан.")
                if settings.companion.personalVoice, !CompanionVoice.hasPersonalVoice {
                    Footnote(text: String(localized: "Личного голоса для этого языка нет или macOS не дала его приложению — пока говорит обычный голос macOS."))
                }
            }
            if settings.companion.voiceEngine == .openai {
                Picker("Голос OpenAI", systemImage: "person.wave.2", selection: $settings.companion.openAIVoice) {
                    ForEach(CompanionCloudSpeech.voices, id: \.self) { Text(verbatim: $0.capitalized).tag($0) }
                }
                if !services.hasKey.contains(.openai) {
                    Footnote(text: String(localized: "Нет ключа OpenAI — пока говорит голос macOS. Добавьте его в «Сервисы AI» → OpenAI."))
                }
            }
            if settings.companion.voiceEngine == .gemini {
                Picker("Голос Gemini", systemImage: "person.wave.2", selection: $settings.companion.geminiVoice) {
                    ForEach(CompanionGeminiSpeech.voices, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                if !services.hasKey.contains(.google) {
                    Footnote(text: String(localized: "Нет ключа Gemini — пока говорит голос macOS. Добавьте его в «Сервисы AI» → Google Gemini."))
                }
            }
            if settings.companion.voiceEngine == .piper || settings.companion.voiceEngine == .supertonic {
                PiperVoiceRows(store: companion.piper, supertonic: settings.companion.voiceEngine == .supertonic)
            }
            LabeledContent {
                Slider(value: $settings.companion.voiceRate, in: 0.6...1.6, step: 0.1) {
                    Text("Скорость голоса")
                } minimumValueLabel: {
                    Image(systemName: "tortoise")
                } maximumValueLabel: {
                    Image(systemName: "hare")
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            } label: {
                Label("Скорость голоса", systemImage: "gauge.with.dots.needle.50percent")
            }
            Button("Проверить голос", systemImage: "play.circle") {
                companion.voice.speak(String(localized: "Привет, я \(settings.companion.displayName). Так звучит мой голос."), rate: settings.companion.voiceRate)
            }
        } header: {
            Text("Голос")
        } footer: {
            Footnote(text: String(localized: "Удерживайте клавишу и говорите, отпустите — \(settings.companion.displayName) ответит голосом и в пузыре. Речь распознаётся на этом Mac без интернета; в AI уходит только текст вопроса, как напечатанный. Голос macOS — лучший из установленных для языка приложения: более качественные скачиваются в Системных настройках → Универсальный доступ → Устная речь. С голосом OpenAI то, что произносится, уходит в OpenAI; без сети или ключа говорит голос macOS."))
        }
    }

    /// «Имя» (SPEC-companion §5.1): what it is called and whether it answers to it; off until switched on.
    @ViewBuilder private var name: some View {
        @Bindable var settings = settings
        Section {
            TextField("Имя", text: Binding(get: { settings.companion.name ?? "" },
                                           set: { settings.companion.name = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }),
                      prompt: Text(CompanionWake.name(nil)))
            if let warning = CompanionWake.warning(for: settings.companion.displayName) {
                Footnote(text: warning)
            }
            Toggle("Откликаться на имя", systemImage: "ear", isOn: $settings.companion.answersToName)
                .onChange(of: settings.companion.answersToName) { _, on in askPermissions(on) }
                .help("Микрофон включён всё время и ждёт имени — в строке меню горит оранжевая точка, у компаньона — маленькое ушко.")
        } header: {
            Text("Имя")
        } footer: {
            Footnote(text: String(localized: "Скажите имя и сразу вопрос: «\(settings.companion.displayName), сколько осталось лимита?» — он дослушает до паузы и ответит. После ответа он ещё немного слушает — следующий вопрос можно задать без имени; «спасибо», «хватит» или «стоп» заканчивают разговор. Имя ждёт распознавание на этом Mac без интернета; всё, что сказано до имени, никуда не уходит и не хранится. Не слушает ночью, при заблокированном или спящем экране, пока микрофон занят другой программой (звонок) и пока говорит сам."))
        }
    }

    /// «Автоматически», Claude Code, and the API services with a key; the chosen one stays listed even without its key.
    private var serviceChoices: [CompanionTalk.Service] {
        var choices: [CompanionTalk.Service] = [.auto, .claudeCode]
        choices += APIProvider.allCases.filter { services.hasKey.contains($0) || $0 == .anthropic }.map(CompanionTalk.Service.api)
        if !choices.contains(settings.companion.service) { choices.append(settings.companion.service) }
        return choices
    }

    /// The first switch-on of the voice asks the system for the microphone and speech recognition.
    private func askPermissions(_ on: Bool) {
        guard on, !CompanionVoice.permitted else { return }
        Task { @MainActor in
            let allowed = await CompanionVoice.requestPermissions()
            refused = !allowed
            permitted = allowed
            AppLog.info("Companion voice permissions \(allowed ? "granted" : "refused")")
            companion.permissionsChanged()
        }
    }

    private var hours: some View {
        ForEach(0..<24, id: \.self) { hour in
            Text(verbatim: String(format: "%02d:00", hour)).tag(hour)
        }
    }
}

/// «Где показывать» (SPEC-companion §3.1): per event of the island's list — the island, Lumen, both or nowhere. The same
/// section in the island's and the companion's settings; without the island, a switch per event for Lumen alone.
struct EventPlacesSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileStore.self) private var modes

    var body: some View {
        let islandOn = modes.isOn(.notch)
        Section {
            ForEach(NotchEventKind.offered, id: \.self) { kind in
                if islandOn {
                    Picker(selection: place(of: kind, islandOn: true)) {
                        ForEach(CompanionEventPlace.allCases, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        Label(kind.title, systemImage: kind.symbol)
                    }
                } else {
                    Toggle(isOn: Binding(
                        get: { settings.companion.shows(kind, islandOn: false) },
                        set: { place(of: kind, islandOn: false).wrappedValue = $0 ? .companion : .nowhere }
                    )) {
                        Label(kind.title, systemImage: kind.symbol)
                    }
                }
            }
            Toggle("Запросы и ожидание — только у компаньона", systemImage: "bell.slash", isOn: Binding(
                get: { settings.companion.replacesNotifications },
                set: { settings.companion.replacesNotifications = $0 }
            ))
            .help("Пока \(settings.companion.displayName) виден на экране и показывает запросы и ожидание, уведомление macOS о них не приходит. Спрятан, экран заблокирован или спит — уведомление придёт как обычно. Telegram — без изменений.")
        } header: {
            Text("Где показывать")
        } footer: {
            Footnote(text: islandOn
                ? String(localized: "Одна настройка для острова и компаньона. Ответ на запрос в одном месте закрывает его и в другом. Событие, которого нет у компаньона, всё равно меняет его настроение — не появляется только пузырь.")
                : String(localized: "Какие события \(settings.companion.displayName) показывает пузырём. Остальные всё равно меняют его настроение."))
        }
    }

    private func place(of kind: NotchEventKind, islandOn: Bool) -> Binding<CompanionEventPlace> {
        Binding(
            get: { CompanionEventPlace.of(kind, notch: settings.notch, companion: settings.companion, islandOn: islandOn) },
            set: { place in
                var notch = settings.notch, companion = settings.companion
                // Without the island its list is left as it is.
                let target = islandOn ? place : (place.atCompanion ? (notch.events.contains(kind) ? .both : .companion)
                    : (notch.events.contains(kind) ? .island : .nowhere))
                target.apply(to: kind, notch: &notch, companion: &companion, islandOn: islandOn)
                settings.notch = notch
                settings.companion = companion
            }
        )
    }
}

/// Piper's or Supertonic's voice, its download and removal (SPEC-companion §5.2): nothing is fetched before «Скачать
/// голос». Supertonic's ten voices are one download.
private struct PiperVoiceRows: View {
    @Environment(AppSettings.self) private var settings
    let store: CompanionPiperStore
    let supertonic: Bool

    var body: some View {
        @Bindable var settings = settings
        let voice = supertonic ? CompanionPiper.supertonicVoice(settings.companion.supertonicVoice) : CompanionPiper.voice(settings.companion.piperVoice)
        Group {
            if supertonic {
                Picker("Голос Supertonic", systemImage: "person.wave.2", selection: $settings.companion.supertonicVoice) {
                    ForEach(CompanionPiper.supertonicVoices) { Text($0.title).tag($0.id) }
                }
            } else {
                Picker("Голос Piper", systemImage: "person.wave.2", selection: $settings.companion.piperVoice) {
                    ForEach(CompanionPiper.voices) { Text($0.title).tag($0.id) }
                }
            }
        }
        .onAppear { store.refresh() }
        .onChange(of: voice.id) { store.refresh() }
        switch store.state(voice.id) {
        case .ready:
            Button("Удалить голос", systemImage: "trash") { store.remove(voice) }
                .help("Освободит место на диске; говорить снова будет голос macOS, пока голос не скачан.")
        case let .downloading(done):
            ProgressView(value: done) {
                Label("Скачивается голос…", systemImage: "arrow.down.circle")
            }
        case .missing, .failed:
            Button(String(localized: "Скачать голос (\(ByteCountFormatter.string(fromByteCount: store.downloadSize(voice), countStyle: .file)))"),
                   systemImage: "arrow.down.circle") {
                Task { await store.install(voice) }
            }
            .help("Скачивается один раз с GitHub (sherpa-onnx), проверяется по контрольной сумме и дальше работает без интернета.")
            if case let .failed(reason) = store.state(voice.id) {
                Footnote(text: reason)
            }
            Footnote(text: String(localized: "Пока голос не скачан, говорит голос macOS."))
        }
        if supertonic {
            if !voice.speaks(language: CompanionVoice.language) {
                Footnote(text: String(localized: "Supertonic не говорит на языке приложения — говорит голос macOS."))
            }
        } else if !CompanionPiper.speaks(language: CompanionVoice.language) {
            Footnote(text: String(localized: "Голоса Piper — русские; на языке приложения говорит голос macOS."))
        }
    }
}


/// «Напоминания» (SPEC-companion-acts §2): what it was asked to remind about — seen and removed. Shown only while
/// there are some.
struct CompanionRemindersSection: View {
    @Environment(CompanionController.self) private var companion

    var body: some View {
        if !companion.reminders.isEmpty {
            Section {
                ForEach(companion.reminders) { reminder in
                    HStack(alignment: .firstTextBaseline) {
                        Text(reminder.text)
                        Spacer()
                        Text(reminder.at.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Убрать", systemImage: "trash", role: .destructive) { companion.removeReminder(reminder.id) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Убрать это напоминание")
                    }
                }
            } header: {
                Text("Напоминания")
            } footer: {
                Footnote(text: String(localized: "«Напомни через 20 минут…» — скажет в это время, а без вас у Mac — когда вернётесь. Хранятся только на этом Mac."))
            }
        }
    }
}

/// «Память» (SPEC-companion-acts §4): what the companion was asked to keep — seen, edited, removed.
struct CompanionMemorySection: View {
    @Environment(AppSettings.self) private var settings
    @State private var facts: [CompanionMemory.Fact] = []
    @State private var asksToClear = false

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Помнить", systemImage: "brain", isOn: $settings.companion.remembers)
                .help("«\(settings.companion.displayName), запомни, что релизы по вторникам» — и он это помнит. Сам он может предложить что-то запомнить, но сначала спросит. Факты лежат на этом Mac обычными файлами и уходят с вопросом в выбранный сервис AI, как сводка; ключи вырезаются.")
            Toggle("Знать то, что помнит Claude Code", systemImage: "books.vertical", isOn: $settings.companion.knowsClaudeNotes)
                .help("Заметки, которые Claude Code ведёт о ваших проектах на этом Mac, читаются — никогда не меняются — и уходят с вопросом. Только когда отвечает Claude Code или Anthropic API: другим сервисам они не передаются.")
            Toggle("Давать заметки Claude Code и другим сервисам", systemImage: "arrowshape.turn.up.right", isOn: $settings.companion.notesToOthers)
                .disabled(!settings.companion.knowsClaudeNotes)
                .help("Обычно заметки Claude Code уходят с вопросом только в Claude Code или Anthropic API — там они уже есть. Включите, и их получит любой сервис, который отвечает компаньону (OpenAI, Gemini, OpenRouter и другие): раньше ему их не передавали.")
            Toggle("Хранить разговоры", systemImage: "bubble.left.and.bubble.right", isOn: $settings.companion.keepsTalks)
                .help(Availability.phoneApp
                      ? String(localized: "Каждый вопрос и ответ записываются в «Журнал» — его видят и привязанные телефоны, и Telegram /journal. Тогда на «о чём мы говорили утром?» он ответит по записям: прошлые разговоры уходят с вопросом в выбранный сервис AI. Ключи вырезаются.")
                      : String(localized: "Каждый вопрос и ответ записываются в «Журнал» — его видно и в Telegram /journal. Тогда на «о чём мы говорили утром?» он ответит по записям: прошлые разговоры уходят с вопросом в выбранный сервис AI. Ключи вырезаются."))
            ForEach(facts) { fact in
                HStack(alignment: .firstTextBaseline) {
                    TextField("Факт", text: Binding(get: { fact.text }, set: { edit(fact, $0) }), axis: .vertical)
                        .labelsHidden()
                    Text(fact.at.formatted(.dateTime.day().month(.abbreviated)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Забыть", systemImage: "trash", role: .destructive) {
                        CompanionMemory.remove(fact.id)
                        reload()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Забыть этот факт")
                }
            }
            if !facts.isEmpty {
                HStack {
                    Button("Показать в Finder", systemImage: "folder") { NSWorkspace.shared.open(CompanionMemory.directory) }
                    Spacer()
                    Button("Забыть всё…", systemImage: "trash", role: .destructive) { asksToClear = true }
                }
            }
        } header: {
            Text("Память")
        } footer: {
            Footnote(text: facts.isEmpty
                ? String(localized: "Пока он ничего не помнит. Скажите или напишите ему: «запомни, что…».")
                : String(localized: "«Что ты обо мне помнишь?» — перечислит. «Забудь, что…» — уберёт после вашего «да»."))
        }
        .onAppear(perform: reload)
        .confirmationDialog("Забыть всё, что он помнит?", isPresented: $asksToClear) {
            Button("Забыть всё", role: .destructive) {
                CompanionMemory.clear()
                reload()
            }
        } message: {
            Text("Файлы фактов будут удалены. Заметки Claude Code не затрагиваются.")
        }
    }

    private func reload() { facts = CompanionMemory.load() }

    private func edit(_ fact: CompanionMemory.Fact, _ text: String) {
        // The file is written as the person types; an emptied line stays until they press «Забыть».
        guard let index = facts.firstIndex(where: { $0.id == fact.id }), !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        facts[index].text = text
        CompanionMemory.update(fact.id, text: text)
    }
}
