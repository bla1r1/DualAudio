import Foundation
import ServiceManagement

enum AppLanguage: String, CaseIterable, Identifiable {
    case en
    case ru
    case uk

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .en: return "English"
        case .ru: return "Русский"
        case .uk: return "Українська"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    private enum Keys {
        static let language = "dualaudio.language"
        static let autoStart = "dualaudio.autoStartOnLaunch"
        static let autoRecover = "dualaudio.autoRecoverOnDefaultChange"
        static let masterVolume = "dualaudio.masterVolume"
    }

    @Published var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: Keys.language) }
    }

    @Published var autoStartOnLaunch: Bool {
        didSet { UserDefaults.standard.set(autoStartOnLaunch, forKey: Keys.autoStart) }
    }

    @Published var autoRecoverOnDefaultChange: Bool {
        didSet { UserDefaults.standard.set(autoRecoverOnDefaultChange, forKey: Keys.autoRecover) }
    }

    @Published var masterVolume: Float {
        didSet { UserDefaults.standard.set(masterVolume, forKey: Keys.masterVolume) }
    }

    @Published var isAllMuted: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var launchAtLoginError: String? = nil

    init() {
        let savedLang = UserDefaults.standard.string(forKey: Keys.language)
        self.language = AppLanguage(rawValue: savedLang ?? "") ?? .en
        self.autoStartOnLaunch = UserDefaults.standard.bool(forKey: Keys.autoStart)

        if UserDefaults.standard.object(forKey: Keys.autoRecover) == nil {
            self.autoRecoverOnDefaultChange = true
        } else {
            self.autoRecoverOnDefaultChange = UserDefaults.standard.bool(forKey: Keys.autoRecover)
        }

        if UserDefaults.standard.object(forKey: Keys.masterVolume) == nil {
            self.masterVolume = 1.0
        } else {
            self.masterVolume = UserDefaults.standard.float(forKey: Keys.masterVolume)
        }

        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            launchAtLoginError = L10n.launchAtLoginFailed(language, detail: error.localizedDescription)
        }
    }
}

