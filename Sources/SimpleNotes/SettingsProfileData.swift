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
    guard !app.profileAccessBlocked, let profile = app.localProfile else { return "" }
    return profile.page.bio
  }

  var localStatus: String {
    if app.profileAccessBlocked { return "Профиль недоступен" }
    return app.localProfile == nil ? "Профиль не создан" : "Локальный профиль на этом Mac"
  }

  var canOpenProfilePage: Bool {
    !accessChanging && !app.profileAccessBlocked && !app.profileSetupBusy && !app.quickMode && app.localProfile != nil
  }

  var profileActionTitle: String {
    app.localProfile == nil ? "Создать профиль…" : "Изменить…"
  }

  var canEditProfile: Bool {
    !accessChanging && !app.profileAccessBlocked && !app.profileSetupBusy && app.profileStore != nil &&
      (app.localProfile != nil || app.canCreateLocalProfile)
  }

  var canEditIdentity: Bool {
    canEditProfile && (!app.quickMode || app.localProfile == nil)
  }

  var identityUnavailableReason: String? {
    app.quickMode && app.localProfile != nil ? "Для редактирования профиля открой обычное окно knota." : nil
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
    guard app.localProfile != nil else {
      return "Сначала создай локальный профиль."
    }
    guard app.profileSecurity != nil else { return "Не удалось подключить защиту профиля." }
    if accessChanging { return "Ожидается системная проверка macOS…" }
    return ""
  }

  var automaticLockSummary: String {
    if app.profileAccessBlocked { return "Профиль недоступен." }
    guard let profile = app.localProfile else { return "Доступна после создания профиля." }
    let minutes = autoLockMinutes
    let configured = minutes == 0 ? "Только вручную" : "Через \(minutes) мин бездействия"
    return profile.lockEnabled ? configured : ""
  }

  var widgetPrivacySummary: String {
    if app.profileAccessBlocked || app.localProfileLockEnabled || app.localProfile?.lockEnabled == true {
      return "Блокировка скрывает текст всех виджетов даже после разблокировки. Старые снимки исчезают по расписанию macOS."
    }
    return "При включении блокировки текст всех виджетов скрывается."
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
    notificationSystemStatus ?? "Проверка разрешения macOS…"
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
      return ""
    case .provisional: return "macOS разрешил тихую доставку."
    default: return "Доставка зависит от разрешений macOS."
    }
  }

  /// Identity edits always go to the common in-workspace profile editor.
  /// If the first profile hasn't been created, that route requests the
  /// existing, explicit local library attachment/creation consent.
  func openProfile() {
    guard canEditIdentity else { return }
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

/// A native, non-editable miniature of the *current* note style. It contains
/// demonstration copy only, never the active document or its selection.
@MainActor
final class SettingsAppearanceNotePreview: NSStackView {
  private let caption = NSTextField(labelWithString: "Предпросмотр")
  private let card = NSStackView()
  private let heading = NSTextField(wrappingLabelWithString: "Место для хорошей мысли")
  private let text = NSTextField(wrappingLabelWithString: "")

  override init(frame: NSRect) {
    super.init(frame: frame)
    orientation = .vertical; alignment = .leading; spacing = ModernSpacing.sm
    caption.font = .systemFont(ofSize: 13, weight: .medium)
    caption.setAccessibilityElement(false)
    addArrangedSubview(caption)
    card.orientation = .vertical; card.alignment = .leading; card.spacing = ModernSpacing.xs
    card.edgeInsets = NSEdgeInsets(top: ModernSpacing.md, left: ModernSpacing.md,
                                  bottom: ModernSpacing.md, right: ModernSpacing.md)
    card.wantsLayer = true; card.layer?.cornerRadius = 9
    card.layer?.borderWidth = 1
    card.identifier = .init("settings.appearance.preview")
    card.setAccessibilityIdentifier("settings.appearance.preview")
    addArrangedSubview(card)
    card.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    for (field, id) in [(heading, "settings.appearance.previewTitle"), (text, "settings.appearance.previewText")] {
      field.maximumNumberOfLines = 0; field.lineBreakMode = .byWordWrapping
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      field.setContentHuggingPriority(.required, for: .vertical)
      field.setAccessibilityIdentifier(id)
      card.addArrangedSubview(field)
      field.widthAnchor.constraint(equalTo: card.widthAnchor,
        constant: -2 * ModernSpacing.md).isActive = true
    }
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    setContentHuggingPriority(.defaultLow, for: .horizontal)
  }

  required init?(coder: NSCoder) { nil }

  func update(from app: NotesApp) {
    let font = app.editor.font ?? .systemFont(ofSize: 16 * app.noteZoom)
    let background = app.editor.backgroundColor
    let foreground = app.editor.textColor ?? ModernPalette.text
    caption.textColor = ModernPalette.text
    card.layer?.backgroundColor = background.cgColor
    card.layer?.borderColor = ModernPalette.line.cgColor
    card.layer?.borderWidth = ModernPalette.increasedContrast ? 1.5 : 1
    heading.font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize + 2) ?? font
    heading.textColor = foreground

    let copy = "Короткая заметка, чтобы увидеть, как выглядит текст.\nМожно выделить важное."
    let sample = NSMutableAttributedString(string: copy, attributes: [
      .font: font, .foregroundColor: foreground
    ])
    let range = (copy as NSString).range(of: "выделить важное")
    if range.location != NSNotFound {
      // The tint comes from the same semantic accent as selected controls.
      // Keep authored custom foreground/background colors intact in the sample.
      let tinted = ModernPalette.opaqueTint(ModernPalette.accent.withAlphaComponent(0.30), over: background)
      sample.addAttribute(.backgroundColor, value: tinted, range: range)
      if ModernPalette.contrast(foreground, tinted) < 4.5 {
        sample.addAttribute(.foregroundColor, value: ModernPalette.foreground(on: tinted), range: range)
      }
    }
    text.attributedStringValue = sample
    heading.invalidateIntrinsicContentSize(); text.invalidateIntrinsicContentSize()
    needsLayout = true
  }
}

