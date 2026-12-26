import AppKit
import UserNotifications

/// Read-only presentation model for the live profile and device integrations.
/// Preferences remain owned by NotesApp, LocalProfileStore and the existing
/// settings handlers. This model never derives a new profile or widget owner.
@MainActor
final class SettingsProfileData {
  enum WidgetKind: String, CaseIterable {
    case dateList, dateCanvas, favorites, dayPlan
  }

  struct WidgetSource {
    let kind: WidgetKind
    let title: String
    let symbol: String
    let details: String
    let actionTitle: String
  }

  let sources: [WidgetSource] = [
    .init(kind: .dateList, title: "Список по датам", symbol: "calendar",
          details: "Активные карточки полотна дат, отсортированные по дате и приоритету.",
          actionTitle: "Открыть полотно"),
    .init(kind: .dateCanvas, title: "Полотно дат", symbol: "square.grid.2x2",
          details: "Карточки с их расположением, размером, цветом и оформлением из полотна текущей библиотеки.",
          actionTitle: "Открыть полотно"),
    .init(kind: .favorites, title: "Избранные заметки", symbol: "star",
          details: "Заметки, отмеченные звёздочкой в библиотеке. Нажатие на запись открывает эту заметку.",
          actionTitle: "Открыть избранное"),
    .init(kind: .dayPlan, title: "План на день", symbol: "checklist",
          details: "Дела на сегодня или завтра, их время, порядок и отметки. День можно менять, а дела отмечать прямо в виджете.",
          actionTitle: "Открыть план")
  ]

  private unowned let app: NotesApp
  private var notificationSystemStatus: String?
  private var notificationRefreshGeneration: UInt64 = 0
  private(set) var accessChanging = false

  init(app: NotesApp) {
    self.app = app
  }

  var profileSummary: String {
    if app.profileAccessBlocked { return "Профиль недоступен" }
    return app.localProfileFooter?.name ?? "Профиль не создан"
  }