enum L10n {
    // MARK: - Header & Status
    static func start(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Start"
        case .ru: return "Включить"
        case .uk: return "Увімкнути"
        }
    }

    static func stop(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Stop"
        case .ru: return "Стоп"
        case .uk: return "Стоп"
        }
    }

    static func off(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Off"
        case .ru: return "Выключено"
        case .uk: return "Вимкнено"
        }
    }

    static func errorTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Error"
        case .ru: return "Ошибка"
        case .uk: return "Помилка"
        }
    }

    static func activeStatus(_ lang: AppLanguage, count: Int, sampleRate: Int) -> String {
        switch lang {
        case .en: return "Active: \(count) \(count == 1 ? "output" : "outputs") (\(sampleRate) Hz)"
        case .ru: return "Активно: \(count) устр. (\(sampleRate) Гц)"
        case .uk: return "Активно: \(count) пристр. (\(sampleRate) Гц)"
        }
    }

    static func reconnecting(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Output changed — reconnecting..."
        case .ru: return "Сменился вывод — переподключаем..."
        case .uk: return "Змінився вивід — перепідключаємо..."
        }
    }

    // MARK: - Outputs & Controls
    static func masterVolume(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Master Volume"
        case .ru: return "Общая громкость"
        case .uk: return "Загальна гучність"
        }
    }

    static func outputLabel(_ lang: AppLanguage, index: Int) -> String {
        switch lang {
        case .en: return "Output \(index)"
        case .ru: return "Наушники \(index)"
        case .uk: return "Навушники \(index)"
        }
    }

    static func muted(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Muted"
        case .ru: return "Без звука"
        case .uk: return "Без звуку"
        }
    }

    static func addOutput(_ lang: AppLanguage, count: Int) -> String {
        switch lang {
        case .en: return "Add Output (\(count))"
        case .ru: return "Добавить наушники (\(count))"
        case .uk: return "Додати навушники (\(count))"
        }
    }

    static func removeOutputHelp(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Remove output"
        case .ru: return "Убрать устройство"
        case .uk: return "Прибрати пристрій"
        }
    }

    static func testDeviceHelp(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Play test chime on this device"
        case .ru: return "Проверить звук на этом устройстве"
        case .uk: return "Перевірити звук на цьому пристрої"
        }
    }

    static func testAll(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Test All"
        case .ru: return "Тест звука"
        case .uk: return "Тест звуку"
        }
    }

    static func refreshDevicesHelp(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Refresh audio devices"
        case .ru: return "Обновить список устройств"
        case .uk: return "Оновити список пристроїв"
        }
    }

    static func quit(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Quit"
        case .ru: return "Выйти"
        case .uk: return "Вийти"
        }
    }

    static func openPrivacySettings(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Open Privacy Settings"
        case .ru: return "Открыть настройки конфиденциальности"
        case .uk: return "Відкрити налаштування приватності"
        }
    }

    // MARK: - Settings View
    static func settings(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Settings"
        case .ru: return "Настройки"
        case .uk: return "Налаштування"
        }
    }

    static func back(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Back"
        case .ru: return "Назад"
        case .uk: return "Назад"
        }
    }

    static func language(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Language"
        case .ru: return "Язык"
        case .uk: return "Мова"
        }
    }

    static func behavior(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Behavior"
        case .ru: return "Поведение"
        case .uk: return "Поведінка"
        }
    }

    static func launchAtLogin(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Launch at login"
        case .ru: return "Запускать при входе в систему"
        case .uk: return "Запускати при вході в систему"
        }
    }

    static func autoStart(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Auto-start routing on launch"
        case .ru: return "Автозапуск вывода при открытии"
        case .uk: return "Автозапуск виводу при відкритті"
        }
    }

    static func autoRecover(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Auto-recover on output switch"
        case .ru: return "Автовосстановление при смене вывода"
        case .uk: return "Автовідновлення при зміні виводу"
        }
    }

    static func autoRecoverHint(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Keeps audio playing when AirPods or Bluetooth hijack the default output."
        case .ru: return "Автоматически переподключает звук, когда AirPods перехватывают системный вывод."
        case .uk: return "Автоматично перепідключає звук, коли AirPods перехоплюють системний вивід."
        }
    }

    static func quickActions(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Quick Actions"
        case .ru: return "Действия"
        case .uk: return "Дії"
        }
    }

    static func resetVolumes(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Reset all volumes to 100%"
        case .ru: return "Сбросить громкость на 100%"
        case .uk: return "Скинути гучність на 100%"
        }
    }

    static func openSoundSettings(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Open macOS Sound Settings"
        case .ru: return "Открыть настройки звука macOS"
        case .uk: return "Відкрити налаштування звуку macOS"
        }
    }

    static func openAudioPrivacy(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Open System Audio Permissions"
        case .ru: return "Открыть разрешения системного аудио"
        case .uk: return "Відкрити дозволи системного аудіо"
        }
    }

    // MARK: - Transport Labels
    static func transportBuiltIn(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Built-in / AUX"
        case .ru: return "Встроенный / AUX"
        case .uk: return "Вбудований / AUX"
        }
    }

    // MARK: - Errors
    static func selectAtLeastOne(_ lang: AppLanguage) -> String {
        switch lang {
        case .en: return "Select at least one output device."
        case .ru: return "Выберите хотя бы одно устройство вывода."
        case .uk: return "Виберіть хоча б один пристрій виводу."
        }
    }

    static func failedStartAll(_ lang: AppLanguage, names: String) -> String {
        switch lang {
        case .en: return "Failed to start any output device (\(names))."
        case .ru: return "Не удалось запустить ни одно устройство вывода (\(names))."
        case .uk: return "Не вдалося запустити жоден пристрій виводу (\(names))."
        }
    }

    static func partialFailure(_ lang: AppLanguage, names: String) -> String {
        switch lang {
        case .en: return "Could not connect: \(names). Other outputs are still active."
        case .ru: return "Не удалось подключить: \(names). Остальные устройства работают."
        case .uk: return "Не вдалося підключити: \(names). Інші пристрої працюють."
        }
    }

    static func permissionDenied(_ lang: AppLanguage, code: Int) -> String {
        switch lang {
        case .en: return "System audio capture permission required (code \(code)). Enable DualAudio in System Settings → Privacy & Security → Screen & System Audio Recording."
        case .ru: return "Нет доступа к системному звуку (код \(code)). Разрешите DualAudio в «Системные настройки → Конфиденциальность и безопасность → Запись экрана и системного аудио»."
        case .uk: return "Немає доступу до системного звуку (код \(code)). Дозвольте DualAudio в «Системні параметри → Приватність і безпека → Запис екрана та системного аудіо»."
        }
    }

    static func testPartialFailure(_ lang: AppLanguage, names: String) -> String {
        switch lang {
        case .en: return "Test chime failed on: \(names)"
        case .ru: return "Не ответили на тест: \(names)"
        case .uk: return "Не відповіли на тест: \(names)"
        }
    }

    static func launchAtLoginFailed(_ lang: AppLanguage, detail: String) -> String {
        switch lang {
        case .en: return "Could not update login item: \(detail)"
        case .ru: return "Не удалось изменить автозапуск: \(detail)"
        case .uk: return "Не вдалося змінити автозапуск: \(detail)"
        }
    }
}