/// One compact two-column block with independent widths. At narrow window
/// sizes the actual preview stacks below the theme choices; nothing clips.
@MainActor
final class SettingsAppearanceTopGroup: NSStackView {
  private let themeColumn = NSStackView()
  private let themeLabel = NSTextField(labelWithString: "Тема")
  private let divider = NSView()
  private let preview: SettingsAppearanceNotePreview
  private var narrow = true
  private var previewFillsWidth: NSLayoutConstraint!
  private var previewMinimum: NSLayoutConstraint!
  private var balancedColumns: NSLayoutConstraint!

  init(themeControls: [NSButton], preview: SettingsAppearanceNotePreview) {
    self.preview = preview
    super.init(frame: .zero)
    orientation = .vertical; alignment = .leading; spacing = ModernSpacing.md
    themeColumn.orientation = .vertical; themeColumn.alignment = .leading; themeColumn.spacing = ModernSpacing.sm
    themeLabel.font = .systemFont(ofSize: 13, weight: .medium)
    themeColumn.addArrangedSubview(themeLabel)
    let choices = NSStackView(views: themeControls)
    choices.orientation = .horizontal; choices.alignment = .top; choices.spacing = ModernSpacing.md
    themeColumn.addArrangedSubview(choices)
    choices.widthAnchor.constraint(lessThanOrEqualTo: themeColumn.widthAnchor).isActive = true
    themeColumn.setContentHuggingPriority(.defaultLow, for: .horizontal)
    themeColumn.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    divider.wantsLayer = true; divider.isHidden = true
    divider.setAccessibilityElement(false)
    divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
    divider.heightAnchor.constraint(equalToConstant: 104).isActive = true
    addArrangedSubview(themeColumn); addArrangedSubview(divider); addArrangedSubview(preview)
    themeColumn.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
    preview.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
    previewFillsWidth = preview.widthAnchor.constraint(equalTo: widthAnchor)
    previewFillsWidth.isActive = true
    previewMinimum = preview.widthAnchor.constraint(greaterThanOrEqualToConstant: 220)
    previewMinimum.priority = .defaultHigh
    balancedColumns = preview.widthAnchor.constraint(equalTo: themeColumn.widthAnchor)
    balancedColumns.priority = .defaultHigh
    identifier = .init("settings.appearance.mode")
    setAccessibilityIdentifier("settings.appearance.mode")
  }
  required init?(coder: NSCoder) { nil }