  var profileAvatar: NSImage? {
    app.localProfileFooter?.avatar ?? NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: nil)
  }

  var profileBio: String {
    guard !app.profileAccessBlocked, let profile = app.localProfile else { return "—" }
    return profile.page.bio.isEmpty ? "Не добавлено" : profile.page.bio
  }

  var localStatus: String {
    if app.profileAccessBlocked { return "Профиль недоступен" }
    return app.localProfile == nil ? "Профиль не создан" : "Локальный профиль на этом Mac"
  }

  var canOpenProfilePage: Bool {
    !accessChanging && !app.profileAccessBlocked && !app.profileSetupBusy && app.localProfile != nil
  }

  var profileActionTitle: String {
    app.localProfile == nil ? "Создать профиль…" : "Изменить профиль…"
  }

  var canEditProfile: Bool {
    !accessChanging && !app.profileAccessBlocked && !app.profileSetupBusy && app.profileStore != nil &&
      (app.localProfile != nil || app.canCreateLocalProfile)
  }

  var canLockProfile: Bool {
    !accessChanging && !app.profileAccessBlocked && !app.profileSetupBusy &&
      app.profileSecurity?.isEnabled == true && app.profileSecurity?.isLocked == false
  }

  var protectionEnabled: Bool {
    app.profileSecurity?.isEnabled ?? app.localProfile?.lockEnabled ?? false
  }

  var canChangeProtection: Bool {
    !accessChanging && canEditProfile && app.profileSecurity != nil
  }

  var autoLockMinutes: Int {
    app.profileSecurity?.autoLockMinutes ?? app.localProfile?.autoLockMinutes ?? 0
  }

  var canChangeAutoLock: Bool { canChangeProtection && protectionEnabled }

  var privacySummary: String {
    if app.profileAccessBlocked { return "Доступ к профилю закрыт." }
    guard let profile = app.localProfile else {
      return "Создай локальный профиль, чтобы включить системную блокировку."
    }
    guard app.profileSecurity != nil else { return "Не удалось подключить защиту профиля." }
    if accessChanging { return "Ожидается системная проверка macOS…" }
    return profile.lockEnabled
      ? "Включена. Для доступа используется системная проверка macOS."
      : "Выключена."
  }

  var automaticLockSummary: String {
    if app.profileAccessBlocked { return "Профиль недоступен." }
    guard let profile = app.localProfile else { return "Доступна после создания профиля." }
    let minutes = autoLockMinutes
    let configured = minutes == 0 ? "Только вручную" : "Через \(minutes) мин бездействия"
    return profile.lockEnabled ? configured : "\(configured). Не применяется, пока защита выключена."
  }

  var widgetPrivacySummary: String {
    if app.profileAccessBlocked || app.localProfileLockEnabled || app.localProfile?.lockEnabled == true {
      return "Текст всегда скрыт во всех виджетах, даже после разблокировки приложения. macOS может не сразу убрать ранее отрисованные данные."
    }
    return "Когда защита профиля включена, новые снимки всех виджетов не содержат личных данных."
  }

  var widgetStatus: String {
    guard WidgetBoardBridge.available else {
      return "Расширения или общее хранилище виджетов недоступны в этой сборке."
    }
    guard app.defaults.bool(forKey: "widgetEnabled") else {
      return "Публикация выключена. Уже показанные данные могут исчезнуть не сразу."
    }
    if app.profileAccessBlocked || app.localProfileLockEnabled || app.localProfile?.lockEnabled == true {
      return "Публикация включена, но содержимое скрыто защитой профиля."
    }
    return "Источник — текущая библиотека. Добавление и время обновления виджетов определяет macOS."
  }

  /// The app can edit or open the source even without Desktop extensions.
  /// This check describes the shipped extension, not whether the user added
  /// its widget to the Desktop or whether WidgetKit rendered it already.
  func sourceAvailability(_ kind: WidgetKind) -> String? {
    let executable = kind == .dayPlan ? "SimpleNotesDayPlan.appex" : "SimpleNotesDateBoard.appex"
    guard let plugins = Bundle.main.builtInPlugInsURL,
          FileManager.default.fileExists(atPath: plugins.appendingPathComponent(executable).path) else {
      return "Расширение отсутствует в этой сборке."
    }
    guard WidgetBoardBridge.available else { return "Общее хранилище виджетов недоступно." }
    return nil
  }

  var notificationsStatus: String {
    let preference = app.notificationsEnabled ? "Включены в knota." : "Выключены в knota."
    return preference + " " + (notificationSystemStatus ?? "Проверка разрешения macOS…")
  }

  var calendarStatus: String {
    switch app.calendarBackend.authorization {
    case .authorized:
      return app.calendarIntegrationAvailable ? "Календарь подключён." : "macOS разрешил доступ. Интеграция выключена."
    case .notDetermined: return "При подключении macOS запросит разрешение."
    case .limited: return "Для обновления связанных событий необходим полный доступ к Календарю."
    case .denied: return "Доступ запрещён в macOS. Разрешение можно изменить в системных настройках."
    }
  }

  /// Reading OS authorization is not itself a request for access. Never
  /// overwrite the device preference or infer authorization from a toggle.
  /// A later refresh invalidates older replies; publish on AppKit's thread.
  func refreshNotificationStatus(_ onChange: @escaping () -> Void) {
    notificationRefreshGeneration &+= 1
    let generation = notificationRefreshGeneration
    app.noteNotifications.getNotificationSettings { [weak self] settings in
      let description = Self.describeNotificationAuthorization(settings)
      DispatchQueue.main.async { [weak self] in
        guard let self, self.notificationRefreshGeneration == generation,
              self.notificationSystemStatus != description else { return }
        self.notificationSystemStatus = description
        onChange()
      }
    }
  }

  private nonisolated static func describeNotificationAuthorization(_ settings: UNNotificationSettings) -> String {
    switch settings.authorizationStatus {
    case .notDetermined: return "При включении macOS запросит разрешение."
    case .denied: return "macOS запрещает доставку. Открой Системные настройки → Уведомления."
    case .authorized:
      if settings.alertSetting == .disabled {
        return "macOS разрешил уведомления, но предупреждения отключены."
      }
      if settings.soundSetting == .disabled {
        return "macOS разрешил уведомления без звука."
      }
      return "macOS разрешил уведомления."
    case .provisional: return "macOS разрешил тихую доставку."
    default: return "Доставка зависит от разрешений macOS."
    }
  }

  /// Identity edits always go to the common in-workspace profile editor.
  /// If the first profile hasn't been created, that route requests the
  /// existing, explicit local library attachment/creation consent.
  func openProfile() {
    guard canEditProfile else { return }
    app.editPersonalProfile()
  }

  func openProfilePage() {
    guard canOpenProfilePage else { return }
    app.showPersonalProfile()
  }

  /// Use the same authorization and persistence pipeline as the application.
  /// UI preference state is never optimistically saved before authentication.
  func changeProtection(_ enabled: Bool) async throws {
    guard canChangeProtection, let security = app.profileSecurity else { throw ProfileSecurityFailure.busy }
    accessChanging = true
    defer { accessChanging = false }
    try await security.setEnabled(enabled)
    app.refreshDesktopWidgets()
  }

  func changeAutoLock(_ minutes: Int) throws {
    guard canChangeAutoLock, let security = app.profileSecurity else { throw ProfileSecurityFailure.busy }
    try security.setAutoLockMinutes(minutes)
  }

  func lockProfile() {
    guard canLockProfile else { return }
    app.lockLocalProfile()
  }

  /// The settings host closes/returns first, preserving the existing editor
  /// and window state. Open the genuine in-app source, not a second copy.
  func openSource(_ kind: WidgetKind) {
    guard app.allowProfileContent() else { return }
    switch kind {
    case .dateList, .dateCanvas: app.showDateBoard()
    case .favorites:
      if let url = URL(string: "simplenotes://favorites") { app.openCalendarNoteURL(url) }
    case .dayPlan: app.showDayPlan()
    }
  }
}
