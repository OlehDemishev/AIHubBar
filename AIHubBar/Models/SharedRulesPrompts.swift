import Foundation

/// Claude's three developer commands for a profile with «Общие правила» (`Profile.sharedRules`): one rules file for
/// all the projects, and a journal in each project's `docs/STATUS.md` whose header has Next and Needs. `{rules}` is
/// the rules file (`~/…`), `{task}` the custom task. A custom task starts with the language's `taskPrefix` and has
/// its `rulesMarker` right after the task, so a session's title is found the same way as for the generic prompts.
struct SharedRulesPrompts: Sendable {
    var nextStep: String
    var customTask: String
    var finishSession: String

    static func of(_ language: ContentLanguage) -> SharedRulesPrompts {
        switch language {
        case .ru: SharedRulesPrompts(
            nextStep: "Прочитай только шапку docs/STATUS.md и последнюю запись журнала. Возьми первый пункт из Next и выполни его по правилам {rules}: отдельная ветка от origin/main, проверки проекта, коммит, push, PR, запись в STATUS.md и обновление шапки. Если пункт требует решения человека или неясен — ничего не меняй, а запиши вопрос в поле Needs шапки STATUS.md и закончи.",
            customTask: "Задача: {task}. Работай по правилам {rules}: отдельная ветка от origin/main, проверки, коммит, push, PR, запись в STATUS.md.",
            finishSession: "Заверши текущую работу в этой папке по правилам {rules} (по разделу о конце сессии, если он есть): проверки, коммит, push, PR, запись в STATUS.md и шапка. Новых изменений кода не делай. Если незакоммиченные изменения относятся к разным задачам — разнеси их по отдельным веткам и PR."
        )
        case .en: SharedRulesPrompts(
            nextStep: "Read only the header of docs/STATUS.md and the latest journal entry. Take the first item of Next and do it by the rules in {rules}: a separate branch from origin/main, the project's checks, commit, push, PR, an entry in STATUS.md and the header updated. If the item needs a person's decision or is unclear, change nothing: write the question into the Needs field of the STATUS.md header and stop.",
            customTask: "Task: {task}. Follow the project's rules in {rules}: a separate branch from origin/main, checks, commit, push, PR, an entry in STATUS.md.",
            finishSession: "Finish the current work in this folder by the rules in {rules} (their end-of-session part, if there is one): checks, commit, push, PR, an entry in STATUS.md and its header. Make no new code changes. If uncommitted changes belong to different tasks, put them on separate branches and PRs."
        )
        case .es: SharedRulesPrompts(
            nextStep: "Lee solo la cabecera de docs/STATUS.md y la última entrada del diario. Toma el primer punto de Next y hazlo según las reglas de {rules}: una rama aparte desde origin/main, las comprobaciones del proyecto, commit, push, PR, una entrada en STATUS.md y la cabecera actualizada. Si el punto requiere la decisión de una persona o no está claro, no cambies nada: escribe la pregunta en el campo Needs de la cabecera de STATUS.md y termina.",
            customTask: "Tarea: {task}. Sigue las reglas de {rules}: una rama aparte desde origin/main, comprobaciones, commit, push, PR, una entrada en STATUS.md.",
            finishSession: "Termina el trabajo actual en esta carpeta según las reglas de {rules} (su parte sobre el final de la sesión, si la hay): comprobaciones, commit, push, PR, una entrada en STATUS.md y su cabecera. No hagas cambios de código nuevos. Si los cambios sin commit pertenecen a tareas distintas, sepáralos en ramas y PR distintos."
        )
        case .ptBR: SharedRulesPrompts(
            nextStep: "Leia só o cabeçalho de docs/STATUS.md e a última entrada do diário. Pegue o primeiro item de Next e faça-o seguindo as regras de {rules}: um branch separado a partir de origin/main, as verificações do projeto, commit, push, PR, uma entrada em STATUS.md e o cabeçalho atualizado. Se o item exigir a decisão de uma pessoa ou não estiver claro, não altere nada: escreva a dúvida no campo Needs do cabeçalho de STATUS.md e pare.",
            customTask: "Tarefa: {task}. Siga as regras de {rules}: um branch separado a partir de origin/main, verificações, commit, push, PR, uma entrada em STATUS.md.",
            finishSession: "Conclua o trabalho atual nesta pasta seguindo as regras de {rules} (a parte sobre o fim da sessão, se houver): verificações, commit, push, PR, uma entrada em STATUS.md e o cabeçalho. Não faça novas mudanças de código. Se as mudanças sem commit forem de tarefas diferentes, separe-as em branches e PRs próprios."
        )
        case .fr: SharedRulesPrompts(
            nextStep: "Lis seulement l'en-tête de docs/STATUS.md et la dernière entrée du journal. Prends le premier point de Next et réalise-le selon les règles de {rules} : une branche séparée depuis origin/main, les vérifications du projet, commit, push, PR, une entrée dans STATUS.md et l'en-tête mis à jour. Si le point demande la décision d'une personne ou n'est pas clair, ne modifie rien : écris la question dans le champ Needs de l'en-tête de STATUS.md et arrête-toi.",
            customTask: "Tâche : {task}. Suis les règles de {rules} : une branche séparée depuis origin/main, vérifications, commit, push, PR, une entrée dans STATUS.md.",
            finishSession: "Termine le travail en cours dans ce dossier selon les règles de {rules} (leur partie sur la fin de session, s'il y en a une) : vérifications, commit, push, PR, une entrée dans STATUS.md et son en-tête. Ne fais aucune nouvelle modification de code. Si les modifications non commitées relèvent de tâches différentes, répartis-les sur des branches et des PR séparées."
        )
        case .de: SharedRulesPrompts(
            nextStep: "Lies nur den Kopf von docs/STATUS.md und den letzten Journaleintrag. Nimm den ersten Punkt aus Next und erledige ihn nach den Regeln in {rules}: ein eigener Branch von origin/main, die Prüfungen des Projekts, Commit, Push, PR, ein Eintrag in STATUS.md und der aktualisierte Kopf. Wenn der Punkt die Entscheidung eines Menschen braucht oder unklar ist, ändere nichts: Schreib die Frage in das Feld Needs im Kopf von STATUS.md und hör auf.",
            customTask: "Aufgabe: {task}. Halte dich an die Regeln in {rules}: ein eigener Branch von origin/main, Prüfungen, Commit, Push, PR, ein Eintrag in STATUS.md.",
            finishSession: "Bringe die aktuelle Arbeit in diesem Ordner nach den Regeln in {rules} zu Ende (ihrem Teil zum Sitzungsende, falls es einen gibt): Prüfungen, Commit, Push, PR, ein Eintrag in STATUS.md und sein Kopf. Nimm keine neuen Codeänderungen vor. Gehören nicht committete Änderungen zu verschiedenen Aufgaben, verteile sie auf eigene Branches und PRs."
        )
        case .ja: SharedRulesPrompts(
            nextStep: "docs/STATUS.md のヘッダーと最新の記録だけを読んでください。Next の最初の項目を {rules} のルールに従って行ってください: origin/main から分けたブランチ、プロジェクトのチェック、コミット、push、PR、STATUS.md への記録とヘッダーの更新。人の判断が必要な場合や不明確な場合は何も変更せず、STATUS.md ヘッダーの Needs 欄に質問を書いて終了してください。",
            customTask: "課題: {task}。プロジェクトのルール({rules})に従ってください: origin/main から分けたブランチ、チェック、コミット、push、PR、STATUS.md への記録。",
            finishSession: "このフォルダーの現在の作業を {rules} のルール(セッション終了の部分があればそれ)に従って仕上げてください: チェック、コミット、push、PR、STATUS.md への記録とヘッダー。新しいコード変更はしないでください。未コミットの変更が別々のタスクのものなら、別のブランチと PR に分けてください。"
        )
        case .id: SharedRulesPrompts(
            nextStep: "Baca hanya bagian kepala docs/STATUS.md dan entri jurnal terakhir. Ambil butir pertama Next dan kerjakan sesuai aturan di {rules}: branch terpisah dari origin/main, pemeriksaan proyek, commit, push, PR, entri di STATUS.md, dan kepala yang diperbarui. Jika butir itu butuh keputusan seseorang atau tidak jelas, jangan ubah apa pun: tulis pertanyaannya di kolom Needs pada kepala STATUS.md lalu berhenti.",
            customTask: "Tugas: {task}. Ikuti aturan proyek di {rules}: branch terpisah dari origin/main, pemeriksaan, commit, push, PR, entri di STATUS.md.",
            finishSession: "Selesaikan pekerjaan yang sedang berjalan di folder ini sesuai aturan di {rules} (bagian tentang akhir sesi, jika ada): pemeriksaan, commit, push, PR, entri di STATUS.md dan kepalanya. Jangan membuat perubahan kode baru. Jika perubahan yang belum di-commit milik tugas berbeda, pisahkan ke branch dan PR sendiri."
        )
        case .ko: SharedRulesPrompts(
            nextStep: "docs/STATUS.md의 머리말과 마지막 기록만 읽으세요. Next의 첫 항목을 {rules}의 규칙에 따라 하세요: origin/main에서 분리한 브랜치, 프로젝트 검사, 커밋, push, PR, STATUS.md 기록과 머리말 갱신. 사람의 결정이 필요하거나 불분명하면 아무것도 바꾸지 말고 STATUS.md 머리말의 Needs 칸에 질문을 적고 끝내세요.",
            customTask: "과제: {task}. 프로젝트 규칙({rules})을 따르세요: origin/main에서 분리한 브랜치, 검사, 커밋, push, PR, STATUS.md 기록.",
            finishSession: "이 폴더의 현재 작업을 {rules}의 규칙(세션 종료 부분이 있으면 그것)에 따라 마무리하세요: 검사, 커밋, push, PR, STATUS.md 기록과 머리말. 새 코드 변경은 하지 마세요. 커밋되지 않은 변경이 서로 다른 작업의 것이면 별도 브랜치와 PR로 나누세요."
        )
        case .it: SharedRulesPrompts(
            nextStep: "Leggi solo l'intestazione di docs/STATUS.md e l'ultima voce del diario. Prendi il primo punto di Next e realizzalo secondo le regole di {rules}: un branch separato da origin/main, i controlli del progetto, commit, push, PR, una voce in STATUS.md e l'intestazione aggiornata. Se il punto richiede la decisione di una persona o non è chiaro, non modificare nulla: scrivi la domanda nel campo Needs dell'intestazione di STATUS.md e fermati.",
            customTask: "Compito: {task}. Segui le regole di {rules}: un branch separato da origin/main, controlli, commit, push, PR, una voce in STATUS.md.",
            finishSession: "Porta a termine il lavoro in corso in questa cartella secondo le regole di {rules} (la parte sulla fine della sessione, se c'è): controlli, commit, push, PR, una voce in STATUS.md e la sua intestazione. Non fare nuove modifiche al codice. Se le modifiche non committate riguardano compiti diversi, separale in branch e PR distinti."
        )
        case .ar: SharedRulesPrompts(
            nextStep: "اقرأ رأس docs/STATUS.md وآخر قيد في السجل فقط. خذ البند الأول من Next ونفّذه وفق القواعد في {rules}: فرع منفصل عن origin/main، وفحوصات المشروع، و commit، و push، و PR، وقيد في STATUS.md وتحديث الرأس. إذا احتاج البند إلى قرار من شخص أو كان غير واضح، فلا تغيّر شيئًا: اكتب السؤال في حقل Needs في رأس STATUS.md وتوقّف.",
            customTask: "المهمة: {task}. اتبع قواعد المشروع في {rules}: فرع منفصل عن origin/main، وفحوصات، و commit، و push، و PR، وقيد في STATUS.md.",
            finishSession: "أكمل العمل الجاري في هذا المجلد وفق القواعد في {rules} (الجزء الخاص بنهاية الجلسة إن وُجد): الفحوصات، و commit، و push، و PR، وقيد في STATUS.md ورأسه. لا تُجرِ أي تغييرات جديدة على الشيفرة. إذا كانت التغييرات غير المحفوظة تخص مهام مختلفة، فوزّعها على فروع و PR منفصلة."
        )
        case .pl: SharedRulesPrompts(
            nextStep: "Przeczytaj tylko nagłówek docs/STATUS.md i ostatni wpis dziennika. Weź pierwszy punkt z Next i wykonaj go według zasad z {rules}: osobna gałąź od origin/main, kontrole projektu, commit, push, PR, wpis w STATUS.md i zaktualizowany nagłówek. Jeśli punkt wymaga decyzji człowieka lub jest niejasny, niczego nie zmieniaj: wpisz pytanie w pole Needs nagłówka STATUS.md i zakończ.",
            customTask: "Zadanie: {task}. Przestrzegaj zasad z {rules}: osobna gałąź od origin/main, kontrole, commit, push, PR, wpis w STATUS.md.",
            finishSession: "Dokończ bieżącą pracę w tym folderze według zasad z {rules} (ich części o końcu sesji, jeśli jest): kontrole, commit, push, PR, wpis w STATUS.md i jego nagłówek. Nie wprowadzaj nowych zmian w kodzie. Jeśli niezacommitowane zmiany dotyczą różnych zadań, rozdziel je na osobne gałęzie i PR."
        )
        case .uk: SharedRulesPrompts(
            nextStep: "Прочитай лише шапку docs/STATUS.md і останній запис журналу. Візьми перший пункт із Next і виконай його за правилами {rules}: окрема гілка від origin/main, перевірки проєкту, коміт, push, PR, запис у STATUS.md і оновлення шапки. Якщо пункт потребує рішення людини або незрозумілий — нічого не змінюй, а запиши питання в поле Needs шапки STATUS.md і закінчи.",
            customTask: "Завдання: {task}. Працюй за правилами {rules}: окрема гілка від origin/main, перевірки, коміт, push, PR, запис у STATUS.md.",
            finishSession: "Заверши поточну роботу в цій папці за правилами {rules} (їхньою частиною про кінець сесії, якщо вона є): перевірки, коміт, push, PR, запис у STATUS.md і шапка. Нових змін коду не роби. Якщо незакомічені зміни стосуються різних завдань — рознеси їх по окремих гілках і PR."
        )
        }
    }
}