  func refreshStyle() {
    themeLabel.textColor = ModernPalette.text
    divider.layer?.backgroundColor = ModernPalette.line.cgColor
  }

  override func layout() {
    let viewportWidth = enclosingScrollView.map { max(1,$0.contentView.bounds.width-2*SettingsPageScrollView.contentInset) } ?? bounds.width
    let shouldStack = min(bounds.width, viewportWidth) < 620
    if shouldStack != narrow {
      narrow = shouldStack
      previewFillsWidth.isActive = narrow
      previewMinimum.isActive = !narrow
      balancedColumns.isActive = !narrow
      orientation = narrow ? .vertical : .horizontal
      alignment = narrow ? .leading : .top
      spacing = narrow ? ModernSpacing.md : ModernSpacing.lg
      divider.isHidden = narrow
    }
    super.layout()
  }
}

/// Ordinary NSButton tracking, target/action and AX semantics, drawn as the
/// selected accent swatch instead of a text-filled push button.
@MainActor
final class SettingsAccentSwatch: NSButton {
  let key: String
  private var hovered = false

  init(key: String, title: String, target: AnyObject?, action: Selector) {
    self.key = key
    super.init(frame: .zero)
    self.title = ""; self.target = target; self.action = action
    setButtonType(.pushOnPushOff); isBordered = false
    toolTip = title; setAccessibilityLabel(title)
    identifier = .init("settings.appearance.accent." + key)
    setAccessibilityIdentifier("settings.appearance.accent." + key)
  }

  required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: NSSize { NSSize(width: 26, height: 28) }
  override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 3) }
  override func drawFocusRingMask() {
    NSColor.black.setFill(); NSBezierPath(ovalIn: focusRingMaskBounds).fill()
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
  override func draw(_ dirtyRect: NSRect) {
    let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
    let enhanced = ModernPalette.increasedContrast
    let color = ModernPalette.resolvedAccent(key, dark: dark, contrastEnhanced: enhanced)
    let diameter: CGFloat = cell?.isHighlighted == true ? 15 : 17
    let dot = NSRect(x: bounds.midX-diameter/2, y: bounds.midY-diameter/2, width: diameter, height: diameter)
    (isEnabled ? color : color.withAlphaComponent(0.38)).setFill()
    NSBezierPath(ovalIn:dot).fill()
    if state == .on || hovered || enhanced {
      let ring = NSBezierPath(ovalIn:dot.insetBy(dx: -3, dy: -3))
      (state == .on ? ModernPalette.primaryText(dark:dark,enhanced:enhanced)
        : ModernPalette.borderColor(dark:dark,enhanced:enhanced)).setStroke()
      ring.lineWidth = state == .on ? 1.5 : 1
      ring.stroke()
    }
  }
}

/// Keep preset swatches in one line and allow the remaining real dropdown and
/// custom color well to move beneath them if a settings column is narrowed.
@MainActor
final class SettingsAccentGroup: NSStackView {
  private let colors: NSStackView
  private let other: NSStackView
  private var stacked = false
  init(swatches: [SettingsAccentSwatch], otherControls: [NSView]) {
    colors = NSStackView(views:swatches); colors.orientation = .horizontal; colors.spacing = ModernSpacing.xs
    other = NSStackView(views:otherControls); other.orientation = .horizontal; other.spacing = ModernSpacing.xs
    super.init(frame:.zero)
    orientation = .horizontal; alignment = .centerY; spacing = ModernSpacing.sm
    addArrangedSubview(colors); addArrangedSubview(other)
    setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
  }
  required init?(coder:NSCoder) { nil }
  override func layout() {
    let viewportWidth = enclosingScrollView.map { max(1,$0.contentView.bounds.width-2*SettingsPageScrollView.contentInset) } ?? bounds.width
    let shouldStack = bounds.width > 0 && min(bounds.width, viewportWidth) < colors.fittingSize.width + other.fittingSize.width + ModernSpacing.sm
    if stacked != shouldStack {
      stacked = shouldStack
      orientation = stacked ? .vertical : .horizontal
      alignment = stacked ? .leading : .centerY
    }
    super.layout()
  }
}
