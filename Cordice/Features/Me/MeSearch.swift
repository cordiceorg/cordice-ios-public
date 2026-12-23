import SwiftUI

/// Search in «Я»: every settings row people look for, by its name,
/// its section and a few other words; the result opens the page that holds it. Only rows that
/// exist on this device and server are listed.
struct MeSearchItem: Identifiable, Hashable {
    let title: String
    /// «Приватность › Время захода».
    let path: String
    let page: SettingsPage
    var keywords: [String] = []
    var id: String { "\(page.rawValue)|\(title)" }

    func matches(_ q: String) -> Bool {
        title.localizedCaseInsensitiveContains(q) || path.localizedCaseInsensitiveContains(q)
            || keywords.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    @MainActor
    static func index(_ app: AppModel) -> [MeSearchItem] {
        var list: [MeSearchItem] = [
            .init(title: "Мой профиль", path: "Я", page: .profile, keywords: ["как меня видят", "ссылка"]),
            .init(title: "Изменить профиль", path: "Я", page: .edit, keywords: ["имя", "фото", "аватар", "обложка", "о себе", "био"]),
            .init(title: "День рождения", path: "Изменить профиль", page: .edit, keywords: ["дата рождения", "возраст"]),
            .init(title: "Номер телефона", path: "Изменить профиль", page: .edit, keywords: ["сменить номер", "телефон"]),
            .init(title: "Почта", path: "Изменить профиль", page: .edit, keywords: ["email", "e-mail", "сменить почту"]),
            .init(title: "Юзернейм", path: "Изменить профиль", page: .username, keywords: ["ник", "@", "имя пользователя"]),
            .init(title: "Плашка и тег", path: "Изменить профиль", page: .edit, keywords: ["оформление", "тег сервера"]),
            .init(title: "Устройства", path: "Я", page: .devices, keywords: ["сеансы", "сессии", "выйти везде", "завершить"]),
            .init(title: "Связать устройство", path: "Устройства", page: .devices, keywords: ["qr", "компьютер", "войти на компьютере"]),
            .init(title: "Уведомления", path: "Я", page: .notifications, keywords: ["звук", "пуш", "баннеры", "личные чаты", "группы", "каналы", "исключения", "сбросить"]),
            .init(title: "Тихие часы", path: "Уведомления", page: .quietHours, keywords: ["не беспокоить", "ночью"]),
            .init(title: "Серверы", path: "Уведомления", page: .notificationsServers, keywords: ["упоминания"]),
            .init(title: "Приватность и защита", path: "Я", page: .privacy, keywords: ["конфиденциальность", "кто видит", "кто может", "исключения", "время захода", "в сети", "звонки", "группы", "фото профиля", "пересылка", "голосовые", "сообщения", "заявки", "отметки о прочтении", "18+"]),
            .init(title: "Двухэтапная защита", path: "Приватность и защита", page: .twoFactor, keywords: ["2fa", "аутентификатор", "резервные коды"]),
            .init(title: "Код-пароль", path: "Приватность и защита", page: .passcode, keywords: ["pin", "пин", "face id", "touch id", "блокировка"]),
            .init(title: "Ключи доступа", path: "Приватность и защита", page: .privacy, keywords: ["passkey", "пасскей"]),
            .init(title: "Заблокированные", path: "Приватность и защита", page: .blocked, keywords: ["блокировка", "чёрный список"]),
            .init(title: "Разрешения", path: "Приватность и защита", page: .permissions, keywords: ["микрофон", "камера", "контакты", "фото"]),
            .init(title: "Удалить аккаунт", path: "Приватность и защита", page: .delete, keywords: ["удаление"]),
            .init(title: "Внешний вид", path: "Я", page: .appearance, keywords: ["тема", "тёмная", "светлая", "amoled", "акцент", "цвет", "размер текста", "шрифт", "пузыри", "скругление", "иконки", "нижняя панель"]),
            .init(title: "Порядок вкладок", path: "Внешний вид", page: .dock, keywords: ["вкладки", "панель"]),
            .init(title: "Экономия энергии", path: "Я", page: .energy, keywords: ["батарея", "энергосбережение", "gif", "автозапуск", "анимация", "стикеры", "кружки"]),
            .init(title: "Стикеры, эмодзи и GIF", path: "Я", page: .stickers, keywords: ["наборы", "эмодзи", "стикеры"]),
            .init(title: "Память и загрузки", path: "Я", page: .data, keywords: ["кэш", "очистить", "хранилище", "данные", "автозагрузка", "хранить", "прокси", "socks"]),
            .init(title: "Голосовые и кружки", path: "Память и загрузки", page: .player, keywords: ["плеер", "скорость", "поднести к уху"]),
            .init(title: "Вопросы и ответы", path: "Я", page: .help, keywords: ["помощь", "faq", "вопросы", "встряхнуть"]),
            .init(title: "Правовая информация", path: "Я", page: .legal, keywords: ["политика", "условия", "лицензии"]),
            .init(title: "О Cordice", path: "Я", page: .about, keywords: ["версия"]),
        ]
        if app.folders.supported {
            list.insert(.init(title: "Папки", path: "Я", page: .folders, keywords: ["папки", "фильтры"]), at: 8)
        }
        if MeLanguage.offered {
            list.append(.init(title: "Язык", path: "Я", page: .language, keywords: ["language", "русский"]))
        }
        // The launch build has no servers, nameplates, stickers or GIF.
        if Launch.mvp {
            list.removeAll { $0.page == .notificationsServers || $0.page == .stickers || $0.title == "Плашка и тег" }
        }
        return list
    }
}
