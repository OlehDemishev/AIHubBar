//! «Что нового» (the Mac's `WhatsNew`): what changed in the version a person just updated to — a card on top of
//! the panel, once, until «Понятно». The lines are for whoever knew the previous version.

use crate::i18n::Strings;

/// Changes with a release that has something to say; a release without news keeps the old value and shows nothing.
/// The Windows and Linux version has its own line of versions, so its own value and lines.
pub const VERSION: &str = "0.1.17";

pub fn items(s: &Strings) -> Vec<String> {
    [
        s.t("«Экономика AI…» в меню значка: цены моделей, стоимость и время задачи, ваши расходы за 30 дней."),
        s.t("«Остановить все» останавливает все фоновые задачи разом, а у законченной задачи видна её цена."),
        s.t("Сессии на других компьютерах по SSH видны в панели, и «Разрешить» и «Отклонить» работают и для них."),
        s.t("Фоновую задачу можно отправить на другой компьютер, а её ветку забрать сюда кнопкой «Забрать ветку»."),
        s.t("Окно «Компьютеры» в меню значка: карточка на каждый компьютер — связь, агенты, проекты и задачи."),
    ]
    .map(str::to_owned)
    .to_vec()
}

/// Shown to whoever already had a profile and has not seen this version's card. A new person has nothing to compare
/// with: the first start marks the card seen.
pub fn should_show(seen: Option<&str>, has_profiles: bool) -> bool {
    has_profiles && seen != Some(VERSION)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn who_sees_the_card() {
        assert!(should_show(None, true) && should_show(Some("0.1.16"), true));
        assert!(!should_show(Some(VERSION), true), "closed once");
        assert!(!should_show(None, false), "a new person has nothing to compare with");
        let items = items(&Strings::default());
        assert!((3..=6).contains(&items.len()) && items.iter().all(|line| line.ends_with('.')));
    }
}
